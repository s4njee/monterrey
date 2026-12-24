use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::Path;
use std::time::Instant;

use base64::Engine as _;
use monterrey_core::open::folder_id;
use monterrey_core::store::FolderWatch;
use monterrey_core::{Core, Request, Response, Store};
use serde_json::{Value, json};

const EPUB: &[u8] = include_bytes!("fixtures/epub3.epub");
const COMIC: &[u8] = include_bytes!("fixtures/nested.cbz");

fn call(core: &Core, method: &str, url: &str, body: Value) -> Response {
    let (path, query) = url.split_once('?').unwrap_or((url, ""));
    core.handle(&Request { method, path, query, body: &serde_json::to_vec(&body).unwrap() })
}

fn get(core: &Core, url: &str) -> Value {
    let response = call(core, "GET", url, Value::Null);
    assert_eq!(response.status, 200, "{url}: {}", String::from_utf8_lossy(&response.body));
    serde_json::from_slice(&response.body).unwrap()
}

fn profile(root: &Path) -> Core {
    Core::new(Store::open(root.join("data"), root.join("cache")))
}

fn edit(core: &Core, id: &str, title: &str, cover: bool) {
    let mut body = json!({"metadata": {
        "title": title, "authors": ["A. Reader"], "series": "Moon Library", "seriesIndex": 1.5,
        "tags": ["Adventure", " adventure ", "My Shelf"]
    }});
    if cover {
        let mut jpeg = Vec::new();
        image::codecs::jpeg::JpegEncoder::new(&mut jpeg)
            .encode(&[255, 120, 7].repeat(16 * 24), 16, 24, image::ExtendedColorType::Rgb8)
            .unwrap();
        body["cover"] = json!(base64::engine::general_purpose::STANDARD.encode(jpeg));
    }
    let response = call(core, "PUT", &format!("/api/local/books/{id}/metadata"), body);
    assert_eq!(response.status, 204, "{}", String::from_utf8_lossy(&response.body));
}

fn progress(core: &Core, id: &str, at: i64, position: u32) {
    assert_eq!(
        call(
            core,
            "PUT",
            &format!("/api/books/{id}/progress"),
            json!({
                "locator":{"href":"ch1.xhtml","locations":{"position":position}}, "updatedAt":at, "totalProgression":0.4
            })
        )
        .status,
        200
    );
}

#[test]
fn watch_and_edit_catalog_by_reference() {
    let tmp = tempfile::tempdir().unwrap();
    let books = tmp.path().join("Library");
    fs::create_dir(&books).unwrap();
    let original = books.join("A story.epub");
    fs::write(&original, EPUB).unwrap();
    let core = profile(tmp.path());
    assert!(!core.add_paths(std::slice::from_ref(&books)).has_failures());
    let folder = folder_id(&books.canonicalize().unwrap());
    let id = core.store.books()[0].id.clone();
    let mut watch = FolderWatch::new();
    assert!(watch.tick(&core.store));
    assert!(!watch.tick(&core.store));

    edit(&core, &id, "The Edited Title", true);
    progress(&core, &id, 30, 2);
    assert_eq!(
        call(&core, "PUT", &format!("/api/books/{id}/state"), json!({"status":"reading","updatedAt":31})).status,
        200
    );
    let comic = books.join("New comic.cbz");
    fs::write(&comic, COMIC).unwrap();
    assert!(watch.tick(&core.store));
    assert_eq!(get(&core, "/api/books?format=comics")["total"], 1);

    let renamed = books.join("Renamed story.epub");
    fs::rename(&original, &renamed).unwrap();
    fs::remove_file(&comic).unwrap();
    assert!(watch.tick(&core.store));
    let detail = get(&core, &format!("/api/books/{id}"));
    assert_eq!(detail["file"]["name"], "Renamed story.epub");
    assert_eq!(detail["title"], "The Edited Title");
    assert_eq!(detail["authors"], json!(["A. Reader"]));
    assert_eq!(detail["seriesIndex"], 1.5);
    assert_eq!(detail["tags"], json!(["Adventure", "My Shelf"]));
    assert_eq!(detail["metadataEdited"], true);
    let cover = call(&core, "GET", &format!("/api/books/{id}/cover?size=md"), Value::Null);
    assert_eq!(cover.status, 200);
    assert_eq!(image::load_from_memory(&cover.body).unwrap().width(), 16);
    assert_eq!(fs::read(&renamed).unwrap(), EPUB);
    assert_eq!(get(&core, "/api/books?format=comics")["total"], 0);

    let saved = format!("folder={folder}&format=epub&tag=my+shelf&series=Moon+Library&shelf=reading&q=edited");
    let api_filters = saved.replace("shelf=reading", "status=reading");
    assert_eq!(get(&core, &format!("/api/books?{api_filters}"))["items"][0]["id"], id);
    assert_eq!(get(&core, "/api/books?tag=unrelated")["total"], 0);
    assert_eq!(get(&core, "/api/local/catalog/facets")["series"], json!(["Moon Library"]));
    assert_eq!(
        call(&core, "PUT", "/api/local/catalog/searches", json!({"name":"On my shelf","query":saved})).status,
        204
    );

    let ejected = tmp.path().join("Disconnected library");
    fs::rename(&books, &ejected).unwrap();
    assert!(watch.tick(&core.store));
    assert_eq!(get(&core, &format!("/api/books?folder={folder}"))["total"], 1);
    fs::rename(&ejected, &books).unwrap();
    assert!(watch.tick(&core.store));
    assert_eq!(call(&core, "POST", &format!("/api/local/books/{id}/hide"), Value::Null).status, 204);
    assert_eq!(get(&core, "/api/books")["total"], 0);
    assert!(renamed.is_file());
    assert_eq!(core.store.state(&id).progress.unwrap().locator["locations"]["position"], 2);

    let _ = watch.tick(&core.store);
    drop(core);
    let core = profile(tmp.path());
    assert_eq!(get(&core, "/api/books")["total"], 0, "hide survives rescans and restart");
    assert_eq!(get(&core, "/api/local/catalog/searches")["On my shelf"], json!(saved));
    assert_eq!(core.add_paths(&[renamed]).first_book(), Some(id.as_str()));
    assert_eq!(get(&core, &format!("/api/books/{id}"))["title"], "The Edited Title");
    assert_eq!(call(&core, "DELETE", &format!("/api/local/books/{id}/metadata"), Value::Null).status, 204);
    assert_ne!(get(&core, &format!("/api/books/{id}"))["title"], "The Edited Title");
}

#[test]
fn backup_restores_overlays_and_merges_older_archives_without_server_data() {
    let tmp = tempfile::tempdir().unwrap();
    let src = tmp.path().join("source");
    let dst = tmp.path().join("restored");
    let book = tmp.path().join("Story.epub");
    fs::write(&book, EPUB).unwrap();
    let core = profile(&src);
    let id = core.store.add_file(&book, None).unwrap();
    edit(&core, &id, "Backup Title", true);
    progress(&core, &id, 100, 3);
    let place = json!({"kind":"bookmark","locator":{"href":"ch2.xhtml","locations":{"position":9}},"createdAt":50});
    core.store.put_mark(&id, "m1", 50, place).unwrap();
    fs::write(src.join("data/server.json"), r#"{"token":"never-export-this-test-token"}"#).unwrap();
    let v2 = tmp.path().join("current.zip");
    core.store.export_backup(File::create(&v2).unwrap()).unwrap();
    let mut zip = zip::ZipArchive::new(File::open(&v2).unwrap()).unwrap();
    let names: Vec<_> = zip.file_names().collect::<Result<_, _>>().unwrap();
    assert!(names.iter().any(|n| n.as_ref().starts_with("covers/edit-")));
    assert!(
        names.iter().all(|n| matches!(n.as_ref(), "manifest.json" | "library.json" | "state.json")
            || n.as_ref().starts_with("covers/"))
    );

    let restored = profile(&dst);
    let summary = serde_json::to_value(restored.store.import_backup(&v2).unwrap()).unwrap();
    assert_eq!(summary["books"], 1);
    assert!(summary["covers"].as_u64().unwrap() > 0);
    assert!(!dst.join("data/server.json").exists());
    let detail = get(&restored, &format!("/api/books/{id}"));
    assert_eq!(detail["title"], "Backup Title");
    assert_eq!(detail["state"]["locator"]["locations"]["position"], 3);
    let cover = call(&restored, "GET", &format!("/api/books/{id}/cover?size=sm"), Value::Null);
    assert_eq!(cover.status, 200);

    assert_eq!(restored.store.marks(&id)[0].value["locator"]["locations"]["position"], 9);

    let v1 = tmp.path().join("legacy.zip");
    let mut old = zip::ZipWriter::new(File::create(&v1).unwrap());
    for name in ["manifest.json", "library.json", "state.json"] {
        let mut bytes = String::new();
        zip.by_name(name).unwrap().read_to_string(&mut bytes).unwrap();
        let mut value: Value = serde_json::from_str(&bytes).unwrap();
        match name {
            "manifest.json" => value["version"] = json!(1),
            "library.json" => {
                for field in ["overlays", "hidden", "saved_searches"] {
                    value.as_object_mut().unwrap().remove(field);
                }
            }
            // Bookmarks before they synced (B4.2).
            _ => {
                let book = value["books"][&id].as_object_mut().unwrap();
                let place = book.remove("marks").unwrap()["m1"]["value"]["locator"].take();
                book.insert("bookmarks".into(), json!({"m1": {"id": "m1", "locator": place, "createdAt": 50}}));
                book.insert("bookmarkDeletions".into(), json!({"m0": 40}));
            }
        }
        old.start_file(name, zip::write::SimpleFileOptions::default()).unwrap();
        old.write_all(&serde_json::to_vec(&value).unwrap()).unwrap();
    }
    old.finish().unwrap();
    let legacy = profile(&tmp.path().join("from-legacy"));
    legacy.store.import_backup(&v1).unwrap();
    assert_eq!(legacy.store.state(&id).progress.unwrap().locator["locations"]["position"], 3);

    let marks = legacy.store.marks(&id);
    assert_eq!((marks[0].id.as_str(), &marks[0].value["deleted"]), ("m0", &json!(true)));
    assert_eq!((marks[1].updated_at, &marks[1].value["locator"]["href"]), (50, &json!("ch2.xhtml")));

    progress(&restored, &id, 300, 8);
    restored.store.put_mark(&id, "m1", 60, json!({"kind":"bookmark","deleted":true})).unwrap();
    assert_eq!(call(&restored, "DELETE", &format!("/api/local/books/{id}/metadata"), Value::Null).status, 204);
    restored.store.import_backup(&v1).unwrap();
    restored.store.import_backup(&v2).unwrap();
    let mark = restored.store.marks(&id).into_iter().find(|m| m.id == "m1").unwrap();
    assert_eq!(mark.value["deleted"], true, "a newer deletion must keep the old bookmark removed");
    let detail = get(&restored, &format!("/api/books/{id}"));
    assert_ne!(detail["title"], "Backup Title", "a newer metadata reset must win");
    assert_eq!(detail["state"]["locator"]["locations"]["position"], 8);
    assert_eq!(fs::read(&book).unwrap(), EPUB);
}

#[test]
fn measure_filters_on_five_thousand_books() {
    let tmp = tempfile::tempdir().unwrap();
    let book = tmp.path().join("Story.epub");
    fs::write(&book, EPUB).unwrap();
    let core = profile(tmp.path());
    core.store.add_file(&book, None).unwrap();
    let prototype = core.store.books().pop().unwrap();
    drop(core);
    let mut books = serde_json::Map::new();
    let mut overlays = serde_json::Map::new();
    let mut state = serde_json::Map::new();
    for n in 0..5000 {
        let id = format!("{n:020x}");
        let mut book = prototype.clone();
        book.id = id.clone();
        book.path = tmp.path().join(format!("Story-{n}.epub"));
        book.folder = Some(tmp.path().to_owned());
        books.insert(id.clone(), serde_json::to_value(book).unwrap());
        overlays.insert(
            id.clone(),
            json!({"updatedAt": 1, "value": {
                "title": format!("Fixture Volume {n:04}"),
                "series": if n % 2 == 0 {"Moon Library"} else {"Star Library"},
                "tags": ["fiction"],
            }}),
        );
        state.insert(
            id,
            json!({
                "status": if n % 3 == 0 {"reading"} else {"want"},
                "progress": {
                    "locator": {"href": "text/chapter-12.xhtml", "type": "application/xhtml+xml", "title": "Chapter 12",
                        "locations": {"position": n, "progression": 0.25, "totalProgression": 0.5}},
                    "totalProgression": 0.5, "progressUpdatedAt": 1, "deviceName": "This computer",
                },
            }),
        );
    }
    let data = tmp.path().join("data");
    fs::write(
        data.join("library.json"),
        serde_json::to_vec(&json!({
            "schemaVersion": 1, "folders": [tmp.path()], "books":books,"overlays":overlays
        }))
        .unwrap(),
    )
    .unwrap();
    fs::write(data.join("state.json"), serde_json::to_vec(&json!({"schemaVersion":1,"books":state})).unwrap()).unwrap();
    let core = profile(tmp.path());
    let folder = folder_id(tmp.path());
    let filter = format!(
        "/api/books?format=epub&tag=fiction&series=Moon+Library&status=reading&q=volume&sort=title&folder={folder}"
    );
    assert_eq!(get(&core, &filter)["total"], 834);
    let mut samples = Vec::new();
    for _ in 0..12 {
        let start = Instant::now();
        assert_eq!(get(&core, &filter)["total"], 834);
        samples.push(start.elapsed());
    }
    samples.sort();
    eprintln!("5000 books, 834 matches: median {:?}, maximum {:?} (including JSON parsing)", samples[6], samples[11]);
    drop(core);

    // Every page turn saves the reader's place, and state.json with it. Over 20 ms, the catalog
    // is to move to SQLite (B16.11).
    for begun in [5000, 500] {
        let books: serde_json::Map<_, _> = state.clone().into_iter().take(begun).collect();
        fs::write(data.join("state.json"), serde_json::to_vec(&json!({"schemaVersion":1,"books":books})).unwrap())
            .unwrap();
        let core = profile(tmp.path());
        let id = format!("{:020x}", 7);
        let mut turns: Vec<_> = (0..12)
            .map(|n| {
                let start = Instant::now();
                progress(&core, &id, 100 + i64::from(n), n + 1);
                start.elapsed()
            })
            .collect();
        turns.sort();
        let size = fs::metadata(data.join("state.json")).unwrap().len();
        eprintln!(
            "a page turn with {begun} books begun ({size} bytes): median {:?}, maximum {:?}",
            turns[6], turns[11]
        );
    }
}
