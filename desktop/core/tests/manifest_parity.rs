//! Compares what the desktop and a running server make of the same EPUBs (B2.9): the
//! manifest a reader opens, and the positions that places are saved with.
//!
//!   tools/with-test-server.sh <server binary> \
//!     cargo test --manifest-path desktop/Cargo.toml -p monterrey-core --test manifest_parity -- --nocapture
//!
//! Every EPUB on the server is downloaded and opened as a book of this computer's.

use std::collections::BTreeMap;

use monterrey_core::remote::Client;
use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

/// The first few places where two values differ, by their path.
fn differences(path: &str, server: &Value, desktop: &Value, found: &mut Vec<String>) {
    match (server, desktop) {
        (Value::Object(a), Value::Object(b)) => {
            let keys: std::collections::BTreeSet<_> = a.keys().chain(b.keys()).collect();
            for key in keys {
                let null = Value::Null;
                differences(&format!("{path}.{key}"), a.get(key).unwrap_or(&null), b.get(key).unwrap_or(&null), found);
            }
        }
        (Value::Array(a), Value::Array(b)) if a.len() == b.len() => {
            for (i, (a, b)) in a.iter().zip(b).enumerate() {
                differences(&format!("{path}[{i}]"), a, b, found);
            }
        }
        (Value::Number(a), Value::Number(b)) if (a.as_f64().unwrap() - b.as_f64().unwrap()).abs() < 1e-9 => {}
        _ if server == desktop => {}
        _ => found.push(format!("{path}: server {server}, desktop {desktop}")),
    }
}

/// The parts of a manifest that a reader acts on.
fn compared(manifest: &Value) -> Value {
    let mut parts = BTreeMap::new();
    for part in ["readingOrder", "resources", "toc", "pageList"] {
        parts.insert(part, manifest[part].clone());
    }
    let mut metadata = json!({});
    for name in ["title", "layout", "readingProgression", "language"] {
        metadata[name] = manifest["metadata"][name].clone();
    }
    parts.insert("metadata", metadata);
    json!(parts)
}

#[test]
fn the_server_and_the_desktop_agree_on_every_epub() {
    let (Ok(address), Ok(user), Ok(password)) = (
        std::env::var("MONTERREY_TEST_SERVER"),
        std::env::var("MONTERREY_TEST_USER"),
        std::env::var("MONTERREY_TEST_PASSWORD"),
    ) else {
        eprintln!("skipped: set MONTERREY_TEST_SERVER, MONTERREY_TEST_USER and MONTERREY_TEST_PASSWORD");
        return;
    };
    let login = json!({"username": user, "password": password, "client": "device", "deviceName": "Manifest parity"});
    let signed_in = Client::new(&address, None).json("POST", "/api/auth/login", Some(&login)).unwrap();
    let server = Client::new(&address, signed_in["token"].as_str().map(String::from));

    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let local = |path: &str| -> Value {
        let reply = core.handle(&Request { method: "GET", path, query: "", body: b"" });
        assert_eq!(reply.status, 200, "{path}: {}", String::from_utf8_lossy(&reply.body));
        serde_json::from_slice(&reply.body).unwrap()
    };

    let list = server.json("GET", "/api/books?sort=title&limit=200", None).unwrap();
    assert!(list["total"].as_u64().unwrap() <= 200, "this test reads one page of the library");
    let epubs: Vec<&Value> = list["items"].as_array().unwrap().iter().filter(|b| b["format"] == "epub").collect();
    assert!(epubs.len() >= 10, "only {} EPUBs on the server; is it the sample library?", epubs.len());

    let mut wrong = Vec::new();
    for book in &epubs {
        let (id, title) = (book["id"].as_str().unwrap(), book["title"].as_str().unwrap());
        let file = dir.path().join(format!("{id}.epub"));
        std::fs::write(&file, server.get(&format!("/api/books/{id}/file")).unwrap().body).unwrap();
        let own =
            core.store.add_file(&file, None).unwrap_or_else(|e| panic!("{title}: the desktop can't open it: {e}"));

        let mut found = Vec::new();
        for (name, part) in [("manifest", "manifest.json"), ("positions", "~readium/positions.json")] {
            let theirs = server.json("GET", &format!("/api/books/{id}/pub/{part}"), None).unwrap();
            let ours = local(&format!("/api/books/{own}/pub/{part}"));
            let (theirs, ours) = if name == "manifest" { (compared(&theirs), compared(&ours)) } else { (theirs, ours) };
            differences(name, &theirs, &ours, &mut found);
        }
        let theirs = server.json("GET", &format!("/api/books/{id}"), None).unwrap();
        let ours = local(&format!("/api/books/{own}"));
        for field in ["authors", "layout", "pageCount", "readingDirection", "subtitle", "wordCount"] {
            differences(field, &theirs[field], &ours[field], &mut found);
        }
        eprintln!("{} {title}", if found.is_empty() { "ok  " } else { "FAIL" });
        wrong.extend(found.iter().take(8).map(|line| format!("{title}: {line}")));
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
}
