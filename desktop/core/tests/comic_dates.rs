//! PAR-1: local comics are dated as the server dates them, from their names, from
//! placeholder folders, and from their series, and the API gives month and year.

use std::fs;
use std::io::{Cursor, Write};
use std::path::Path;

use monterrey_core::{Core, Request, Store};
use serde_json::Value;

fn page() -> Vec<u8> {
    let mut bytes = Vec::new();
    image::codecs::jpeg::JpegEncoder::new(&mut bytes)
        .encode(&[80, 90, 70, 80, 90, 70], 2, 1, image::ExtendedColorType::Rgb8)
        .unwrap();
    bytes
}

fn cbz(path: &Path, info: Option<&str>) {
    let mut writer = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let options = zip::write::SimpleFileOptions::default();
    writer.start_file("001.jpg", options).unwrap();
    writer.write_all(&page()).unwrap();
    // Different bytes for each file: the same content is one book, wherever it is.
    writer.start_file("about.txt", options).unwrap();
    writer.write_all(path.to_string_lossy().as_bytes()).unwrap();
    if let Some(xml) = info {
        writer.start_file("ComicInfo.xml", options).unwrap();
        writer.write_all(xml.as_bytes()).unwrap();
    }
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, writer.finish().unwrap().into_inner()).unwrap();
}

fn books(core: &Core) -> Vec<Value> {
    let r = core.handle(&Request { method: "GET", path: "/api/books", query: "limit=100", body: b"" });
    let body: Value = serde_json::from_slice(&r.body).unwrap();
    body["items"].as_array().unwrap().clone()
}

fn date(books: &[Value], title: &str) -> (Option<i64>, Option<i64>) {
    let book = books.iter().find(|b| b["title"] == title).unwrap_or_else(|| panic!("no {title} in {books:#?}"));
    (book["year"].as_i64(), book["month"].as_i64())
}

#[test]
fn a_scanned_folder_dates_its_comics_like_the_server() {
    let tmp = tempfile::tempdir().unwrap();
    let lib = tmp.path().join("comics");
    cbz(&lib.join("Marvel/197406 Amazing Spider-Man v1 133.cbz"), None);
    cbz(&lib.join("Marvel/Amazing Spider-Man v1 134.cbz"), None);
    cbz(&lib.join("Marvel/Thor v1 001 (2017) (Digital) (Empire).cbz"), None);
    cbz(
        &lib.join("Marvel/Saga 001.cbz"),
        Some("<ComicInfo><Series>Saga</Series><Number>1</Number><Year>2012</Year><Month>3</Month></ComicInfo>"),
    );
    cbz(&lib.join("Watchmen.cbz"), None);
    // The chronology's placeholder for the Thor issue, under its release day.
    fs::create_dir_all(lib.join("Chronology/2018/20180124")).unwrap();
    fs::write(lib.join("Chronology/2018/20180124/Thor v1 001.cbr"), b"").unwrap();

    let core = Core::new(Store::open(tmp.path().join("data"), tmp.path().join("cache")));
    let report = core.store.add_folder(&lib).unwrap();
    assert!(report.failed.is_empty(), "placeholders aren't failures: {:?}", report.failed);
    assert_eq!(report.added, 5, "placeholders aren't books");

    let all = books(&core);
    assert_eq!(date(&all, "Amazing Spider-Man v1 #133"), (Some(1974), Some(6)));
    assert_eq!(date(&all, "Amazing Spider-Man v1 #134"), (Some(1974), Some(6)), "from its series");
    assert_eq!(date(&all, "Thor v1 #1"), (Some(2018), Some(1)), "from the placeholder's folder, near its (2017)");
    assert_eq!(date(&all, "Saga #1"), (Some(2012), Some(3)), "from ComicInfo");
    assert_eq!(date(&all, "Watchmen"), (None, None));

    // Decades and their counts, and a decade's comics as published (C3.1).
    let r = core.handle(&Request { method: "GET", path: "/api/books/decades", query: "", body: b"" });
    let decades: Value = serde_json::from_slice(&r.body).unwrap();
    assert_eq!(
        decades,
        serde_json::json!({"decades": [{"decade": 1970, "count": 2}, {"decade": 2010, "count": 2}], "undated": 1})
    );
    let titles = |query: &str| -> Vec<String> {
        let r = core.handle(&Request { method: "GET", path: "/api/books", query, body: b"" });
        let body: Value = serde_json::from_slice(&r.body).unwrap();
        body["items"].as_array().unwrap().iter().map(|b| b["title"].as_str().unwrap().to_string()).collect()
    };
    assert_eq!(titles("decade=2010&sort=published"), ["Saga #1", "Thor v1 #1"]);
    assert_eq!(
        titles("decade=1970&year=1974&sort=grouped"),
        ["Amazing Spider-Man v1 #133", "Amazing Spider-Man v1 #134"]
    );
    assert_eq!(titles("decade=undated"), ["Watchmen"]);
    let bad = core.handle(&Request { method: "GET", path: "/api/books", query: "decade=1965", body: b"" });
    assert_eq!(bad.status, 400);

    // A rescan keeps the dates without re-reading unchanged files.
    // The folder as the library stores it: canonical, which on Windows is a \\?\ path.
    let again = core.store.scan_folder(&report.folder);
    assert!(again.failed.is_empty() && again.unavailable.is_none(), "{again:?}");
    assert_eq!(date(&books(&core), "Amazing Spider-Man v1 #134"), (Some(1974), Some(6)));
}

fn archive(path: &Path, pages: &[&str]) {
    let mut writer = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let options = zip::write::SimpleFileOptions::default();
    for name in pages {
        writer.start_file(*name, options).unwrap();
        writer.write_all(&page()).unwrap();
    }
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, writer.finish().unwrap().into_inner()).unwrap();
}

fn get(core: &Core, path: &str) -> (u16, Vec<u8>) {
    let r = core.handle(&Request { method: "GET", path, query: "", body: b"" });
    (r.status, r.body)
}

#[test]
fn an_archive_of_issues_lists_one_book_per_issue() {
    let tmp = tempfile::tempdir().unwrap();
    let lib = tmp.path().join("comics");
    let file = lib.join("Amazing Spider-Man v1 (2004).cbz");
    archive(
        &file,
        &[
            "ASM/200408 Amazing Spider-Man v1 050 (Sony Pictures Edition)/01.jpg",
            "ASM/200408 Amazing Spider-Man v1 050 (Sony Pictures Edition)/02.jpg",
            "ASM/200409 Amazing Spider-Man v1 051/01.jpg",
        ],
    );
    let core = Core::new(Store::open(tmp.path().join("data"), tmp.path().join("cache")));
    let report = core.store.add_folder(&lib).unwrap();
    assert!(report.failed.is_empty(), "{:?}", report.failed);

    let all = books(&core);
    assert_eq!(all.len(), 2, "{all:#?}");
    let issue = |title: &str| all.iter().find(|b| b["title"] == title).unwrap_or_else(|| panic!("no {title}")).clone();
    let first = issue("Amazing Spider-Man v1 #50 (Sony Pictures Edition)");
    let second = issue("Amazing Spider-Man v1 #51");
    assert_eq!((first["pageCount"].as_u64(), second["pageCount"].as_u64()), (Some(2), Some(1)));
    assert_eq!((first["year"].as_i64(), first["month"].as_i64()), (Some(2004), Some(8)));
    assert_eq!(second["seriesIndex"], 51.0);
    assert!(!first["cover"].is_null() && !second["cover"].is_null(), "each issue has its own cover");

    // Each issue reads only its own pages.
    let second_id = second["id"].as_str().unwrap();
    assert_eq!(get(&core, &format!("/api/books/{second_id}/pages/0")).0, 200);
    assert_ne!(get(&core, &format!("/api/books/{second_id}/pages/1")).0, 200);

    // Rewritten as one issue, the archive is one book again and the issues go.
    archive(&file, &["01.jpg", "02.jpg"]);
    // The folder as the library stores it: canonical, which on Windows is a \\?\ path.
    let again = core.store.scan_folder(&report.folder);
    assert!(again.failed.is_empty() && again.unavailable.is_none(), "{again:?}");
    let all = books(&core);
    assert_eq!(all.len(), 1, "{all:#?}");
    assert_eq!((all[0]["title"].as_str(), all[0]["year"].as_i64()), (Some("Amazing Spider-Man v1"), Some(2004)));
}

#[test]
fn copies_of_one_issue_in_local_folders_show_once() {
    let tmp = tempfile::tempdir().unwrap();
    let (one, two) = (tmp.path().join("Marvel"), tmp.path().join("Chronology"));
    archive(&one.join("196311 Amazing Spider-Man v1 006.cbz"), &["a1.jpg", "a2.jpg"]);
    archive(&two.join("1963/196311 Amazing Spider-Man 006.cbz"), &["b1.jpg", "b2.jpg", "b3.jpg"]);
    archive(&two.join("1963/196312 Amazing Spider-Man 007.cbz"), &["c1.jpg"]);
    // Without a date, two books with one title may be different comics.
    archive(&one.join("Watchmen 001.cbz"), &["d1.jpg"]);
    archive(&two.join("Watchmen 001.cbz"), &["e1.jpg", "e2.jpg"]);
    let core = Core::new(Store::open(tmp.path().join("data"), tmp.path().join("cache")));
    core.store.add_folder(&one).unwrap();
    let first = books(&core);
    let opened = first.iter().find(|b| b["title"] == "Amazing Spider-Man v1 #6").unwrap()["id"].as_str().unwrap();
    core.store.add_folder(&two).unwrap();

    let pages = |core: &Core| -> Vec<u64> {
        let all = books(core);
        assert_eq!(all.len(), 4, "{all:#?}");
        all.iter()
            .filter(|b| b["title"].as_str().unwrap().ends_with("#6"))
            .map(|b| b["pageCount"].as_u64().unwrap())
            .collect()
    };
    assert_eq!(pages(&core), [3], "the copy with more pages");
    let r = core.handle(&Request { method: "GET", path: "/api/books/decades", query: "", body: b"" });
    let decades: Value = serde_json::from_slice(&r.body).unwrap();
    assert_eq!(decades["decades"], serde_json::json!([{"decade": 1960, "count": 2}]));

    // The other copy still opens, and one that has been opened is the one listed.
    assert_eq!(get(&core, &format!("/api/books/{opened}")).0, 200);
    let place =
        br#"{"locator":{"href":"1.jpg","type":"image/jpeg","locations":{"position":1}},"totalProgression":0.5}"#;
    let r =
        core.handle(&Request { method: "PUT", path: &format!("/api/books/{opened}/progress"), query: "", body: place });
    assert!(r.status < 300, "{} {}", r.status, String::from_utf8_lossy(&r.body));
    assert_eq!(pages(&core), [2], "the copy being read");
}
