//! Quotes and notes were kept in quotes.sqlite3, only on this computer. They're highlights
//! now, which sync (B7.6), and notes on a page are marks (B4.2).
use std::{fs, fs::File, path::Path};

use monterrey_core::{Core, Request, Store};
use rusqlite::{Connection, params};
use serde_json::{Value, json};

fn core(root: &Path) -> Core {
    Core::new(Store::open(root.join("data"), root.join("cache")))
}

fn call(core: &Core, method: &str, path: &str, value: Value) -> (u16, Value) {
    let response = core.handle(&Request { method, path, query: "", body: &serde_json::to_vec(&value).unwrap() });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

struct Books {
    epub: String,
    pdf: String,
    comic: String,
}

fn add_books(core: &Core, root: &Path) -> Books {
    let add = |name: &str, bytes: &[u8]| {
        fs::write(root.join(name), bytes).unwrap();
        core.store.add_file(&root.join(name), None).unwrap()
    };
    Books {
        epub: add("book.epub", include_bytes!("fixtures/typography.epub")),
        pdf: add("guide.pdf", include_bytes!("fixtures/field-guide.pdf")),
        comic: add("comic.cbz", include_bytes!("fixtures/nested.cbz")),
    }
}

/// An id as earlier versions gave quotes.
fn quote_id(digit: &str) -> String {
    format!("quote-{}", digit.repeat(64))
}

/// Writes rows as an earlier version did.
struct Old(Connection);

impl Old {
    fn open(root: &Path) -> Self {
        Self(Connection::open(root.join("data/quotes.sqlite3")).unwrap())
    }
    fn key(&self, format: &str) -> String {
        self.0.query_row("SELECT key FROM books WHERE format=?1", [format], |row| row.get(0)).unwrap()
    }
    fn quote(&self, format: &str, id: &str, text: &str, anchor: &Value, at: i64) {
        self.0
            .execute(
                "INSERT INTO quotes(book_key,id,text,locator,created_at) VALUES(?1,?2,?3,?4,?5)",
                params![self.key(format), id, text, anchor.to_string(), at],
            )
            .unwrap();
    }
    fn note(&self, format: &str, digit: &str, body: &str, target: Value, at: i64) {
        self.0
            .execute(
                "INSERT INTO notes(book_key,id,body,target,created_at,updated_at) VALUES(?1,?2,?3,?4,5,?5)",
                params![self.key(format), digit.repeat(32), body, target.to_string(), at],
            )
            .unwrap();
    }
}

fn passage(text: &str) -> Value {
    json!({"format": "epub", "locator": {"href": "OEBPS/mixed.xhtml", "type": "application/xhtml+xml",
        "locations": {"position": 17}, "text": {"highlight": text}}})
}

fn items(core: &Core, id: &str, kind: &str) -> Vec<Value> {
    let (status, list) = call(core, "GET", &format!("/api/books/{id}/{kind}"), Value::Null);
    assert_eq!(status, 200, "{list}");
    list.as_array().unwrap().iter().filter(|item| item["value"]["deleted"] != true).cloned().collect()
}

#[test]
fn quotes_and_notes_from_earlier_versions_become_highlights_and_marks_once() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let books = add_books(&core(root), root);
    let old = Old::open(root);
    old.quote("epub", &quote_id("a"), "Passage 17.", &passage("Passage 17."), 10);
    old.quote("epub", &quote_id("b"), "Passage 18.", &passage("Passage 18."), 11);
    let offsets =
        json!({"format": "pdf", "page": 1, "first": {"item": 0, "offset": 8}, "last": {"item": 0, "offset": 19}});
    old.quote("pdf", &quote_id("c"), "Field Guide", &offsets, 12);
    let on = |text: &str| json!({"kind": "text", "text": text, "anchor": passage(text)});
    old.note("epub", "1", "On the quote", on("Passage 18."), 20);
    old.note("epub", "2", "A café note\nSecond line", on("Passage 19."), 21);
    for (format, digit) in [("epub", "3"), ("pdf", "4"), ("cbz", "5")] {
        old.note(format, digit, &format!("On a {format}"), json!({"kind": "page", "page": 2}), 7);
    }
    drop(old);

    for _ in 0..2 {
        let opened = core(root);
        let found = items(&opened, &books.epub, "highlights");
        assert_eq!(found.len(), 3, "{found:?}");
        let by_id = |id: &str| found.iter().find(|item| item["id"] == id).unwrap();
        let plain = by_id(&quote_id("a"));
        assert_eq!((&plain["updatedAt"], &plain["value"]["note"]), (&json!(10), &json!("")));
        assert_eq!(plain["value"]["locator"], passage("Passage 17.")["locator"]);
        assert_eq!(plain["value"]["color"], "paper");
        // The note on the same words is the quote's.
        let noted = by_id(&quote_id("b"));
        assert_eq!((&noted["updatedAt"], &noted["value"]["note"]), (&json!(20), &json!("On the quote")));
        assert_eq!(by_id(&"2".repeat(32))["value"]["note"], "A café note\nSecond line");

        let guide = items(&opened, &books.pdf, "highlights");
        assert_eq!(guide.len(), 1);
        let locator = &guide[0]["value"]["locator"];
        assert_eq!(
            (&locator["href"], &locator["text"]["highlight"]),
            (&json!("publication.pdf"), &json!("Field Guide"))
        );
        assert_eq!(locator["locations"]["position"], 1);
        assert_eq!(
            locator["locations"]["textOffsets"]["last"], offsets["last"],
            "the reader makes the boxes from these"
        );

        for ((format, digit), id) in
            [("epub", "3"), ("pdf", "4"), ("cbz", "5")].into_iter().zip([&books.epub, &books.pdf, &books.comic])
        {
            let found = items(&opened, id, "marks");
            assert_eq!(found.len(), 1, "{found:?}");
            assert_eq!((&found[0]["id"], &found[0]["updatedAt"]), (&json!(digit.repeat(32)), &json!(7)));
            let value = &found[0]["value"];
            assert_eq!((&value["kind"], &value["createdAt"]), (&json!("pageNote"), &json!(5)));
            assert_eq!(value["note"], format!("On a {format}"));
            assert_eq!(value["locator"]["locations"]["position"], 2);
        }
    }

    // Removing one lasts, though the row it came from is still in the database.
    let opened = core(root);
    let path = format!("/api/books/{}/highlights/{}", books.epub, quote_id("a"));
    assert_eq!(call(&opened, "PUT", &path, json!({"deleted": true, "updatedAt": 30})).0, 200);
    drop(opened);
    assert_eq!(items(&core(root), &books.epub, "highlights").len(), 2);
}

#[test]
fn a_quote_made_of_a_highlight_isnt_kept_twice() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let first = core(root);
    let books = add_books(&first, root);
    let locator = passage("Selected passage")["locator"].clone();
    first.store.put_highlight(&books.epub, "plain", 1, json!({"locator": locator, "note": ""})).unwrap();
    drop(first);
    // sha256("plain")
    let copy = "legacy-a116c9ed46d6207734a43317d30fd88f52ac8634c37d904bbf4e41d865f90475";
    Old::open(root).quote("epub", copy, "Selected passage", &passage("Selected passage"), 1);
    let found = items(&core(root), &books.epub, "highlights");
    assert_eq!(found.iter().map(|item| item["id"].as_str().unwrap()).collect::<Vec<_>>(), ["plain"]);
}

#[test]
fn an_older_backup_brings_its_quotes_and_notes_back_as_highlights() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let first = core(root);
    let books = add_books(&first, root);
    let old = Old::open(root);
    old.quote("epub", &quote_id("a"), "Passage 17.", &passage("Passage 17."), 10);
    old.note("epub", "2", "Kept", json!({"kind": "text", "text": "Passage 19.", "anchor": passage("Passage 19.")}), 21);
    let backup = root.join("backup.zip");
    first.store.export_backup(File::create(&backup).unwrap()).unwrap();

    let other = tempfile::tempdir().unwrap();
    let restored = core(other.path());
    restored.store.import_backup(&backup).unwrap();
    assert_eq!(items(&restored, &books.epub, "highlights").len(), 2);
    let path = format!("/api/books/{}/highlights/{}", books.epub, quote_id("a"));
    assert_eq!(call(&restored, "PUT", &path, json!({"deleted": true, "updatedAt": 30})).0, 200);
    restored.store.import_backup(&backup).unwrap();
    let left = items(&restored, &books.epub, "highlights");
    assert_eq!(left.len(), 1, "one that was removed since stays removed");
    assert_eq!(left[0]["value"]["note"], "Kept");
}

#[test]
fn every_books_notes_are_listed_together() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let core = core(root);
    let books = add_books(&core, root);
    let highlight = |id: &str, note: &str| json!({"id": id, "locator": passage("Passage 1.")["locator"], "note": note, "color": "sage", "updatedAt": 10});
    let put = |path: String, body: Value| assert_eq!(call(&core, "PUT", &path, body).0, 200);
    put(format!("/api/books/{}/highlights/one", books.epub), highlight("one", "A note"));
    put(format!("/api/books/{}/highlights/gone", books.epub), highlight("gone", ""));
    put(format!("/api/books/{}/highlights/gone", books.epub), json!({"deleted": true, "updatedAt": 11}));
    let page = |kind: &str| {
        json!({"kind": kind, "note": "Look at this", "createdAt": 5, "updatedAt": 10,
            "locator": {"href": "page-2", "type": "image/jpeg", "locations": {"position": 2}}})
    };
    put(format!("/api/books/{}/marks/note", books.comic), page("pageNote"));
    put(format!("/api/books/{}/marks/mark", books.comic), page("bookmark"));

    let (status, all) = call(&core, "GET", "/api/notes", Value::Null);
    assert_eq!(status, 200);
    let listed = all["books"].as_array().unwrap();
    assert_eq!(listed.len(), 2, "{all}");
    let of = |id: &str| listed.iter().find(|book| book["id"] == id).unwrap();
    let (text, comic) = (of(&books.epub), of(&books.comic));
    assert_eq!(text["highlights"].as_array().unwrap().len(), 1);
    assert_eq!(text["highlights"][0]["value"]["note"], "A note");
    assert!(!text["contents"].as_array().unwrap().is_empty() && text["pageCount"].as_u64().unwrap() > 0);
    assert_eq!(comic["marks"].as_array().unwrap().len(), 1, "bookmarks aren't notes");
    assert_eq!((&text["synced"], &comic["synced"]), (&json!(false), &json!(false)));
}

#[test]
fn a_highlight_and_a_page_note_keep_a_style_and_tags() {
    let temp = tempfile::tempdir().unwrap();
    let opened = core(temp.path());
    let books = add_books(&opened, temp.path());
    let put = |path: String, fields: Value| {
        let mut body = json!({"locator": passage("Passage 17.")["locator"]});
        body.as_object_mut().unwrap().extend(fields.as_object().unwrap().clone());
        let (status, item) = call(&opened, "PUT", &path, body);
        (status, item["value"].clone())
    };
    let quote = |fields| put(format!("/api/books/{}/highlights/a", books.epub), fields);
    let (status, value) = quote(json!({"updatedAt": 1, "style": "underline", "tags": ["Éire", "to read"]}));
    assert_eq!((status, &value["style"], &value["tags"]), (200, &json!("underline"), &json!(["Éire", "to read"])));
    // As from a client that knows neither.
    assert_eq!(quote(json!({"updatedAt": 2})).1, value);
    let (_, value) = quote(json!({"updatedAt": 3, "style": "highlight", "tags": []}));
    assert_eq!((&value["style"], &value["tags"]), (&json!("highlight"), &json!([])));
    for wrong in [json!([""]), json!([" a"]), json!(["a,b"]), json!(["a", "A"]), json!(["é".repeat(41)])] {
        assert_eq!(quote(json!({"updatedAt": 4, "tags": wrong})).0, 400);
    }

    let note = |fields| put(format!("/api/books/{}/marks/n", books.epub), fields);
    let (_, value) = note(json!({"updatedAt": 1, "kind": "pageNote", "note": "Here", "tags": ["x"]}));
    assert_eq!(value["tags"], json!(["x"]));
    assert_eq!(note(json!({"updatedAt": 2, "kind": "pageNote", "note": "There"})).1["tags"], json!(["x"]));
}
