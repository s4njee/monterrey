//! An update keeps what is on the computer (backlog-v1.md L7.7). The profile
//! format is unchanged since v1.0.0-rc.1 (schema 1): this opens one written in
//! that shape, with the sign-in in the keychain and a downloaded server book,
//! and checks that nothing asks to sign in or download again. `profile.rs`
//! covers 0.1.0 profiles, which had no schemaVersion.
use std::fs;
use std::path::Path;

use monterrey_core::{Core, MemorySecrets, Request, Secrets, Store};
use serde_json::{Value, json};

const ADDRESS: &str = "http://127.0.0.1:1"; // refuses at once: the test is offline

fn open(root: &Path) -> Core {
    let secrets = MemorySecrets::default();
    // The keychain entry as rc.1 named it: "username@address".
    secrets.set(&format!("reader@{ADDRESS}"), "device-token").unwrap();
    Core::with_secrets(Store::open(root.join("data"), root.join("cache")), Box::new(secrets))
}

fn get(core: &Core, path: &str) -> Value {
    let (path, query) = path.split_once('?').unwrap_or((path, ""));
    let r = core.handle(&Request { method: "GET", path, query, body: b"" });
    serde_json::from_slice(&r.body).unwrap()
}

#[test]
fn a_first_release_candidate_profile_stays_signed_in_and_downloaded() {
    let root = tempfile::tempdir().unwrap();
    let data = root.path().join("data");
    let downloads = data.join("downloads");
    fs::create_dir_all(&downloads).unwrap();
    fs::write(
        data.join("server.json"),
        serde_json::to_vec(&json!({
            "schemaVersion": 1,
            "account": {"url": ADDRESS, "name": "Home", "username": "reader", "userId": 1,
                        "deviceId": 2, "deviceName": "desk"},
            "books": {"b1": {"summary": {"id": "b1", "format": "epub", "title": "A Downloaded Book"},
                             "addedAt": 1}},
            "outbox": [{"kind": "progress", "bookId": "b1", "id": "", "updatedAt": 5,
                        "value": {"locator": {"href": "text/chapter.xhtml"}, "totalProgression": 0.3}}],
            "cursor": 9
        }))
        .unwrap(),
    )
    .unwrap();
    let copy = downloads.join("A Downloaded Book.epub");
    fs::copy(Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/epub3.epub"), &copy).unwrap();
    {
        let core = open(root.path());
        let local = core.store.add_file(&copy, Some(&downloads)).unwrap(); // the folder as given, as the app does
        core.store.link_server_id(&local, "b1").unwrap();
    }
    let library = fs::read(data.join("library.json")).unwrap();

    let core = open(root.path());
    let server = get(&core, "/api/local/server");
    assert!(!["expired", "signed-out"].contains(&server["state"].as_str().unwrap()), "{server}");
    assert_eq!(server["account"]["username"], "reader");
    assert_eq!(server["downloaded"], 1, "{server}");
    assert_eq!(server["pending"], 1, "unsent changes are kept: {server}");
    assert_eq!(core.store.book("b1").map(|b| b.path), Some(copy.canonicalize().unwrap()));
    assert_eq!(fs::read(data.join("library.json")).unwrap(), library, "opening rewrites nothing");
}
