//! Scans the optional `make sample-library` corpus through the local API.
//! CI requires that corpus. The checked-in regression set is in reader_fixtures.rs.

use std::env;
use std::path::{Path, PathBuf};

use monterrey_core::{Core, Request, Store};
use serde_json::Value;

fn get(core: &Core, url: &str) -> (u16, Value) {
    let (path, query) = url.split_once('?').unwrap_or((url, ""));
    let r = core.handle(&Request { method: "GET", path, query, body: b"" });
    (r.status, serde_json::from_slice(&r.body).unwrap_or(Value::Null))
}

fn sample_available(path: &Path, exists: bool, explicit_path: bool) -> bool {
    if exists {
        return true;
    }
    assert!(
        !explicit_path && env::var_os("MONTERREY_REQUIRE_SAMPLE_LIBRARY").is_none(),
        "{} is missing; run `make sample-library`",
        path.display()
    );
    eprintln!("skipping optional sample library check: {} is missing", path.display());
    false
}

#[test]
fn reads_the_sample_library() {
    let requested = env::var_os("MONTERREY_SAMPLE_LIBRARY");
    let books = requested
        .as_ref()
        .map(PathBuf::from)
        .unwrap_or_else(|| Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tools/sample-library/books"));
    if !sample_available(&books, books.is_dir(), requested.is_some()) {
        return;
    }
    let tmp = std::env::temp_dir().join(format!("monterrey-core-test-{}", std::process::id()));
    let core = Core::new(Store::open(tmp.join("data"), tmp.join("cache")));
    let report = core.store.add_folder(&books).expect("scan");
    assert!(report.added > 0, "{report:?}");

    let (status, list) = get(&core, "/api/books?sort=title&limit=500");
    assert_eq!(status, 200);
    let items = list["items"].as_array().unwrap();
    assert_eq!(items.len(), report.added);
    for item in items {
        let id = item["id"].as_str().unwrap();
        let (status, detail) = get(&core, &format!("/api/books/{id}"));
        assert_eq!(status, 200, "{id}");
        if detail["format"] == "epub" {
            let (s, manifest) = get(&core, &format!("/api/books/{id}/pub/manifest.json"));
            assert_eq!(s, 200, "{}", detail["title"]);
            let (_, positions) = get(&core, &format!("/api/books/{id}/pub/~readium/positions.json"));
            assert_eq!(positions["total"], detail["pageCount"], "{}", detail["title"]);
            let first = manifest["readingOrder"][0]["href"].as_str().unwrap();
            let r = core.handle(&Request {
                method: "GET",
                path: &format!("/api/books/{id}/pub/{first}"),
                query: "",
                body: b"",
            });
            assert_eq!(r.status, 200, "{} {first}", detail["title"]);
        } else if detail["format"] == "pdf" {
            assert_eq!(detail["pdfImport"]["state"], "pending");
            let path = format!("/api/books/{id}/file");
            let file = core
                .handle_with_range(&Request { method: "GET", path: &path, query: "", body: b"" }, Some("bytes=0-7"));
            assert_eq!(file.status, 206);
            assert_eq!(file.mime, "application/pdf");
            assert!(file.body.starts_with(b"%PDF-"));
        } else {
            let (s, pages) = get(&core, &format!("/api/books/{id}/pages"));
            assert_eq!(s, 200);
            if pages["localCbr"] == true {
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(40);
                loop {
                    let (status, progress) = get(&core, &format!("/api/local/cbr/{id}/0"));
                    assert_eq!(status, 200, "{progress}");
                    if progress["state"] == "ready" {
                        break;
                    }
                    assert_eq!(progress["state"], "extracting", "{progress}");
                    assert!(std::time::Instant::now() < deadline, "{progress}");
                    std::thread::sleep(std::time::Duration::from_millis(10));
                }
            }
            let url = pages["pages"][0]["url"].as_str().unwrap().to_string();
            let r = core.handle(&Request { method: "GET", path: &url, query: "w=320", body: b"" });
            assert_eq!(r.status, 200, "{}", detail["title"]);
        }
    }
    let (_, home) = get(&core, "/api/home");
    assert_eq!(home["total"].as_u64().unwrap() as usize, items.len());
    drop(core);
    let reopened = Core::new(Store::open(tmp.join("data"), tmp.join("cache")));
    let (_, listed) = get(&reopened, "/api/books?sort=title&limit=500");
    assert_eq!(listed["total"], report.added);
    assert!(listed["items"].as_array().unwrap().iter().any(|book| book["format"] == "epub"));
    assert!(listed["items"].as_array().unwrap().iter().any(|book| book["format"] == "cbz"));
    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn middlemarch_contents_and_search() {
    let file = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../tools/sample-library/books/Books/george-eliot_middlemarch.epub");
    if !sample_available(&file, file.is_file(), false) {
        return;
    }
    let tmp = std::env::temp_dir().join(format!("monterrey-core-mm-{}", std::process::id()));
    let core = Core::new(Store::open(tmp.join("data"), tmp.join("cache")));
    let id = core.store.add_file(&file, None).unwrap();
    let (_, d) = get(&core, &format!("/api/books/{id}"));
    assert_eq!(d["title"], "Middlemarch");
    assert_eq!(d["authors"][0], "George Eliot");
    assert!(d["wordCount"].as_u64().unwrap() > 300_000);
    assert!(d["contents"].as_array().unwrap().len() > 80);
    assert!(d["cover"].is_object());
    let (s, found) = get(&core, &format!("/api/books/{id}/search?q=Dorothea&limit=5"));
    assert_eq!(s, 200);
    assert_eq!(found["results"].as_array().unwrap().len(), 5, "{found}");
    assert!(found["total"].as_u64().unwrap() > 100);
    let _ = std::fs::remove_dir_all(&tmp);
}
