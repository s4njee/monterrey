//! What the desktop says when signing in to a server goes wrong (backlog-v1.md
//! L7.1): each message names the problem and the next step.
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::thread;

use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

/// A server that answers every login with 401 and says whether it needs setup.
fn fake_server(needs_setup: bool) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let mut reader = BufReader::new(stream);
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            let mut length = 0;
            loop {
                let mut header = String::new();
                reader.read_line(&mut header).unwrap();
                if header.trim().is_empty() {
                    break;
                }
                if let Some(v) = header.to_ascii_lowercase().strip_prefix("content-length:") {
                    length = v.trim().parse().unwrap();
                }
            }
            reader.by_ref().take(length).read_to_end(&mut Vec::new()).unwrap();
            let (status, body) = if line.starts_with("GET /api/setup") {
                ("200 OK", json!({ "needsSetup": needs_setup }))
            } else {
                ("401 Unauthorized", json!({ "error": "wrong username or password" }))
            };
            let body = body.to_string();
            let mut stream = reader.into_inner();
            write!(
                stream,
                "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            )
            .unwrap();
        }
    });
    address
}

fn sign_in(address: &str) -> (u16, String) {
    let root = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(root.path().join("data"), root.path().join("cache")));
    let body = serde_json::to_vec(&json!({ "address": address, "username": "reader", "password": "secret" })).unwrap();
    let r = core.handle(&Request { method: "POST", path: "/api/local/server/sign-in", query: "", body: &body });
    let said: Value = serde_json::from_slice(&r.body).unwrap();
    (r.status, said["error"].as_str().unwrap_or_default().to_string())
}

#[test]
fn a_server_with_no_accounts_says_to_create_one() {
    let address = fake_server(true);
    let (status, message) = sign_in(&address);
    assert_eq!(status, 409);
    assert!(message.starts_with("This server has no accounts yet. Open http://127.0.0.1:"), "{message}");
}

#[test]
fn a_wrong_password_says_so() {
    let (status, message) = sign_in(&fake_server(false));
    assert_eq!((status, message.as_str()), (401, "The username or password isn't right."));
}

#[test]
fn nothing_listening_says_to_check_the_port() {
    let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let (status, message) = sign_in(&format!("http://127.0.0.1:{port}"));
    assert_eq!(status, 502);
    assert!(message.starts_with("Nothing answered at that address. Check the port number"), "{message}");
}
