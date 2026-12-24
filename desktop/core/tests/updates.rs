//! The check for a newer release (B1.7), against a stand-in for GitHub.

use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::mpsc;

use monterrey_core::Store;
use monterrey_core::api::{Core, Request};
use serde_json::{Value, json};

fn call(core: &Core, method: &str, path: &str, body: Value) -> (u16, Value) {
    let body = if body.is_null() { Vec::new() } else { body.to_string().into_bytes() };
    let r = core.handle(&Request { method, path, query: "", body: &body });
    (r.status, serde_json::from_slice(&r.body).unwrap_or(Value::Null))
}

/// Gives each request the next answer and passes on what was asked.
fn github(answers: Vec<(&'static str, String)>) -> (String, mpsc::Receiver<String>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}/latest", listener.local_addr().unwrap());
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        for (status, body) in answers {
            let (mut stream, _) = listener.accept().unwrap();
            let mut asked = [0; 4096];
            let n = stream.read(&mut asked).unwrap();
            tx.send(String::from_utf8_lossy(&asked[..n]).into_owned()).unwrap();
            write!(stream, "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len())
                .unwrap();
        }
    });
    (address, rx)
}

#[test]
fn a_newer_release_is_offered_and_can_be_closed() {
    let dir = tempfile::tempdir().unwrap();
    let open = || Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let core = open();
    let endpoint = "/api/local/updates";
    let (_, first) = call(&core, "GET", endpoint, Value::Null);
    assert_eq!((&first["check"], &first["newer"], &first["checkedAt"]), (&json!(false), &Value::Null, &json!(0)));
    core.check_updates(); // off, so it asks nobody
    assert_eq!(call(&core, "GET", endpoint, Value::Null).1, first);

    let release = |tag: &str, page: &str| {
        json!({"tag_name": tag, "html_url": page, "body": "# Cafe\r\n\r\n## Breaking changes\r\n\r\nNone.\r\n\r\n## Install\r\n\r\nx"})
            .to_string()
    };
    let (address, asked) = github(vec![
        ("404 Not Found", "{}".into()),
        ("200 OK", release("v99.0.0", "https://github.com/s4njee/cafe/releases/tag/v99.0.0")),
        ("403 Forbidden", "{}".into()),
        ("200 OK", release("v99.1.0", "https://elsewhere.example/")),
        ("200 OK", release("v0.0.1", "https://github.com/s4njee/cafe/releases/tag/v0.0.1")),
        ("200 OK", release("soon", "")),
    ]);
    let check = |core: &Core| {
        core.check_updates_at(&address);
        call(core, "GET", endpoint, Value::Null).1
    };
    let none = check(&core);
    assert_eq!((&none["newer"], &none["error"]), (&Value::Null, &json!("")));
    assert!(none["checkedAt"].as_i64().unwrap() > 0);
    let request = asked.recv().unwrap().to_lowercase();
    assert!(!request.contains(env!("CARGO_PKG_VERSION")) && !request.contains("cookie"), "{request}");

    let found = check(&core);
    assert_eq!(
        found["newer"],
        json!({"version": "99.0.0", "page": "https://github.com/s4njee/cafe/releases/tag/v99.0.0", "notes": "## Breaking changes\n\nNone."})
    );
    assert_eq!(found["dismissed"], false);
    assert_eq!(call(&core, "PUT", endpoint, json!({"dismiss": "99.0.0"})).1["dismissed"], true);

    // A failed check says so and keeps what was known.
    let failed = check(&core);
    assert!(failed["error"].as_str().unwrap().contains("403") && failed["newer"]["version"] == "99.0.0", "{failed}");

    // A later version is offered again, and only GitHub is linked to.
    let later = check(&core);
    assert_eq!((&later["dismissed"], &later["error"]), (&json!(false), &json!("")));
    assert_eq!(later["newer"]["page"], "https://github.com/s4njee/cafe/releases");

    assert_eq!(check(&core)["newer"], Value::Null);
    assert_ne!(check(&core)["error"], "");

    // The choice is kept, and nothing else changes it.
    assert_eq!(call(&core, "PUT", endpoint, json!({"check": "yes"})).0, 400);
    assert_eq!(call(&core, "PUT", endpoint, json!({"check": true})).1["check"], true);
    assert_eq!(call(&open(), "GET", endpoint, Value::Null).1["check"], true);
}
