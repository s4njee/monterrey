use std::fs;
use std::path::Path;

use base64::Engine;
use monterrey_core::{Core, Request, Response, Store};
use serde_json::{Value, json};

struct Profile(tempfile::TempDir);

impl Profile {
    fn new() -> Self {
        Self(tempfile::tempdir().unwrap())
    }

    fn open(&self) -> Core {
        Core::new(Store::open(self.0.path().join("data"), self.0.path().join("cache")))
    }
}

fn call(core: &Core, method: &str, url: &str, body: Value) -> (u16, Value) {
    let (path, query) = url.split_once('?').unwrap_or((url, ""));
    let body = serde_json::to_vec(&body).unwrap();
    let response = core.handle(&Request { method, path, query, body: &body });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

fn range(core: &Core, id: &str, revision: &str, range: &str) -> Response {
    core.handle_with_range(
        &Request {
            method: "GET",
            path: &format!("/api/books/{id}/file"),
            query: &format!("revision={revision}"),
            body: b"",
        },
        Some(range),
    )
}

fn named_fixture(path: &Path, marker: u8) -> Vec<u8> {
    let mut bytes = b"%PDF-1.4\n".to_vec();
    bytes.extend(std::iter::repeat_n(marker, (1 << 20) + 128));
    bytes.extend_from_slice(b"\n%%EOF\n");
    fs::write(path, &bytes).unwrap();
    bytes
}

#[test]
fn local_pdf_import_ranges_retry_and_resume() {
    let profile = Profile::new();
    let folder = profile.0.path().join("books");
    fs::create_dir(&folder).unwrap();
    let guide = folder.join("guide.PDF");
    let bytes = named_fixture(&guide, b'g');
    let bad = folder.join("invalid.pdf");
    named_fixture(&bad, b'b');
    fs::write(folder.join("empty.pdf"), b"").unwrap();
    let core = profile.open();

    let scanned = core.store.add_folder(&folder).unwrap();
    assert_eq!(scanned.added, 2);
    assert_eq!(scanned.failed.len(), 1);
    assert!(scanned.failed[0].1.contains("empty"));
    let id = core.store.add_file(&guide, None).unwrap();
    let bad_id = core.store.add_file(&bad, None).unwrap();
    assert_eq!(core.store.books().len(), 2);
    let path = format!("/api/books/{id}");
    assert_eq!(call(&core, "GET", &path, Value::Null).1["pdfImport"]["state"], "pending");
    assert_eq!(call(&core, "GET", &format!("{path}/pages"), Value::Null).0, 409);
    let (_, job) = call(&core, "POST", "/api/local/pdf/claim", json!({"prefer": id}));
    assert_eq!(job["id"], id);
    assert_eq!(call(&core, "POST", "/api/local/pdf/claim", json!({"prefer": bad_id})).1["busy"], true);
    let revision = job["revision"].as_str().unwrap();
    let first = range(&core, &id, revision, "bytes=0-7");
    assert_eq!((first.status, first.mime.as_str(), first.body.as_slice()), (206, "application/pdf", &bytes[..8]));
    assert!(first.headers.contains(&("Content-Range", format!("bytes 0-7/{}", bytes.len()))));
    let last = range(&core, &id, revision, &format!("bytes={}-{}", bytes.len() - 6, bytes.len() + 10));
    assert_eq!((last.status, last.body.as_slice()), (206, b"%%EOF\n".as_slice()));
    assert_eq!(range(&core, &id, revision, "bytes=0-1048576").status, 416);
    assert_eq!(range(&core, &id, "old revision", "bytes=0-7").status, 409);
    let complete = "/api/local/pdf/complete";
    let ready = json!({"status": "ready", "title": "Microsoft Word - document.docx", "pages": [
        {"width": 432, "height": 648}, {"width": 960, "height": 800}
    ]});
    assert_eq!(call(&core, "POST", complete, json!({"token": job["token"], "result": ready})).0, 204);
    let (_, bad_job) = call(&core, "POST", "/api/local/pdf/claim", json!({}));
    assert_eq!(bad_job["id"], bad_id);
    assert_eq!(call(&core, "POST", complete, json!({"token": job["token"], "result": ready})).0, 409);
    assert_eq!(
        call(
            &core,
            "POST",
            complete,
            json!({"token": bad_job["token"], "result": {
                "status": "failed", "message": "This PDF is damaged.",
            }})
        )
        .0,
        204
    );
    assert_eq!(call(&core, "GET", &format!("/api/books/{bad_id}/pages"), Value::Null).0, 422);
    assert_eq!(call(&core, "POST", &format!("/api/local/pdf/{bad_id}/retry"), Value::Null).0, 200);
    assert_eq!(call(&core, "GET", &format!("/api/books/{bad_id}"), Value::Null).1["pdfImport"]["state"], "pending");
    let (_, pages) = call(&core, "GET", &format!("{path}/pages"), Value::Null);
    assert_eq!(pages["pages"][1], json!({"index": 1, "width": 960, "height": 800, "spread": true}));
    assert_eq!(call(&core, "GET", &format!("{path}/pages/0"), Value::Null).0, 404);
    let locator = json!({"href": "publication.pdf", "type": "application/pdf",
        "locations": {"position": 2, "fragments": ["page=2"], "totalProgression": 1.0}});
    assert_eq!(
        call(&core, "PUT", &format!("{path}/progress"), json!({"locator": locator, "totalProgression": 1.0})).0,
        200
    );
    drop(core);

    let reopened = profile.open();
    let (_, detail) = call(&reopened, "GET", &path, Value::Null);
    assert_eq!(detail["format"], "pdf");
    assert_eq!(detail["title"], "guide");
    assert_eq!(detail["pageCount"], 2);
    assert_eq!(detail["state"]["locator"], locator);
    assert_eq!(detail["cover"], Value::Null);
    let moved = folder.join("Moved guide.pdf");
    fs::rename(&guide, &moved).unwrap();
    assert_eq!(reopened.store.add_file(&moved, None).unwrap(), id);
    assert_eq!(call(&reopened, "GET", &path, Value::Null).1["title"], "Moved guide");
    fs::write(&moved, b"%PDF-1.4\nchanged").unwrap();
    assert_eq!(range(&reopened, &id, revision, "bytes=0-7").status, 409);
    fs::remove_file(moved).unwrap();
    assert_eq!(range(&reopened, &id, revision, "bytes=0-7").status, 404);
}

#[test]
fn password_status_flows_to_the_reader_without_persisting_decrypted_metadata() {
    let profile = Profile::new();
    let file = Path::new(env!("CARGO_MANIFEST_DIR")).join("../spike/pdf/testdata/locked.pdf");
    let core = profile.open();
    let report = core.add_paths(&[file]);
    let id = core.store.books()[0].id.clone();
    let path = format!("/api/books/{id}");
    let (_, claim) = call(&core, "POST", "/api/local/pdf/claim", Value::Null);
    assert_eq!(claim["coverOnly"], false);
    let result = json!({"token": claim["token"], "result": {"status": "locked"}});
    assert_eq!(call(&core, "POST", "/api/local/pdf/complete", result).0, 204);
    assert!(matches!(report.entries[0].resolved(&core.store), monterrey_core::open::Opened::Book { .. }));
    assert_eq!(call(&core, "POST", "/api/local/pdf/claim", Value::Null).0, 204);
    drop(core);
    let reopened = profile.open();
    let (_, detail) = call(&reopened, "GET", &path, Value::Null);
    assert_eq!(detail["pdfLocked"], true);
    assert!(detail["pdfImport"].is_null() && detail["cover"].is_null());
    let (_, reader) = call(&reopened, "GET", &format!("{path}/pages"), Value::Null);
    assert_eq!(reader["localPdf"]["locked"], true);
    assert_eq!(reader["pages"], json!([]));
}

fn cover_jpeg(width: u32, height: u32) -> String {
    let mut jpeg = Vec::new();
    image::codecs::jpeg::JpegEncoder::new(&mut jpeg)
        .encode_image(&image::RgbImage::from_pixel(width, height, image::Rgb([110, 40, 200])))
        .unwrap();
    base64::engine::general_purpose::STANDARD.encode(jpeg)
}

#[test]
fn cover_backfill_keeps_the_pdf_readable_and_writes_only_bounded_variants() {
    let profile = Profile::new();
    let file = profile.0.path().join("guide.pdf");
    fs::write(&file, include_bytes!("fixtures/field-guide.pdf")).unwrap();
    let core = profile.open();
    let id = core.store.add_file(&file, None).unwrap();
    let path = format!("/api/books/{id}");
    let (_, claim) = call(&core, "POST", "/api/local/pdf/claim", Value::Null);
    let result = json!({"token": claim["token"], "result": {"status": "ready", "title": "Test Guide",
        "pages": [{"width": 432, "height":648}], "cover": cover_jpeg(481, 50)}});
    assert_eq!(call(&core, "POST", "/api/local/pdf/complete", result).0, 204);
    assert!(call(&core, "GET", &path, Value::Null).1["cover"].is_null());
    drop(core);

    // An older profile knows the geometry but has never attempted to cache a cover.
    let library = profile.0.path().join("data/library.json");
    let mut json: Value = serde_json::from_slice(&fs::read(&library).unwrap()).unwrap();
    json["books"][&id].as_object_mut().unwrap().remove("pdfCoverChecked");
    fs::write(library, serde_json::to_vec(&json).unwrap()).unwrap();
    let migrated = profile.open();
    let (_, job) = call(&migrated, "POST", "/api/local/pdf/claim", Value::Null);
    assert_eq!(job["coverOnly"], true);
    assert_eq!(call(&migrated, "GET", &format!("{path}/pages"), Value::Null).0, 200);
    let result = json!({"token": job["token"], "result": {"status": "cover", "cover": cover_jpeg(384, 512)}});
    assert_eq!(call(&migrated, "POST", "/api/local/pdf/complete", result).0, 204);
    drop(migrated);

    let reopened = profile.open();
    assert_eq!(reopened.store.add_file(&file, None).unwrap(), id);
    let (_, detail) = call(&reopened, "GET", &path, Value::Null);
    assert_eq!(detail["title"], "Test Guide");
    assert_eq!(detail["pageCount"], 1);
    assert!(detail["cover"]["small"].is_string());
    for (size, max_width) in [("sm", 260), ("md", 480)] {
        let file = fs::read(reopened.store.cover_path(&id, size)).unwrap();
        let dimensions = imagesize::blob_size(&file).unwrap();
        assert!(dimensions.width <= max_width && dimensions.height <= 640);
    }
    assert_eq!(call(&reopened, "POST", "/api/local/pdf/claim", Value::Null).0, 204);
}
