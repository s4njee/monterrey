//! The broken set from tools/sample-library/make_fixtures.py (backlog-v1.md
//! L7.2): opening any of them names the problem, and none is added as a book.
//! PDFs are checked in the webview after this (open-smoke.js covers them), so
//! here they only wait for that check.
use std::path::Path;

use monterrey_core::open::Opened;
use monterrey_core::{Core, Store};

#[test]
fn broken_files_each_say_what_is_wrong() {
    let samples = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tools/sample-library/books");
    if !samples.join("Books/Fixtures/Broken").is_dir() {
        eprintln!("skipped: run `make sample-library` first");
        return;
    }
    let root = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(root.path().join("data"), root.path().join("cache")));
    let cases = [
        ("Books/Fixtures/Broken/empty.epub", Some("This file is empty.")),
        ("Books/Fixtures/Broken/wrong-extension.epub", Some("This file isn't a readable EPUB.")),
        (
            "Books/Fixtures/Broken/drm-protected.epub",
            Some("This book is protected by DRM, and Monterrey doesn't open protected books."),
        ),
        ("Comics/Broken/no-images.cbz", Some("This archive has no page images.")),
        ("Comics/Broken/wide-page.cbz", Some("An image exceeds the 16384-pixel side")),
        ("Books/Fixtures/Broken/cut-short.pdf", None),
        ("Books/Fixtures/Broken/password.pdf", None),
    ];
    let paths: Vec<_> = cases.iter().map(|(p, _)| samples.join(p)).collect();
    let report = core.add_paths(&paths);
    for ((path, want), entry) in cases.iter().zip(&report.entries) {
        match (want, entry) {
            (Some(want), Opened::Failed { error, .. }) => assert!(error.starts_with(want), "{path}: {error}"),
            (None, Opened::CheckingPdf { .. }) => {}
            _ => panic!("{path}: {}", serde_json::to_string(entry).unwrap()),
        }
    }
    let library = core.handle(&monterrey_core::Request { method: "GET", path: "/api/books", query: "", body: b"" });
    let books: serde_json::Value = serde_json::from_slice(&library.body).unwrap();
    assert!(
        books["books"].as_array().is_none_or(|b| b.iter().all(|b| b["kind"] != "book" || b["format"] == "pdf")),
        "{books}"
    );
}
