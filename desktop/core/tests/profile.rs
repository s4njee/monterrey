use std::fs;
use std::path::{Path, PathBuf};

use monterrey_core::profile::ProfileFile;
use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

fn open(root: &Path) -> Core {
    Core::new(Store::open(root.join("data"), root.join("cache")))
}

fn fixture() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/epub3.epub")
}

fn call(core: &Core, method: &str, path: &str, body: Value) -> (u16, Value) {
    let body = serde_json::to_vec(&body).unwrap();
    let response = core.handle(&Request { method, path, query: "", body: &body });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

fn json_file(path: &Path) -> Value {
    serde_json::from_slice(&fs::read(path).unwrap()).unwrap()
}

fn progress(at: i64, total: f64) -> Value {
    json!({"locator": {"href": "text/chapter.xhtml"}, "totalProgression": total, "updatedAt": at})
}

#[test]
fn upgrades_unversioned_library_and_state_without_losing_reader_data() {
    let root = tempfile::tempdir().unwrap();
    let data = root.path().join("data");
    let core = open(root.path());
    let id = core.store.add_file(&fixture(), None).unwrap();
    drop(core);
    // The 0.1.0 library schema is identical without the schemaVersion field.
    let library = data.join("library.json");
    let mut legacy = json_file(&library);
    legacy.as_object_mut().unwrap().remove("schemaVersion");
    fs::write(&library, serde_json::to_vec(&legacy).unwrap()).unwrap();
    let state = data.join("state.json");
    fs::write(
        &state,
        serde_json::to_vec(&json!({
            "books": { (id.clone()): {
                "status":"reading", "statusUpdatedAt":10, "lastOpenedAt":11,
                "progress": {"locator":{"href":"legacy.xhtml"},"totalProgression":0.42,"progressUpdatedAt":12},
                "highlights": {"my-note": {
                    "seq":1, "bookId":id, "kind":"highlight", "id":"my-note", "updatedAt":13,
                    "value":{"note":"My old note","color":"sage","locator":{"href":"legacy.xhtml","text":{"highlight":"text"}}}
                }}
            }},
            "settings":{"settings":{"theme":"sepia"},"updatedAt":14},
            "speedSamples":[200,201],
            "collections":{"To finish":{ (id.clone()):15 }},
            "seq":1
        }))
        .unwrap(),
    )
    .unwrap();
    let original_state = fs::read(&state).unwrap();
    fs::write(
        data.join("server.json"),
        br#"{"account":{"name":"Old account","url":"http://localhost:1","username":"reader","userId":1,"deviceId":2,"deviceName":"0.1.0"},"cursor":21,"outbox":[]}"#,
    )
    .unwrap();
    let core = open(root.path());
    assert_eq!(call(&core, "GET", "/api/local/profile", Value::Null), (200, json!({"recovery":{}, "writes":{}})));
    assert_eq!(core.book(&id).unwrap().id, id);
    let server = call(&core, "GET", "/api/local/server", Value::Null).1;
    assert_eq!(server["account"]["name"], "Old account");
    assert_eq!(server["state"], "expired");
    assert_eq!(call(&core, "GET", &format!("/api/books/{id}/progress"), Value::Null).1["totalProgression"], 0.42);
    assert_eq!(core.store.highlights(&id)[0].value["note"], "My old note");
    assert_eq!(core.store.collections()["To finish"][&id], 15);
    assert_eq!(core.store.settings().unwrap().settings["theme"], "sepia");

    let copy = root.path().join("moved.epub");
    fs::copy(fixture(), &copy).unwrap();
    assert_eq!(core.store.add_file(&copy, None).unwrap(), id);
    assert_eq!(json_file(&library)["schemaVersion"], 1);
    assert_eq!(json_file(&library.with_extension("json.bak")), legacy);

    assert_eq!(call(&core, "PUT", &format!("/api/books/{id}/progress"), progress(30, 0.7)).0, 200);
    assert_eq!(json_file(&state)["schemaVersion"], 1);
    assert_eq!(fs::read(state.with_extension("json.bak")).unwrap(), original_state);
    assert_eq!(json_file(&state)["books"][&id]["highlights"]["my-note"]["value"]["note"], "My old note");
    assert_eq!(json_file(&state)["settings"]["settings"]["theme"], "sepia");
    assert_eq!(json_file(&state)["collections"]["To finish"][&id], 15);

    assert_eq!(call(&core, "POST", "/api/local/server/sign-out", Value::Null).0, 200);
    assert_eq!(json_file(&data.join("server.json"))["schemaVersion"], 1);
    assert_eq!(json_file(&data.join("server.json.bak"))["cursor"], 21);
}

#[test]
fn corrupt_state_is_not_touched_until_the_user_restores_the_one_backup() {
    let root = tempfile::tempdir().unwrap();
    let core = open(root.path());
    for (at, theme) in [(1, "light"), (2, "sepia"), (3, "dark")] {
        assert_eq!(call(&core, "PUT", "/api/me/settings", json!({"settings":{"theme":theme}, "updatedAt":at})).0, 200);
    }
    drop(core);
    let data = root.path().join("data");
    let primary = data.join("state.json");
    assert_eq!(fs::read_dir(&data).unwrap().count(), 2);
    assert_eq!(json_file(&primary.with_extension("json.bak"))["settings"]["settings"]["theme"], "sepia");
    fs::write(&primary, b"{truncated").unwrap();
    let core = open(root.path());
    let status = call(&core, "GET", "/api/local/profile", Value::Null).1;
    assert_eq!(status["recovery"]["state.json"]["kind"], "unreadable");
    assert_eq!(status["recovery"]["state.json"]["backup"], true);
    assert_eq!(call(&core, "GET", "/api/me/settings", Value::Null).0, 423);
    assert_eq!(call(&core, "PUT", "/api/me/settings", json!({"settings":{}})).0, 423);
    assert_eq!(fs::read(&primary).unwrap(), b"{truncated");
    assert!(!primary.with_extension("json.broken").exists());
    core.restore_profile(ProfileFile::Reading).unwrap();
    assert_eq!(call(&core, "GET", "/api/local/profile", Value::Null).1["recovery"]["state.json"]["kind"], "restored");
    assert_eq!(call(&core, "GET", "/api/me/settings", Value::Null).0, 423);
    assert_eq!(fs::read(primary.with_extension("json.broken")).unwrap(), b"{truncated");
    assert_eq!(json_file(&primary)["schemaVersion"], 1);
    let reopened = open(root.path());
    assert_eq!(call(&reopened, "GET", "/api/me/settings", Value::Null).1["settings"]["theme"], "sepia");
    assert!(!reopened.store.profile().blocked());
}

#[test]
fn future_schema_in_any_core_file_blocks_the_entire_profile() {
    for name in ["library.json", "state.json", "server.json"] {
        let root = tempfile::tempdir().unwrap();
        let data = root.path().join("data");
        fs::create_dir(&data).unwrap();
        let file = data.join(name);
        let future = br#"{"schemaVersion":999,"other":"untouched"}"#;
        fs::write(&file, future).unwrap();
        let core = open(root.path());
        assert_eq!(call(&core, "GET", "/api/local/profile", Value::Null).1["recovery"][name]["kind"], "newer");
        assert_eq!(call(&core, "GET", "/api/books", Value::Null).0, 423);
        assert!(core.add_paths(&[fixture()]).first_book().is_none());
        assert!(core.sync_now(true).is_err());
        assert_eq!(fs::read(&file).unwrap(), future);
        assert_eq!(fs::read_dir(&data).unwrap().count(), 1);
    }
}

#[cfg(unix)]
#[test]
fn read_only_profile_keeps_the_last_write_and_reports_failure_until_a_save_succeeds() {
    use std::os::unix::fs::PermissionsExt;

    let root = tempfile::tempdir().unwrap();
    let core = open(root.path());
    let data = root.path().join("data");
    let state = data.join("state.json");
    let write = |theme, at| call(&core, "PUT", "/api/me/settings", json!({"settings":{"theme":theme},"updatedAt":at}));
    assert_eq!(write("light", 1).0, 200);
    let saved = fs::read(&state).unwrap();
    let permissions = fs::metadata(&data).unwrap().permissions();
    fs::set_permissions(&data, fs::Permissions::from_mode(0o500)).unwrap();
    if fs::OpenOptions::new().write(true).create_new(true).open(data.join("permission-probe")).is_ok() {
        fs::set_permissions(&data, permissions).unwrap();
        eprintln!("skipping permission failure assertion while running with elevated filesystem privileges");
        return;
    }
    let result = write("dark", 2);
    fs::set_permissions(&data, permissions).unwrap();
    assert_eq!(result.0, 507);
    assert_eq!(fs::read(&state).unwrap(), saved);
    assert_eq!(core.store.settings().unwrap().settings["theme"], "light");
    assert!(call(&core, "GET", "/api/local/profile", Value::Null).1["writes"]["state.json"].is_string());
    assert_eq!(write("light", 1).0, 200, "a no-op does not clear the warning");
    assert!(call(&core, "GET", "/api/local/profile", Value::Null).1["writes"]["state.json"].is_string());
    assert_eq!(write("dark", 2).0, 200);
    assert_eq!(call(&core, "GET", "/api/local/profile", Value::Null).1["writes"], json!({}));
}

#[test]
fn two_reader_writes_and_moving_a_book_preserve_the_newest_position() {
    let root = tempfile::tempdir().unwrap();
    let source = root.path().join("books");
    fs::create_dir(&source).unwrap();
    let original = source.join("original.epub");
    fs::copy(fixture(), &original).unwrap();
    let core = open(root.path());
    let id = core.store.add_file(&original, None).unwrap();
    let path = format!("/api/books/{id}/progress");
    std::thread::scope(|scope| {
        for (at, total) in [(100, 0.3), (200, 0.8)] {
            let core = &core;
            let path = &path;
            scope.spawn(move || assert_eq!(call(core, "PUT", path, progress(at, total)).0, 200));
        }
    });
    let moved = source.join("moved.epub");
    fs::rename(original, &moved).unwrap();
    let core = open(root.path());
    assert_eq!(core.store.add_file(&moved, None).unwrap(), id);
    assert_eq!(core.store.books().len(), 1);
    assert_eq!(core.book(&id).unwrap().path, moved.canonicalize().unwrap());
    assert_eq!(call(&core, "GET", &path, Value::Null).1["totalProgression"], 0.8);
}

#[cfg(unix)]
#[test]
fn reader_state_does_not_require_a_writable_books_folder() {
    use std::os::unix::fs::PermissionsExt;

    let root = tempfile::tempdir().unwrap();
    let source = root.path().join("books");
    fs::create_dir(&source).unwrap();
    let book = source.join("read-only.epub");
    fs::copy(fixture(), &book).unwrap();
    let before = fs::read(&book).unwrap();
    let permissions = fs::metadata(&source).unwrap().permissions();
    fs::set_permissions(&source, fs::Permissions::from_mode(0o500)).unwrap();
    fs::set_permissions(&book, fs::Permissions::from_mode(0o400)).unwrap();
    let core = open(root.path());
    let report = core.store.add_folder(&source);
    fs::set_permissions(&source, permissions).unwrap();
    assert_eq!(report.unwrap().added, 1);
    let id = core.store.books()[0].id.clone();
    let path = format!("/api/books/{id}/progress");
    fs::set_permissions(&source, fs::Permissions::from_mode(0o500)).unwrap();
    let result = call(&core, "PUT", &path, progress(100, 0.3));
    fs::set_permissions(&source, fs::Permissions::from_mode(0o700)).unwrap();
    assert_eq!(result.0, 200);
    assert_eq!(call(&open(root.path()), "GET", &path, Value::Null).1["totalProgression"], 0.3);
    assert_eq!(fs::read(&book).unwrap(), before);
}
