//! Search inside every book on this computer (B17.5).
use std::fs;
use std::io::Write;
use std::path::Path;

use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};
use zip::write::SimpleFileOptions;

fn call(core: &Core, method: &str, url: &str, body: Value) -> (u16, Value) {
    let (path, query) = url.split_once('?').unwrap_or((url, ""));
    let body = serde_json::to_vec(&body).unwrap();
    let response = core.handle(&Request { method, path, query, body: &body });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

fn epub(path: &Path, title: &str, chapters: &[&str]) {
    let mut zip = zip::ZipWriter::new(fs::File::create(path).unwrap());
    let mut put = |name: &str, text: &str| {
        zip.start_file(name, SimpleFileOptions::default()).unwrap();
        zip.write_all(text.as_bytes()).unwrap();
    };
    put("mimetype", "application/epub+zip");
    put(
        "META-INF/container.xml",
        r#"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
    );
    let (mut items, mut spine) = (String::new(), String::new());
    for (i, text) in chapters.iter().enumerate() {
        put(
            &format!("c{i}.xhtml"),
            &format!("<html><head><title>Hidden</title></head><body><p>{text}</p></body></html>"),
        );
        items += &format!(r#"<item id="c{i}" href="c{i}.xhtml" media-type="application/xhtml+xml"/>"#);
        spine += &format!(r#"<itemref idref="c{i}"/>"#);
    }
    put(
        "book.opf",
        &format!(
            r#"<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title></metadata><manifest>{items}</manifest><spine>{spine}</spine></package>"#
        ),
    );
    zip.finish().unwrap();
}

fn index(core: &Core) {
    for _ in 0..50 {
        if !core.index_book_text() {
            return;
        }
    }
    panic!("the index is never done");
}

fn titles(found: &Value) -> Vec<&str> {
    found["items"].as_array().unwrap().iter().map(|item| item["title"].as_str().unwrap()).collect()
}

#[test]
fn local_books_are_searched_once_it_is_turned_on() {
    let dir = tempfile::tempdir().unwrap();
    let books = dir.path().join("books");
    fs::create_dir(&books).unwrap();
    epub(&books.join("sea.epub"), "The Sea", &["Nothing here.", "The keeper wrote down the <b>winds</b> of Março."]);
    epub(&books.join("hill.epub"), "The Hill", &["No wind reached the valley."]);
    fs::write(books.join("notes.txt"), "Wind and rain, wind and rain.").unwrap();
    let mut pdf = b"%PDF-1.4\n".to_vec();
    pdf.extend([b'x'; 2000]);
    fs::write(books.join("chart.pdf"), pdf).unwrap();
    let data = dir.path().join("data");
    let core = Core::new(Store::open(data.clone(), dir.path().join("cache")));
    core.store.add_folder(&books).unwrap();
    core.store.add_file(&books.join("notes.txt"), None).unwrap();
    let search = |query: &str| call(&core, "GET", &format!("/api/local/text/search?{query}"), Value::Null).1;

    // Off until it's asked for, and nothing is written.
    assert!(!core.index_book_text());
    assert_eq!(call(&core, "GET", "/api/local/text", Value::Null).1, json!({"on": false}));
    assert_eq!(search("q=wind"), json!({"on": false, "items": [], "more": false}));
    assert!(!data.join("book-text.sqlite3").exists());

    let (status, state) = call(&core, "POST", "/api/local/text", Value::Null);
    assert_eq!((status, &state["on"], &state["ready"], &state["total"]), (200, &json!(true), &json!(0), &json!(4)));
    index(&core);
    assert_eq!(call(&core, "GET", "/api/local/text", Value::Null).1["ready"], 3);

    let found = search("q=wind");
    let mut names = titles(&found);
    names.sort_unstable();
    assert_eq!(names, ["The Hill", "The Sea", "notes"]);
    // The other filters of the library still count.
    assert_eq!(titles(&search("q=wind&format=pdf")), [""; 0]);
    let sea = search("q=keeper%20marco");
    assert_eq!(titles(&sea), ["The Sea"]);
    let hit = &sea["items"][0]["textMatches"][0];
    assert_eq!(hit["snippet"]["highlight"], "keeper");
    assert_eq!((&hit["locator"]["href"], &hit["locator"]["locations"]["position"]), (&json!("c1.xhtml"), &json!(2)));
    assert_eq!(titles(&search("q=hidden")), [""; 0]);

    // A PDF's text comes from the page, after its pages and cover are known.
    let (_, job) = call(&core, "POST", "/api/local/pdf/claim", json!({}));
    assert_eq!(job["text"], false);
    let ready = json!({"status": "ready", "pages": [{"width": 1, "height": 1}, {"width": 1, "height": 1}],
        "cover": null});
    let complete = "/api/local/pdf/complete";
    assert_eq!(call(&core, "POST", complete, json!({"token": job["token"], "result": ready})).0, 204);
    let (_, job) = call(&core, "POST", "/api/local/pdf/claim", json!({}));
    assert_eq!(job["text"], true);
    let text = json!({"status": "text", "pages": ["Depths", "Prevailing\nwinds"]});
    assert_eq!(call(&core, "POST", complete, json!({"token": job["token"], "result": text})).0, 204);
    assert_eq!(call(&core, "POST", "/api/local/pdf/claim", json!({})).0, 204);
    let found = search("q=prevailing%20wind");
    assert_eq!(titles(&found), ["chart"]);
    assert_eq!(found["items"][0]["textMatches"][0]["locator"]["locations"]["fragments"], json!(["page=2"]));

    // A book that leaves the library leaves the index.
    let hill = core.store.books().into_iter().find(|b| b.title == "The Hill").unwrap();
    core.store.remove_book(&hill.id).unwrap();
    index(&core);
    assert_eq!(titles(&search("q=valley")), [""; 0]);

    // Deleting it turns it off, and the next start agrees.
    let (status, storage) = call(&core, "DELETE", "/api/local/storage/text", Value::Null);
    assert_eq!(status, 200);
    let size = storage["items"].as_array().unwrap().iter().find(|item| item["id"] == "text").unwrap();
    assert_eq!(size["bytes"], 0);
    assert_eq!(search("q=wind")["on"], false);
    assert!(!core.index_book_text());
    let left: Vec<_> = fs::read_dir(&data).unwrap().flatten().map(|e| e.file_name()).collect();
    assert!(!left.iter().any(|name| name.to_string_lossy().starts_with("book-text")), "{left:?}");
}
