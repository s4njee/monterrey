//! A server this program is too old for says so, and nothing waiting to be sent is lost (B1.9).
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

use monterrey_core::{Core, MemorySecrets, Request, Secrets, Store};
use serde_json::{Value, json};

const UPDATE: &str = "This server needs version 9.0.0 of the desktop app or later. Please update it.";

/// Says it has `api`, answers everything else 426, and keeps what each request said it was.
fn server(api: i64) -> (String, Arc<Mutex<Vec<String>>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    let said = Arc::new(Mutex::new(Vec::new()));
    let seen = said.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let mut input = BufReader::new(stream);
            let mut line = String::new();
            let _ = input.read_line(&mut line);
            let mut length = 0;
            loop {
                let mut header = String::new();
                if input.read_line(&mut header).unwrap_or(0) == 0 || header == "\r\n" {
                    break;
                }
                let header = header.to_lowercase();
                if let Some(n) = header.strip_prefix("content-length:") {
                    length = n.trim().parse().unwrap();
                }
                if let Some(v) = header.strip_prefix("x-monterrey-client:") {
                    seen.lock().unwrap().push(v.trim().into());
                }
            }
            let _ = input.by_ref().take(length).read_to_end(&mut Vec::new());
            let (status, body) = match line.split_whitespace().nth(1) {
                Some("/healthz") => ("200 OK", json!("ok")),
                Some("/api/info") => ("200 OK", json!({"service": "monterrey", "apiVersion": api})),
                _ => ("426 Upgrade Required", json!({"error": UPDATE, "oldest": "9.0.0"})),
            };
            let body = body.to_string();
            let _ = write!(
                input.into_inner(),
                "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            );
        }
    });
    (address, said)
}

fn sign_in(address: &str) -> (u16, String) {
    let root = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(root.path().join("data"), root.path().join("cache")));
    let body = serde_json::to_vec(&json!({"address": address, "username": "reader", "password": "secret"})).unwrap();
    let r = core.handle(&Request { method: "POST", path: "/api/local/server/sign-in", query: "", body: &body });
    let said: Value = serde_json::from_slice(&r.body).unwrap();
    (r.status, said["error"].as_str().unwrap_or_default().to_string())
}

#[test]
fn signing_in_says_which_one_to_update() {
    let (address, said) = server(1);
    assert_eq!(sign_in(&address), (426, UPDATE.into()));
    assert!(said.lock().unwrap().iter().all(|v| *v == concat!("desktop/", env!("CARGO_PKG_VERSION"))));
    assert_eq!(said.lock().unwrap().len(), 2);
    let (status, message) = sign_in(&server(2).0);
    assert!(status == 426 && message.contains("update Monterrey Desktop"), "{status} {message}");
    let (status, message) = sign_in(&server(0).0);
    assert!(status == 426 && message.contains("update the server"), "{status} {message}");
}

#[test]
fn what_waits_to_be_sent_is_kept() {
    let (address, _) = server(1);
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir(&data).unwrap();
    let account = json!({"url": address, "name": "Fixture", "username": "fixture", "userId": 1, "deviceId": 2,
        "deviceName": "desktop"});
    let change = json!({"kind": "highlight", "bookId": "a", "id": "one", "updatedAt": 5, "value": {"note": "mine"}});
    // The library was just read, so sending comes first.
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as i64;
    let file = json!({"schemaVersion": 1, "account": account, "outbox": [change], "libraryAt": now});
    std::fs::write(data.join("server.json"), file.to_string()).unwrap();
    let secrets = MemorySecrets::default();
    secrets.set(&format!("fixture@{address}"), "synthetic-credential").unwrap();
    let core = Core::with_secrets(Store::open(data.clone(), dir.path().join("cache")), Box::new(secrets));
    assert_eq!(core.sync_now(true), Err(UPDATE.into()));
    let status = core.server.status(0);
    assert_eq!(status["error"], UPDATE, "{status}");
    assert_ne!(status["state"], "expired");
    let kept: Value = serde_json::from_slice(&std::fs::read(data.join("server.json")).unwrap()).unwrap();
    assert_eq!(kept["outbox"][0]["id"], "one", "{kept}");
    // Not put off, as a change the server refuses is.
    assert_eq!(kept["outbox"][0]["attempts"].as_i64().unwrap_or(0), 0, "{kept}");
}
