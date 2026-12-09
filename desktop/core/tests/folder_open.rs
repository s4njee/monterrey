use std::fs;
use std::path::{Path, PathBuf};

use monterrey_core::open::{Opened, folder_id};
use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures").join(name)
}

fn call(core: &Core, method: &str, endpoint: &str, body: Value) -> (u16, Value) {
    let (path, query) = endpoint.split_once('?').unwrap_or((endpoint, ""));
    let request = Request { method, path, query, body: &serde_json::to_vec(&body).unwrap() };
    let res = core.handle(&request);
    (res.status, serde_json::from_slice(&res.body).unwrap_or_default())
}

#[test]
fn folder_scope_survives_restart_and_ignores_newer_outside_reading_and_cached_server_books() {
    let root = tempfile::tempdir().unwrap();
    let data = root.path().join("data");
    let cache = root.path().join("cache");
    fs::create_dir(&data).unwrap();
    fs::write(
        data.join("server.json"),
        serde_json::to_vec(&json!({
            "schemaVersion": 1,
            "account": {
                "url": "http://server.invalid", "name": "Expired server", "username": "reader",
                "userId": 1, "deviceId": 1, "deviceName": "desktop"
            },
            "books": {
                "remote-book": { "summary": { "title": "Remote book", "format": "epub" }, "addedAt": 60, "detail": null }
            }
        }))
        .unwrap(),
    )
    .unwrap();

    let books = root.path().join("Étagère 東京");
    let nested = books.join("Nested books");
    fs::create_dir_all(&nested).unwrap();
    let first = books.join("A story.epub");
    let second = nested.join("A comic.cbz");
    let outside = root.path().join("Different shelf.epub");
    fs::copy(fixture("epub3.epub"), &first).unwrap();
    fs::copy(fixture("nested.cbz"), &second).unwrap();
    fs::copy(fixture("epub2-ncx-only.epub"), &outside).unwrap();

    let core = Core::new(Store::open(data.clone(), cache.clone()));
    let first_id = core.store.add_file(&first, None).unwrap();
    let outside_id = core.store.add_file(&outside, None).unwrap();
    let report = core.add_paths(&[books.join(".")]);
    let [Opened::Folder { id, name, path, .. }] = report.entries.as_slice() else { panic!("expected a folder report") };
    let canonical = books.canonicalize().unwrap();
    assert_eq!(*id, folder_id(&canonical));
    assert_eq!(name, "Étagère 東京");
    assert_eq!(*path, canonical.display().to_string());
    assert_eq!(
        core.book(&first_id).unwrap().folder,
        Some(canonical.clone()),
        "a previously opened book gets associated"
    );
    let nested_id = core.store.books().into_iter().find(|b| b.path == second.canonicalize().unwrap()).unwrap().id;

    for (book, at) in [(&first_id, 10), (&nested_id, 20), (&outside_id, 50), (&"remote-book".to_string(), 60)] {
        assert_eq!(
            call(&core, "PUT", &format!("/api/books/{book}/state"), json!({"opened": true, "updatedAt":at})).0,
            200,
        );
    }
    assert_eq!(
        call(
            &core,
            "PUT",
            &format!("/api/books/{nested_id}/progress"),
            json!({"locator":{"href":"page-2","locations":{"position":2}},"updatedAt":30,"totalProgression":0.5}),
        )
        .0,
        200,
    );
    for (book, name) in [(&first_id, "Shared"), (&outside_id, "Shared"), (&outside_id, "Outside only")] {
        assert_eq!(call(&core, "PUT", &format!("/api/books/{book}/collection"), json!({"name":name})).0, 200);
    }
    drop(core);

    let core = Core::new(Store::open(data, cache));
    assert_eq!(call(&core, "GET", "/api/local/server", Value::Null).1["state"], "expired");
    let info = call(&core, "GET", "/api/local", Value::Null).1;
    assert_eq!(info["folders"][0]["id"], id.as_str());
    assert_eq!(info["folders"][0]["books"], 2);
    assert_eq!(call(&core, "GET", "/api/home", Value::Null).1["continueReading"]["book"]["id"], "remote-book");
    let filtered = call(&core, "GET", &format!("/api/books?folder={id}&sort=title"), Value::Null).1;
    assert_eq!(filtered["total"], 2);
    let items = filtered["items"].as_array().unwrap();
    assert!(items.iter().any(|b| b["id"] == first_id));
    assert!(items.iter().any(|b| b["id"] == nested_id));
    let scoped_home = format!("/api/home?folder={id}");
    let home = call(&core, "GET", &scoped_home, Value::Null).1;
    assert_eq!(home["continueReading"]["book"]["id"], nested_id);
    assert_eq!(home["continueReading"]["book"]["state"]["locator"]["locations"]["position"], 2);
    assert_eq!(home["shelf"].as_array().unwrap().len(), 2);
    assert_eq!(
        call(&core, "GET", &format!("/api/collections?folder={id}"), Value::Null).1,
        json!([{"name":"Shared", "books":1}]),
    );
    assert_eq!(call(&core, "GET", "/api/books?folder=unknown", Value::Null).0, 404);

    fs::remove_file(second).unwrap();
    assert_eq!(call(&core, "GET", &scoped_home, Value::Null).1["continueReading"]["book"]["id"], first_id);
}

#[test]
fn rescan_and_remove_keep_reading_state_and_other_registered_folders() {
    let root = tempfile::tempdir().unwrap();
    let data = root.path().join("data");
    let cache = root.path().join("cache");
    let books = root.path().join("Folder A");
    let nested = books.join("Nested");
    let other = root.path().join("Folder B");
    fs::create_dir_all(&nested).unwrap();
    fs::create_dir(&other).unwrap();
    let novel = books.join("A story.epub");
    let removed_comic = books.join("Gone.cbz");
    let child = nested.join("Child.epub");
    fs::copy(fixture("epub3.epub"), &novel).unwrap();
    fs::copy(fixture("nested.cbz"), &removed_comic).unwrap();
    fs::copy(fixture("epub2-ncx-only.epub"), &child).unwrap();
    fs::copy(fixture("ordinary.cbr"), other.join("Elsewhere.cbr")).unwrap();
    let core = Core::new(Store::open(data.clone(), cache.clone()));
    core.add_paths(&[books.clone(), nested.clone(), other.clone()]);
    let folder = folder_id(&books.canonicalize().unwrap());
    let nested_folder = folder_id(&nested.canonicalize().unwrap());
    let id = core.store.books().into_iter().find(|book| book.path.ends_with("A story.epub")).unwrap().id;
    let progress = format!("/api/books/{id}/progress");
    assert_eq!(
        call(&core, "PUT", &progress, json!({"locator":{"href":"chapter.xhtml"},"totalProgression":0.42})).0,
        200
    );
    fs::remove_file(removed_comic).unwrap();
    fs::copy(fixture("solid.cbr"), books.join("New.cbr")).unwrap();
    fs::copy(fixture("field-guide.pdf"), other.join("Unscanned.pdf")).unwrap();

    let report = call(&core, "POST", &format!("/api/local/rescan?folder={folder}"), Value::Null).1;
    assert_eq!(report["folders"].as_array().unwrap().len(), 1);
    let row = &report["folders"][0];
    assert_eq!(row["available"], true);
    assert_eq!((row["added"].as_u64(), row["updated"].as_u64(), row["removed"].as_u64()), (Some(1), Some(2), Some(1)));
    assert!(!core.store.books().iter().any(|book| book.path.ends_with("Unscanned.pdf")));
    assert_eq!(call(&core, "DELETE", &format!("/api/local/folders?folder={folder}"), Value::Null).0, 200);
    assert_eq!(call(&core, "GET", &format!("/api/books?folder={folder}"), Value::Null).0, 404);
    assert_eq!(call(&core, "GET", &format!("/api/books?folder={nested_folder}"), Value::Null).1["total"], 1);
    assert!(novel.is_file() && child.is_file() && books.join("New.cbr").is_file());
    assert_eq!(core.store.state(&id).progress.unwrap().total_progression, 0.42);

    drop(core);
    let core = Core::new(Store::open(data, cache));
    assert!(core.book(&id).is_none());
    assert_eq!(core.add_paths(&[novel]).first_book(), Some(id.as_str()));
    assert_eq!(call(&core, "GET", &progress, Value::Null).1["totalProgression"], 0.42);
}

#[test]
fn disconnected_and_unverified_legacy_sources_preserve_books_on_rescan() {
    let root = tempfile::tempdir().unwrap();
    let data = root.path().join("data");
    let cache = root.path().join("cache");
    let books = root.path().join("Portable folder");
    let away = root.path().join("Disconnected drive");
    fs::create_dir(&books).unwrap();
    fs::copy(fixture("epub3.epub"), books.join("Saved.epub")).unwrap();
    let core = Core::new(Store::open(data.clone(), cache.clone()));
    core.add_paths(std::slice::from_ref(&books));
    fs::rename(&books, &away).unwrap();
    let list = call(&core, "GET", "/api/local", Value::Null).1;
    assert_eq!(list["folders"][0]["available"], false);
    assert_eq!(list["folders"][0]["books"], 1);
    let rescan = call(&core, "POST", "/api/local/rescan", Value::Null).1;
    assert_eq!(rescan["folders"][0]["available"], false);
    assert_eq!(rescan["folders"][0]["removed"], 0);
    assert_eq!(core.store.books().len(), 1);
    drop(core);

    // A legacy profile knows the path but not whether a drive was mounted there.
    let path = data.join("library.json");
    let mut legacy: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    legacy.as_object_mut().unwrap().remove("folder_mounts");
    fs::write(&path, serde_json::to_vec(&legacy).unwrap()).unwrap();
    fs::create_dir(&books).unwrap();
    let core = Core::new(Store::open(data, cache));
    let rescan = call(&core, "POST", "/api/local/rescan", Value::Null).1;
    assert_eq!(rescan["folders"][0]["available"], false);
    assert_eq!(rescan["folders"][0]["removed"], 0);
    assert_eq!(core.store.books().len(), 1);

    fs::remove_dir(&books).unwrap();
    fs::rename(away, books).unwrap();
    let rescan = call(&core, "POST", "/api/local/rescan", Value::Null).1;
    assert_eq!(rescan["folders"][0]["available"], true);
    assert_eq!(rescan["folders"][0]["updated"], 1);
    let saved: Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
    assert_eq!(saved["folder_mounts"].as_object().unwrap().len(), 1);
}
