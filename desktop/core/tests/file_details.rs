//! Writing edited details into an EPUB or CBZ, and putting the original back (B17.7).
use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::Path;

use monterrey_core::comic::ComicInfo;
use monterrey_core::epub::Epub;
use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

fn call(core: &Core, method: &str, url: &str, body: Value) -> (u16, Value) {
    let (path, query) = url.split_once('?').unwrap_or((url, ""));
    let body = serde_json::to_vec(&body).unwrap();
    let response = core.handle(&Request { method, path, query, body: &body });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

fn zip(path: &Path, files: &[(&str, &[u8])]) {
    let mut out = ZipWriter::new(File::create(path).unwrap());
    for (name, data) in files {
        let method = if *name == "mimetype" { CompressionMethod::Stored } else { CompressionMethod::Deflated };
        out.start_file(*name, SimpleFileOptions::DEFAULT.compression_method(method)).unwrap();
        out.write_all(data).unwrap();
    }
    out.finish().unwrap();
}

fn entry(path: &Path, name: &str) -> String {
    let mut text = String::new();
    ZipArchive::new(File::open(path).unwrap()).unwrap().by_name(name).unwrap().read_to_string(&mut text).unwrap();
    text
}

fn epub(path: &Path, version: &str, metadata: &str) {
    let opf = format!(
        r##"<?xml version="1.0" encoding="utf-8"?>
<!-- made by hand -->
<package xmlns="http://www.idpf.org/2007/opf" xmlns:opf="http://www.idpf.org/2007/opf" version="{version}" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="id">urn:x:1</dc:identifier>
    {metadata}
    <dc:language>en</dc:language>
  </metadata>
  <manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/><item id="b" href="b.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="a"/><itemref idref="b"/></spine>
</package>"##
    );
    let page = |text: &str| format!("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>{text}</p></body></html>");
    zip(
        path,
        &[
            ("mimetype", b"application/epub+zip"),
            (
                "META-INF/container.xml",
                br#"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="O/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
            ),
            ("O/book.opf", opf.as_bytes()),
            ("O/a.xhtml", page("one").as_bytes()),
            ("O/b.xhtml", page("two").as_bytes()),
        ],
    );
}

fn edit(core: &Core, id: &str, title: &str, authors: Value, series: &str, number: Value, tags: Value) {
    let body = json!({"metadata": {"title": title, "authors": authors, "series": series, "seriesIndex": number, "tags": tags}});
    let (status, answer) = call(core, "PUT", &format!("/api/local/books/{id}/metadata"), body);
    assert!(status < 300, "{answer}");
}

#[test]
fn an_epub_takes_its_details_and_stays_the_same_book() {
    let dir = tempfile::tempdir().unwrap();
    let folder = dir.path().join("Books");
    fs::create_dir(&folder).unwrap();
    let path = folder.join("sea.epub");
    epub(
        &path,
        "3.0",
        r##"<dc:title id="t">Old &amp; tired</dc:title><meta refines="#t" property="title-type">main</meta><meta refines="#t" property="file-as">Old, The</meta>
    <dc:title id="s">A subtitle</dc:title><meta refines="#s" property="title-type">subtitle</meta>
    <dc:creator id="c1">Ann Keeper</dc:creator><meta refines="#c1" property="role">aut</meta><meta refines="#c1" property="file-as">Keeper, Ann</meta>
    <dc:creator id="c2">Gone Person</dc:creator><meta refines="#c2" property="role">aut</meta>
    <dc:creator id="c3">Tess Lator</dc:creator><meta refines="#c3" property="role">trl</meta>
    <dc:subject>Sea</dc:subject><meta property="dcterms:modified">2001-01-01T00:00:00Z</meta>
    <meta property="belongs-to-collection" id="series">Wrong</meta><meta refines="#series" property="group-position">9</meta>"##,
    );
    let before = fs::read(&path).unwrap();
    let title = |core: &Core, id: &str| {
        let (_, manifest) = call(core, "GET", &format!("/api/books/{id}/pub/manifest.json"), Value::Null);
        manifest["metadata"]["title"].to_string()
    };
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    // The library knows the folder by its full path, which on Windows is written another way.
    let folder = core.store.add_folder(&folder).unwrap().folder;
    let id = core.store.books()[0].id.clone();
    let file = format!("/api/local/books/{id}/file");
    assert_eq!(call(&core, "GET", &file, Value::Null).1, json!({"changes": [], "why": null, "original": false}));
    assert_eq!(call(&core, "POST", &file, Value::Null).0, 422, "nothing is edited");

    let place = json!({"locator": {"href": "O/b.xhtml", "type": "application/xhtml+xml", "locations": {"progression": 0.5}}, "totalProgression": 0.75, "progressUpdatedAt": 50, "updatedAt": 50});
    let (status, answer) = call(&core, "PUT", &format!("/api/books/{id}/progress"), place);
    assert!(status < 300, "{answer}");
    core.store.put_highlight(&id, "h1", 10, json!({"note": "here"})).unwrap();
    edit(
        &core,
        &id,
        "Tides <& more>",
        json!(["Bo Field", "Ann Keeper"]),
        "Shores",
        json!(2.5),
        json!(["sea", "storms"]),
    );
    assert!(title(&core, &id).contains("tired"));
    let (_, plan) = call(&core, "GET", &file, Value::Null);
    assert_eq!(plan["changes"], json!(["title", "authors", "series", "tags"]));
    assert_eq!(fs::read(&path).unwrap(), before, "only when asked");
    let (status, answer) = call(&core, "POST", &file, Value::Null);
    assert_eq!((status, &answer), (200, &json!({"changes": [], "why": null, "original": true})));

    assert!(title(&core, &id).contains("Tides"), "a book that was open is read again");
    let meta = Epub::open(&path).unwrap().meta;
    assert_eq!((meta.title.as_str(), meta.subtitle.as_str()), ("Tides <& more>", "A subtitle"));
    assert_eq!(meta.authors, ["Bo Field", "Ann Keeper"]);
    assert_eq!((meta.series.as_str(), meta.series_index), ("Shores", Some(2.5)));
    assert_eq!(meta.credits.genres, ["Sea", "storms"]);
    assert_eq!(meta.credits.translators, ["Tess Lator"]);
    let opf = entry(&path, "O/book.opf");
    assert!(opf.contains("<!-- made by hand -->") && opf.contains("Keeper, Ann"), "{opf}");
    assert!(
        !opf.contains("Old, The") && !opf.contains("Wrong") && !opf.contains("#c2") && !opf.contains("2001"),
        "{opf}"
    );
    let mut zip = ZipArchive::new(File::open(&path).unwrap()).unwrap();
    let first = zip.by_index(0).unwrap();
    assert_eq!((first.name().unwrap().as_ref(), first.compression()), ("mimetype", CompressionMethod::Stored));
    drop(first);
    drop(zip);

    // The same book, also after a scan, a move and a restart.
    let same = |core: &Core| {
        assert_eq!(core.store.books().iter().map(|b| b.id.as_str()).collect::<Vec<_>>(), [&id]);
        let state = core.store.state(&id);
        assert_eq!(state.progress.unwrap().total_progression, 0.75);
        assert!(state.highlights.contains_key("h1"));
    };
    same(&core);
    core.store.scan_folder(&folder);
    same(&core);
    let moved = folder.join("moved.epub");
    fs::rename(&path, &moved).unwrap();
    assert_eq!(core.store.scan_folder(&folder).unavailable, None);
    same(&core);
    assert!(core.store.books()[0].path.ends_with("moved.epub"));
    drop(core);
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    same(&core);
    assert_eq!(fs::read_dir(&folder).unwrap().count(), 1, "nothing is left behind");

    // A second change keeps the first original, and undoing brings it back byte for byte.
    edit(&core, &id, "Tides", json!(["Bo Field", "Ann Keeper"]), "", Value::Null, json!([]));
    let (status, answer) = call(&core, "POST", &file, Value::Null);
    assert_eq!(status, 200, "{answer}");
    let meta = Epub::open(&moved).unwrap().meta;
    assert_eq!((meta.title.as_str(), meta.series.as_str()), ("Tides", ""));
    let (_, answer) = call(&core, "DELETE", &file, Value::Null);
    assert_eq!(answer["original"], false, "{answer}");
    assert_eq!(fs::read(&moved).unwrap(), before);
    same(&core);
    assert_eq!(call(&core, "DELETE", &file, Value::Null).0, 422);

    // A file that something else changed is left alone.
    epub(&moved, "3.0", "<dc:title>Other</dc:title>");
    let other = fs::read(&moved).unwrap();
    assert_eq!(call(&core, "POST", &file, Value::Null).0, 422);
    assert_eq!(fs::read(&moved).unwrap(), other);
}

#[test]
fn old_epubs_and_odd_files() {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let old = dir.path().join("old.epub");
    epub(
        &old,
        "2.0",
        r#"<dc:title>Old</dc:title><dc:creator opf:role="aut" opf:file-as="Keeper, Ann">Ann Keeper</dc:creator>
        <opf:meta name="calibre:series" content="Was"/><opf:meta name="calibre:series_index" content="1"/>"#,
    );
    let id = core.store.add_file(&old, None).unwrap();
    edit(&core, &id, "New", json!(["Ann Keeper", "Émile Zôla"]), "Is \"now\"", json!(3), json!([]));
    let (status, answer) = call(&core, "POST", &format!("/api/local/books/{id}/file"), Value::Null);
    assert_eq!(status, 200, "{answer}");
    let opf = entry(&old, "O/book.opf");
    assert!(opf.contains("Keeper, Ann") && !opf.contains("belongs-to-collection") && !opf.contains("Was"), "{opf}");

    let text = dir.path().join("plain.txt");
    fs::write(&text, "Some words.").unwrap();
    let id = core.store.add_file(&text, None).unwrap();
    edit(&core, &id, "New", json!([]), "", Value::Null, json!([]));
    let (status, answer) = call(&core, "POST", &format!("/api/local/books/{id}/file"), Value::Null);
    assert_eq!((status, answer["error"].as_str().is_some()), (422, true), "{answer}");
    assert_eq!(fs::read_to_string(&text).unwrap(), "Some words.");
}

#[test]
fn a_comic_takes_its_details() {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let mut page = Vec::new();
    let image = image::RgbImage::from_pixel(8, 12, image::Rgb([200, 10, 10]));
    image.write_to(&mut std::io::Cursor::new(&mut page), image::ImageFormat::Png).unwrap();
    let info = b"<?xml version=\"1.0\"?><ComicInfo xmlns:xsi=\"x\"><Series>Old</Series><Number>1</Number><Year>1999</Year><Writer>Ann, Cy</Writer><Penciller>Dee</Penciller><Tags>one</Tags><Pages><Page Image=\"0\" Type=\"FrontCover\"/></Pages></ComicInfo>";
    let path = dir.path().join("Old 001.cbz");
    zip(&path, &[("p/02.png", &page), ("p/01.png", &page), ("p/ComicInfo.xml", info), ("notes.txt", b"kept")]);
    let id = core.store.add_file(&path, None).unwrap();
    let file = format!("/api/local/books/{id}/file");
    edit(&core, &id, "The start", json!(["Bo", "Dee"]), "New", json!(1.5), json!(["two"]));
    let (status, answer) = call(&core, "POST", &file, Value::Null);
    assert_eq!((status, &answer["changes"]), (200, &json!([])), "{answer}");
    let xml = entry(&path, "p/ComicInfo.xml");
    let now = ComicInfo::parse(&xml);
    assert_eq!((now.title.as_str(), now.series.as_str(), now.number.as_str()), ("The start", "New", "1.5"));
    assert_eq!((now.credits.writers, now.credits.pencillers), (vec!["Bo".to_owned()], vec!["Dee".to_owned()]));
    assert_eq!(now.credits.tags, ["one", "two"]);
    assert_eq!((now.year, now.front_cover), (Some(1999), Some(0)));
    assert!(xml.find("<Title>") < xml.find("<Series>"), "{xml}");
    assert_eq!(entry(&path, "notes.txt"), "kept");
    assert_eq!(core.store.books()[0].id, id);
    let storage = call(&core, "GET", "/api/local/storage", Value::Null).1;
    let originals = storage["items"].as_array().unwrap().iter().find(|i| i["id"] == "originals").unwrap();
    assert!(originals["bytes"].as_u64().unwrap() > 100);

    // Names with commas can't be kept there, and nothing is written.
    edit(&core, &id, "The start", json!(["Field, Bo"]), "New", json!(1.5), json!([]));
    let before = fs::read(&path).unwrap();
    assert_eq!(call(&core, "POST", &file, Value::Null).0, 422);
    assert_eq!(fs::read(&path).unwrap(), before);
    assert_eq!(call(&core, "DELETE", "/api/local/storage/originals", Value::Null).0, 200);
    assert_eq!(call(&core, "GET", &file, Value::Null).1["original"], false);

    // A comic with no details of its own gets a file for them.
    let bare = dir.path().join("Bare 7.cbz");
    zip(&bare, &[("1.png", &page)]);
    let id = core.store.add_file(&bare, None).unwrap();
    edit(&core, &id, "Seven", json!([]), "Bare", json!(7), json!([]));
    let (status, answer) = call(&core, "POST", &format!("/api/local/books/{id}/file"), Value::Null);
    assert_eq!(status, 200, "{answer}");
    assert_eq!(ComicInfo::parse(&entry(&bare, "ComicInfo.xml")).title, "Seven");
}
