//! Talking to a Monterrey server: a small blocking HTTP(S) client and the rules
//! for server addresses (the same as the iPad app's, app/lib/data/api.dart).

use std::io::{Read, Write};
use std::net::IpAddr;
use std::path::Path;
use std::sync::OnceLock;
use std::time::Duration;

use serde_json::Value;
use ureq::Agent;

/// The version of the server's API spoken here (server/internal/httpapi.APIVersion).
const API_VERSION: i64 = 1;

/// Why a request failed: the network, or the server's answer.
#[derive(Debug, Clone, PartialEq)]
pub enum Error {
    /// The server couldn't be reached (offline, refused, timed out, bad TLS).
    Network(String),
    /// The server answered with an error status and message.
    Status(u16, String),
}

impl Error {
    pub fn message(&self) -> String {
        match self {
            Error::Network(e) => network_message(e),
            Error::Status(_, m) => m.clone(),
        }
    }
    /// The server no longer accepts the token (revoked, or the user was removed).
    pub fn signed_out(&self) -> bool {
        matches!(self, Error::Status(401, _))
    }
}

/// A response passed on as it is (book resources, comic pages, covers).
pub struct Reply {
    pub status: u16,
    pub mime: String,
    pub cache: Option<String>,
    pub body: Vec<u8>,
}

pub(crate) struct DownloadReply {
    pub(crate) name: Option<String>,
    pub(crate) etag: Option<String>,
    pub(crate) mime: Option<String>,
}

fn agent() -> &'static Agent {
    static AGENT: OnceLock<Agent> = OnceLock::new();
    AGENT.get_or_init(|| {
        Agent::config_builder()
            .http_status_as_error(false)
            .timeout_connect(Some(Duration::from_secs(5)))
            .timeout_recv_response(Some(Duration::from_secs(30)))
            .user_agent(concat!("MonterreyDesktop/", env!("CARGO_PKG_VERSION")))
            .build()
            .into()
    })
}

/// Largest response read into memory (a big comic page or an EPUB resource).
const MAX_BODY: u64 = 256 << 20;

/// Whether a server answers `/healthz` quickly (PAR-3: home and away addresses).
pub fn healthy(base: &str) -> bool {
    static AGENT: OnceLock<Agent> = OnceLock::new();
    let agent = AGENT.get_or_init(|| {
        Agent::config_builder()
            .http_status_as_error(false)
            .timeout_global(Some(Duration::from_secs(4)))
            .user_agent(concat!("MonterreyDesktop/", env!("CARGO_PKG_VERSION")))
            .build()
            .into()
    });
    agent.get(format!("{}/healthz", base.trim_end_matches('/'))).call().is_ok_and(|r| r.status() == 200)
}

/// The addresses this computer would use to reach the internet, as a cheap sign that
/// the network changed. Connecting a UDP socket sends nothing.
pub fn network_signature() -> String {
    let local = |bind: &str, to: &str| {
        let socket = std::net::UdpSocket::bind(bind).ok()?;
        socket.connect(to).ok()?;
        socket.local_addr().ok().map(|a| a.ip().to_string())
    };
    [local("0.0.0.0:0", "192.0.2.1:9"), local("[::]:0", "[2001:db8::1]:9")]
        .into_iter()
        .flatten()
        .collect::<Vec<_>>()
        .join(" ")
}

#[derive(Clone)]
pub struct Client {
    base: String,
    token: Option<String>,
}

impl Client {
    /// `base` is a normalized address from [`server_address`].
    pub fn new(base: &str, token: Option<String>) -> Self {
        Self { base: base.trim_end_matches('/').to_string(), token }
    }

    fn request(
        &self,
        method: &str,
        path: &str,
        body: Option<&Value>,
    ) -> Result<ureq::http::Response<ureq::Body>, Error> {
        self.request_with(method, path, body, &[])
    }

    fn request_with(
        &self,
        method: &str,
        path: &str,
        body: Option<&Value>,
        headers: &[(&str, &str)],
    ) -> Result<ureq::http::Response<ureq::Body>, Error> {
        let mut builder = ureq::http::Request::builder()
            .method(method)
            .uri(format!("{}{path}", self.base))
            .header("X-Monterrey-Client", concat!("desktop/", env!("CARGO_PKG_VERSION")));
        if let Some(t) = &self.token {
            // Everything is asked for, private books too: this computer hides them itself.
            builder = builder.header("Authorization", format!("Bearer {t}")).header("X-Monterrey-Private", "include");
        }
        for &(name, value) in headers {
            builder = builder.header(name, value);
        }
        let result = match body {
            Some(b) => {
                let bytes = serde_json::to_vec(b).unwrap_or_default();
                let req = builder
                    .header("Content-Type", "application/json")
                    .body(bytes)
                    .map_err(|e| Error::Network(e.to_string()))?;
                agent().run(req)
            }
            None => {
                let req = builder.body(()).map_err(|e| Error::Network(e.to_string()))?;
                agent().run(req)
            }
        };
        result.map_err(|e| Error::Network(short(&e.to_string())))
    }

    /// Fails when the server speaks another version of the API. Anything else that's wrong
    /// with it is left for the request that follows.
    pub(crate) fn same_api(&self) -> Result<(), Error> {
        let info = match self.json("GET", "/api/info", None) {
            Err(e @ Error::Network(_)) => return Err(e),
            Err(_) => return Ok(()),
            Ok(info) => info,
        };
        let message = match info["apiVersion"].as_i64() {
            Some(v) if v > API_VERSION => "This program is too old for this server. Please update Monterrey Desktop.",
            Some(v) if v < API_VERSION => "This server is too old for this program. Please update the server.",
            _ => return Ok(()),
        };
        Err(Error::Status(426, message.into()))
    }

    pub(crate) fn pdf_range(
        &self,
        path: &str,
        fingerprint: &str,
        start: u64,
        end: u64,
        size: u64,
    ) -> Result<Vec<u8>, Error> {
        let range = format!("bytes={start}-{}", end - 1);
        let etag = format!("\"{fingerprint}\"");
        let mut response = self.request_with(
            "GET",
            path,
            None,
            &[("Range", &range), ("If-Match", &etag), ("Accept-Encoding", "identity")],
        )?;
        let status = response.status().as_u16();
        if status != 206 {
            return Err(Error::Status(status, "Could not read this PDF range from the server.".into()));
        }
        let expected = format!("bytes {start}-{}/{size}", end - 1);
        if response.headers().get("content-range").and_then(|v| v.to_str().ok()) != Some(expected.as_str())
            || response.headers().get("etag").and_then(|v| v.to_str().ok()) != Some(etag.as_str())
        {
            return Err(Error::Status(412, "The server PDF changed. Open it again.".into()));
        }
        let bytes = response
            .body_mut()
            .with_config()
            .limit(end - start)
            .read_to_vec()
            .map_err(|e| Error::Network(short(&e.to_string())))?;
        if bytes.len() as u64 != end - start {
            return Err(Error::Network("The PDF range ended early.".into()));
        }
        Ok(bytes)
    }

    /// Sends a JSON request and returns the JSON answer (Null for 204).
    /// Error statuses become [`Error::Status`] with the server's message.
    pub fn json(&self, method: &str, path: &str, body: Option<&Value>) -> Result<Value, Error> {
        let mut res = self.request(method, path, body)?;
        let status = res.status().as_u16();
        let bytes = res
            .body_mut()
            .with_config()
            .limit(MAX_BODY)
            .read_to_vec()
            .map_err(|e| Error::Network(short(&e.to_string())))?;
        let value: Value = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
        if (200..300).contains(&status) {
            return Ok(value);
        }
        let message =
            value["error"].as_str().map(String::from).unwrap_or_else(|| format!("The server answered {status}."));
        Err(Error::Status(status, message))
    }

    /// GETs a resource and returns it whatever the status, except 401.
    pub fn get(&self, path: &str) -> Result<Reply, Error> {
        let mut res = self.request("GET", path, None)?;
        let status = res.status().as_u16();
        let header = |name: &str| res.headers().get(name).and_then(|v| v.to_str().ok()).map(String::from);
        let mime = header("content-type").unwrap_or_else(|| "application/octet-stream".into());
        let cache = header("cache-control");
        let body = res
            .body_mut()
            .with_config()
            .limit(MAX_BODY)
            .read_to_vec()
            .map_err(|e| Error::Network(short(&e.to_string())))?;
        if status == 401 {
            return Err(Error::Status(401, "sign in required".into()));
        }
        Ok(Reply { status, mime, cache, body })
    }

    /// Streams a file to `dest` and returns its name, fingerprint and MIME type
    /// as reported by the server.
    pub(crate) fn download(
        &self,
        path: &str,
        dest: &Path,
        mut progress: impl FnMut(u64, Option<u64>) -> bool,
    ) -> Result<DownloadReply, Error> {
        // What's already in `dest` is kept and the rest asked for (PAR-3: paused and
        // interrupted downloads resume). A server that sends the whole file starts it over.
        let offset = std::fs::metadata(dest).map(|m| m.len()).unwrap_or(0);
        let range = format!("bytes={offset}-");
        let headers: &[(&str, &str)] =
            if offset > 0 { &[("Range", &range), ("Accept-Encoding", "identity")] } else { &[] };
        let mut res = self.request_with("GET", path, None, headers)?;
        let status = res.status().as_u16();
        if status == 416 && offset > 0 {
            drop(res);
            std::fs::remove_file(dest).map_err(|e| Error::Network(short(&e.to_string())))?;
            return self.download(path, dest, progress);
        }
        if !(200..300).contains(&status) {
            let bytes = res.body_mut().with_config().limit(64 << 10).read_to_vec().unwrap_or_default();
            let value: Value = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
            let message =
                value["error"].as_str().map(String::from).unwrap_or_else(|| format!("The server answered {status}."));
            return Err(Error::Status(status, message));
        }
        let header = |name: &str| res.headers().get(name).and_then(|v| v.to_str().ok()).map(String::from);
        let resumed = status == 206 && offset > 0;
        if resumed && header("content-range").is_none_or(|r| !r.starts_with(&format!("bytes {offset}-"))) {
            return Err(Error::Network("The server sent the wrong part of the file.".into()));
        }
        let name = header("content-disposition").as_deref().and_then(disposition_filename);
        let etag = header("etag").map(|v| v.trim_matches('"').to_string());
        let length = header("content-length").and_then(|v| v.parse::<u64>().ok());
        let start = if resumed { offset } else { 0 };
        let total = length.map(|n| n + start);
        let mime = header("content-type").map(|v| v.split(';').next().unwrap_or(&v).trim().to_string());
        let mut write = || -> std::io::Result<()> {
            let mut file = if resumed {
                std::fs::OpenOptions::new().append(true).open(dest)?
            } else {
                std::fs::File::create(dest)?
            };
            let mut reader = res.body_mut().with_config().limit(u64::MAX).reader();
            let mut buffer = [0; 64 << 10];
            let mut written = start;
            loop {
                if !progress(written, total) {
                    file.flush()?;
                    return Err(std::io::Error::other("Download cancelled."));
                }
                let n = reader.read(&mut buffer)?;
                if n == 0 {
                    break;
                }
                file.write_all(&buffer[..n])?;
                written += n as u64;
            }
            file.flush()?;
            if total.is_some_and(|total| total != written) {
                return Err(std::io::Error::other("The download ended early."));
            }
            file.sync_all()
        };
        // A partial file stays for the next try; the caller removes what it gives up on.
        write().map_err(|e| Error::Network(short(&e.to_string())))?;
        Ok(DownloadReply { name, etag, mime })
    }
}

/// Says what went wrong reaching a server and what to try (backlog-v1.md L7.1),
/// from the HTTP client's own words, which follow in brackets for a bug report.
pub(crate) fn network_message(raw: &str) -> String {
    let has = |words: &[&str]| words.iter().any(|w| raw.contains(w));
    let said = if has(&["No space left", "os error 28", "os error 112", "not enough space"]) {
        "This computer's disk is full. Free some space, then try again."
    } else if has(&["certificate", "Certificate"]) {
        "The server's HTTPS certificate isn't trusted. A self-signed certificate won't work: use an \
         address with a trusted certificate, or the server's http:// address on your home network."
    } else if has(&["InvalidContentType", "corrupt message"]) {
        "That address doesn't speak HTTPS. Try it with http:// instead."
    } else if has(&["Connection refused", "os error 111", "os error 61", "os error 10061"]) {
        "Nothing answered at that address. Check the port number, and that the server is running."
    } else if has(&["lookup address", "Name or service not known", "nodename nor servname", "No such host"]) {
        "That server name wasn't found. Check the address for typing mistakes."
    } else if has(&["timeout", "timed out", "Timeout"]) {
        "The server didn't answer in time. Check that it is running and that this computer is on \
         its network, or add an away address."
    } else {
        "The server can't be reached. Check the address, and that the server is running."
    };
    format!("{said} ({raw})")
}

fn short(message: &str) -> String {
    message.chars().take(160).collect()
}

/// The `filename` of a Content-Disposition header, reduced to a plain file name.
pub(crate) fn disposition_filename(header: &str) -> Option<String> {
    let mut name = None;
    for part in header.split(';').map(str::trim) {
        if let Some(v) = part.strip_prefix("filename*=") {
            // RFC 5987: charset''percent-encoded
            let v = v.splitn(3, '\'').nth(2).unwrap_or(v);
            name = Some(crate::util::percent_decode(v));
        } else if let Some(v) = part.strip_prefix("filename=")
            && name.is_none()
        {
            name = Some(v.trim_matches('"').replace("\\\"", "\""));
        }
    }
    let name = name?;
    let base = name.rsplit(['/', '\\']).next().unwrap_or("").trim();
    (!base.is_empty() && base != "." && base != ".." && !base.starts_with('.')).then(|| base.to_string())
}

const ADDRESS_HELP: &str = "Enter a server address such as 192.168.1.10:8080.";

/// Normalizes a typed server address to `scheme://host[:port]`.
///
/// Plain HTTP is allowed only on the local network (private and link-local
/// addresses, `.local` names, and this computer); anything else needs HTTPS.
/// Without a scheme, local hosts get `http` and others `https`.
pub fn server_address(input: &str) -> Result<String, String> {
    let value = input.trim();
    let (explicit, scheme, rest) = match value.split_once("://") {
        Some((s, rest)) => (true, s.to_ascii_lowercase(), rest),
        None => (false, "https".to_string(), value),
    };
    if scheme != "http" && scheme != "https" {
        return Err(ADDRESS_HELP.into());
    }
    let rest = rest.strip_suffix('/').unwrap_or(rest);
    if rest.is_empty() || rest.contains(['/', '?', '#', '@', ' ']) {
        return Err(ADDRESS_HELP.into());
    }
    let (host, port) = if let Some(inner) = rest.strip_prefix('[') {
        let (h, after) = inner.split_once(']').ok_or(ADDRESS_HELP)?;
        let port = match after {
            "" => None,
            p => Some(p.strip_prefix(':').ok_or(ADDRESS_HELP)?),
        };
        (h.to_string(), port)
    } else {
        match rest.rsplit_once(':') {
            Some((h, p)) if !h.contains(':') => (h.to_string(), Some(p)),
            Some(_) => return Err(ADDRESS_HELP.into()), // bare IPv6 needs brackets
            None => (rest.to_string(), None),
        }
    };
    let host = host.to_ascii_lowercase();
    if host.is_empty()
        || (host.parse::<IpAddr>().is_err() && !host.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '.'))
    {
        return Err(ADDRESS_HELP.into());
    }
    let port = match port {
        None => None,
        Some(p) => match p.parse::<u16>() {
            Ok(n) if n > 0 => Some(n),
            _ => return Err(ADDRESS_HELP.into()),
        },
    };
    let local = local_host(&host);
    if scheme == "http" && explicit && !local {
        return Err("Use HTTPS for servers outside your local network.".into());
    }
    let scheme = if !explicit && local { "http" } else { scheme.as_str() };
    let host = if host.contains(':') { format!("[{host}]") } else { host };
    Ok(match port {
        Some(p) => format!("{scheme}://{host}:{p}"),
        None => format!("{scheme}://{host}"),
    })
}

/// Splits an invite link (B14.2) into the server's address, as it was written, and the
/// secret after the #. None when it isn't one. Shared cases: design/invite-links.json.
pub fn invite_link(link: &str) -> Option<(&str, &str)> {
    let (page, invite) = link.trim().split_once('#')?;
    let address = page.strip_suffix('/').unwrap_or(page).strip_suffix("/join")?;
    let (scheme, host) = address.split_once("://").unwrap_or(("https", address));
    let known = scheme.eq_ignore_ascii_case("http") || scheme.eq_ignore_ascii_case("https");
    let secret = invite.len() == 43 && invite.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
    (known && secret && !host.is_empty() && !host.contains(['/', '?', '@', ' '])).then_some((address, invite))
}

/// Private, link-local, carrier-grade NAT (Tailscale) and loopback addresses,
/// `.local` names and `localhost`.
pub fn local_host(host: &str) -> bool {
    let host = host.trim_start_matches('[').trim_end_matches(']');
    match host.parse::<IpAddr>() {
        Ok(IpAddr::V4(a)) => {
            let o = a.octets();
            a.is_private() || a.is_loopback() || a.is_link_local() || (o[0] == 100 && (64..128).contains(&o[1]))
        }
        Ok(IpAddr::V6(a)) => {
            let s = a.segments();
            a.is_loopback() || (s[0] & 0xfe00) == 0xfc00 || (s[0] & 0xffc0) == 0xfe80
        }
        Err(_) => host == "localhost" || host.ends_with(".local"),
    }
}

/// The host part of a normalized address, for showing ("192.168.1.10:8080").
pub fn address_label(address: &str) -> String {
    address.split_once("://").map_or(address, |(_, rest)| rest).to_string()
}

/// What this computer is called on the server's device list.
pub fn device_name() -> String {
    let name = std::fs::read_to_string("/etc/hostname")
        .or_else(|_| std::fs::read_to_string("/proc/sys/kernel/hostname"))
        .ok()
        .or_else(|| std::env::var("COMPUTERNAME").ok())
        .or_else(|| std::env::var("HOSTNAME").ok())
        .map(|n| n.trim().to_string())
        .filter(|n| !n.is_empty());
    match name {
        Some(n) => n.chars().take(64).collect(),
        None => "Desktop".into(),
    }
}

/// The platform the server shows next to the device ("linux", "macos", "windows").
pub fn platform() -> &'static str {
    std::env::consts::OS
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invite_links() {
        let shared: serde_json::Value =
            serde_json::from_str(include_str!("../../../design/invite-links.json")).unwrap();
        for case in shared["cases"].as_array().unwrap() {
            let found = invite_link(case["link"].as_str().unwrap());
            assert_eq!(found.map(|f| f.0), case["address"].as_str(), "{case}");
            assert_eq!(found.map(|f| f.1), case["invite"].as_str(), "{case}");
        }
    }

    #[test]
    fn addresses() {
        assert_eq!(server_address("192.168.1.10:8080").unwrap(), "http://192.168.1.10:8080");
        assert_eq!(server_address(" attic.local:8080/ ").unwrap(), "http://attic.local:8080");
        assert_eq!(server_address("localhost:8080").unwrap(), "http://localhost:8080");
        assert_eq!(server_address("http://127.0.0.1:8080").unwrap(), "http://127.0.0.1:8080");
        assert_eq!(server_address("books.example.com").unwrap(), "https://books.example.com");
        assert_eq!(server_address("https://192.168.1.10").unwrap(), "https://192.168.1.10");
        assert_eq!(server_address("[fd00::1]:8080").unwrap(), "http://[fd00::1]:8080");
        assert_eq!(server_address("100.101.1.2:80").unwrap(), "http://100.101.1.2:80");
        assert!(server_address("http://books.example.com").is_err());
        assert!(server_address("ftp://192.168.1.10").is_err());
        assert!(server_address("192.168.1.10:0").is_err());
        assert!(server_address("192.168.1.10/books").is_err());
        assert!(server_address("user@192.168.1.10").is_err());
        assert!(server_address("fd00::1").is_err());
        assert!(server_address("").is_err());
    }

    #[test]
    fn content_disposition() {
        assert_eq!(disposition_filename("attachment; filename=\"Middlemarch.epub\""), Some("Middlemarch.epub".into()));
        assert_eq!(disposition_filename("attachment; filename*=utf-8''Caf%C3%A9.epub"), Some("Café.epub".into()));
        assert_eq!(disposition_filename("attachment; filename=\"../../etc/passwd\""), Some("passwd".into()));
        assert_eq!(disposition_filename("attachment; filename=\"..\""), None);
        assert_eq!(disposition_filename("attachment"), None);
    }
}

#[cfg(test)]
mod network_message_tests {
    use super::network_message;

    // The client's words for each case, as seen on Linux (backlog-v1.md L7.1).
    #[test]
    fn each_failure_names_its_next_step() {
        let cases = [
            ("io: Connection refused (os error 111)", "Nothing answered"),
            ("io: failed to lookup address information: Name or service not known", "That server name wasn't found"),
            ("timeout: connect", "The server didn't answer in time"),
            (
                "io: invalid peer certificate: Other(OtherError(CaUsedAsEndEntity))",
                "The server's HTTPS certificate isn't trusted",
            ),
            ("io: invalid peer certificate: UnknownIssuer", "The server's HTTPS certificate isn't trusted"),
            ("io: received corrupt message of type InvalidContentType", "That address doesn't speak HTTPS"),
            ("No space left on device (os error 28)", "This computer's disk is full"),
            ("something new", "The server can't be reached"),
        ];
        for (raw, want) in cases {
            let said = network_message(raw);
            assert!(said.starts_with(want) && said.ends_with(&format!("({raw})")), "{raw}: {said}");
        }
    }
}
