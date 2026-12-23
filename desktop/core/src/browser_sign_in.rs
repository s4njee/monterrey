//! Signing in with the server's provider, such as Authentik, in the system's browser
//! (backlog B14.3). The browser comes back to a port of this computer's (RFC 8252) with a
//! code, which is worth nothing without the secret kept here.

use std::io::{Read, Write};
use std::net::{Ipv4Addr, TcpListener, TcpStream};
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use url::Url;

use crate::api::{Core, Response};
use crate::remote::{Client, Error, device_name, platform, server_address};

/// How long someone may take in the browser.
const WAIT: Duration = Duration::from_secs(10 * 60);
const BACK: &str = "/signed-in";

/// The addresses typed on the Server page: home, and away when there's another.
fn addresses(body: &Value) -> Result<(String, Option<String>), String> {
    let home = server_address(body["address"].as_str().unwrap_or(""))?;
    let away = match body["away"].as_str().map(str::trim).filter(|a| !a.is_empty()) {
        Some(a) => Some(server_address(a).map_err(|e| format!("Away address: {e}"))?).filter(|a| *a != home),
        None => None,
    };
    Ok((home, away))
}

impl Core {
    /// What a server's provider is called, or "" when it has none. Tells which of the
    /// addresses answered, too.
    fn provider(home: &str, away: Option<&str>) -> Result<(String, String), Error> {
        let ask = |address: &str| Client::new(address, None).json("GET", "/api/info", None);
        let mut used = home;
        let mut info = ask(home);
        if let (Err(Error::Network(_)), Some(away)) = (&info, away) {
            used = away;
            info = ask(away);
        }
        Ok((info?["singleSignOn"].as_str().unwrap_or("").to_string(), used.to_string()))
    }

    /// Whether the typed server has another way to sign in, for the button.
    pub(crate) fn sign_in_options(&self, body: Value) -> Response {
        let name = addresses(&body)
            .ok()
            .and_then(|(home, away)| Self::provider(&home, away.as_deref()).ok())
            .map(|(name, _)| name)
            .unwrap_or_default();
        Response::json(&json!({"singleSignOn": name})).no_store()
    }

    /// Opens the server's provider with `open`, waits for the browser to come back, and
    /// signs in. Another call, or [`Core::stop_browser_sign_in`], ends the wait.
    pub fn browser_sign_in(&self, body: &[u8], open: impl FnOnce(&Url) -> bool) -> Response {
        let turn = self.server.browser.fetch_add(1, Ordering::SeqCst) + 1;
        let body: Value = serde_json::from_slice(body).unwrap_or(Value::Null);
        let (home, away) = match addresses(&body) {
            Ok(found) => found,
            Err(e) => return Response::error(400, &e),
        };
        let used = match Self::provider(&home, away.as_deref()) {
            Ok((name, _)) if name.is_empty() => return Response::error(409, "This server has no single sign-on."),
            Ok((_, used)) => used,
            Err(Error::Status(..)) => return Response::error(422, "That address isn't a Monterrey server."),
            Err(e) => return Response::error(502, &e.message()),
        };
        let mut secret = [0u8; 32];
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0));
        let (Ok(listener), Ok(())) = (listener, getrandom::fill(&mut secret)) else {
            return Response::error(500, "Monterrey couldn't wait for the browser. Try again.");
        };
        let verifier = URL_SAFE_NO_PAD.encode(secret);
        let port = listener.local_addr().map(|a| a.port()).unwrap_or_default();
        let Ok(mut url) = Url::parse(&format!("{used}/api/auth/oidc")) else {
            return Response::error(400, "That address isn't right.");
        };
        url.query_pairs_mut()
            .append_pair("redirect", &format!("http://127.0.0.1:{port}{BACK}"))
            .append_pair("challenge", &URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes())));
        if !open(&url) {
            return Response::error(500, "Monterrey couldn't open your browser.");
        }
        let Some(code) = self.wait_for_browser(&listener, turn) else {
            return Response::error(408, "The sign-in in your browser wasn't finished.");
        };
        let device = device_name();
        let ask = json!({"code": code, "verifier": verifier, "deviceName": device, "platform": platform()});
        match Client::new(&used, None).json("POST", "/api/auth/oidc/finish", Some(&ask)) {
            Ok(reply) => self.signed_in(&reply, &body, home, away, used, device),
            Err(Error::Status(s, m)) => Response::error(s, &m),
            Err(e) => Response::error(502, &e.message()),
        }
    }

    pub(crate) fn stop_browser_sign_in(&self) -> Response {
        self.server.browser.fetch_add(1, Ordering::SeqCst);
        Response::no_content()
    }

    fn wait_for_browser(&self, listener: &TcpListener, turn: u64) -> Option<String> {
        listener.set_nonblocking(true).ok()?;
        let until = Instant::now() + WAIT;
        while Instant::now() < until && self.server.browser.load(Ordering::SeqCst) == turn {
            match listener.accept() {
                Ok((stream, _)) => {
                    if let Some(code) = answer(stream) {
                        return Some(code);
                    }
                }
                Err(_) => std::thread::sleep(Duration::from_millis(100)),
            }
        }
        None
    }
}

/// Answers the browser with a page to close, and returns the code it brought. Anything
/// else that knocks is turned away.
fn answer(mut stream: TcpStream) -> Option<String> {
    stream.set_nonblocking(false).ok()?;
    stream.set_read_timeout(Some(Duration::from_secs(5))).ok()?;
    let mut head = Vec::new();
    let mut part = [0u8; 2048];
    while head.len() < 16 << 10 && !head.windows(4).any(|w| w == b"\r\n\r\n") {
        match stream.read(&mut part) {
            Ok(n) if n > 0 => head.extend_from_slice(&part[..n]),
            _ => break,
        }
    }
    let code = code_in(&String::from_utf8_lossy(&head));
    let (status, text) = match code {
        Some(_) => ("200 OK", "You can close this page and go back to Monterrey."),
        None => ("404 Not Found", "There's nothing here."),
    };
    let page = format!(
        "<!doctype html><meta charset=utf-8><meta name=viewport content=\"width=device-width\"><title>Monterrey</title>\
         <body style=\"font:18px/1.5 Georgia,serif;margin:20vh auto;max-width:28em;padding:0 1em;text-align:center\">\
         <p>{text}"
    );
    let _ = write!(
        stream,
        "HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\n\
         Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n{page}",
        page.len()
    );
    code
}

fn code_in(request: &str) -> Option<String> {
    let path = request.strip_prefix("GET ")?.split(' ').next()?;
    let url = Url::parse("http://127.0.0.1").ok()?.join(path).ok()?;
    if url.path() != BACK {
        return None;
    }
    url.query_pairs().find(|(k, v)| k == "code" && !v.is_empty()).map(|(_, v)| v.into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_the_code_the_browser_brings() {
        assert_eq!(code_in("GET /signed-in?code=a-b_c HTTP/1.1\r\nHost: x\r\n\r\n").as_deref(), Some("a-b_c"));
        for other in [
            "GET /favicon.ico HTTP/1.1\r\n",
            "GET /signed-in HTTP/1.1\r\n",
            "GET /signed-in?code= HTTP/1.1\r\n",
            "POST /signed-in?code=x HTTP/1.1\r\n",
            "GET /other?code=x HTTP/1.1\r\n",
            "",
        ] {
            assert_eq!(code_in(other), None, "{other}");
        }
    }
}
