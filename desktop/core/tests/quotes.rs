use std::{fs, fs::File, path::Path};

use monterrey_core::{Core, Request, Store};
use rusqlite::Connection;
use serde_json::{Value, json};

fn core(root: &Path) -> Core {
    Core::new(Store::open(root.join("data"), root.join("cache")))
}

fn call(core: &Core, method: &str, path: &str, value: Value) -> (u16, Value) {
    let response = core.handle(&Request { method, path, query: "", body: &serde_json::to_vec(&value).unwrap() });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

#[test]
fn sqlite_quotes_follow_books_through_rename_link_restart_and_backup() {
    let root = tempfile::tempdir().unwrap();
    let initial = core(root.path());
    let epub = root.path().join("original.epub");
    let pdf = root.path().join("guide.pdf");
    let comic = root.path().join("nested.cbz");
    fs::write(&epub, include_bytes!("fixtures/typography.epub")).unwrap();
    fs::write(&pdf, include_bytes!("fixtures/field-guide.pdf")).unwrap();
    fs::write(&comic, include_bytes!("fixtures/nested.cbz")).unwrap();
    let article = initial.store.add_file(&epub, None).unwrap();
    let guide = initial.store.add_file(&pdf, None).unwrap();
    let art = initial.store.add_file(&comic, None).unwrap();
    let db = Connection::open(root.path().join("data/quotes.sqlite3")).unwrap();
    assert_eq!(db.query_row("SELECT COUNT(*) FROM books", [], |row| row.get::<_, u32>(0)).unwrap(), 3);
    let quote_path = |id: &str| format!("/api/local/books/{id}/quotes");
    let quote = json!({"text":"Passage 17.", "anchor":{"format":"epub","locator":{
        "href":"OEBPS/mixed.xhtml","type":"application/xhtml+xml","locations":{"position":17},"text":{"highlight":"Passage 17."}
    }}});
    let guide_quote = json!({"text":"Field Guide", "anchor":{"format":"pdf","page":1,"first":{"item":0,"offset":8},"last":{"item":0,"offset":19}}});
    let (status, page_quote) = call(&initial, "POST", &quote_path(&guide), guide_quote);
    assert_eq!(status, 200);
    assert_eq!(page_quote["anchor"]["page"], 1);
    assert_eq!(call(&initial, "POST", &quote_path(&art), quote.clone()).0, 400);
    let (_, old) = call(&initial, "GET", &quote_path(&article), Value::Null);
    assert_eq!(old, json!([]));
    let (status, first) = call(&initial, "POST", &quote_path(&article), quote.clone());
    assert_eq!(status, 200, "{first}");
    assert_eq!(call(&initial, "POST", &quote_path(&article), quote).1, first);
    assert_eq!(
        db.query_row("SELECT COUNT(*) FROM quotes JOIN books ON quotes.book_key = books.key", [], |row| row
            .get::<_, u32>(0))
            .unwrap(),
        2
    );
    assert_eq!(call(&initial, "GET", &quote_path(&article), Value::Null).1, json!([first]));
    initial.store.link_server_id(&article, "linked-book").unwrap();
    let renamed = root.path().join("moved.epub");
    fs::rename(epub, &renamed).unwrap();
    assert_eq!(initial.store.add_file(&renamed, None).unwrap(), article);
    drop(initial);
    let restarted = core(root.path());
    assert_eq!(call(&restarted, "GET", &quote_path("linked-book"), Value::Null).1, json!([first]));
    let backup = root.path().join("backup.zip");
    restarted.store.export_backup(File::create(&backup).unwrap()).unwrap();
    let fresh = tempfile::tempdir().unwrap();
    let restored = core(fresh.path());
    restored.store.import_backup(&backup).unwrap();
    assert_eq!(call(&restored, "GET", &quote_path("linked-book"), Value::Null).1, json!([first]));
    assert_eq!(call(&restored, "GET", &quote_path(&guide), Value::Null).1, json!([page_quote]));
    let row = first["id"].as_str().unwrap();
    let delete_path = format!("{}/{row}", quote_path("linked-book"));
    assert_eq!(call(&restored, "DELETE", &delete_path, Value::Null).0, 204);
    restored.store.import_backup(&backup).unwrap();
    assert_eq!(call(&restored, "GET", &quote_path("linked-book"), Value::Null).1, json!([]));
}

#[test]
fn existing_plain_highlights_become_quotes_without_losing_legacy_notes_or_resurrecting_deleted_quotes() {
    let root = tempfile::tempdir().unwrap();
    let core = core(root.path());
    let epub = root.path().join("book.epub");
    fs::write(&epub, include_bytes!("fixtures/typography.epub")).unwrap();
    let id = core.store.add_file(&epub, None).unwrap();
    let locator =
        json!({"href":"OEBPS/mixed.xhtml","type":"application/xhtml+xml","text":{"highlight":"Selected passage"}});
    core.store.put_highlight(&id, "plain", 1, json!({"locator":locator,"note":""})).unwrap();
    core.store.put_highlight(&id, "note", 2, json!({"locator":locator,"note":"Preserve this note"})).unwrap();
    let path = format!("/api/local/books/{id}/quotes");
    let (_, listed) = call(&core, "GET", &path, Value::Null);
    assert_eq!(listed.as_array().unwrap().len(), 1);
    assert_eq!(listed[0]["text"], "Selected passage");
    assert!(core.store.highlights(&id).iter().any(|item| item.value["note"] == "Preserve this note"));
    assert_eq!(call(&core, "DELETE", &format!("{path}/{}", listed[0]["id"].as_str().unwrap()), Value::Null).0, 204);
    assert_eq!(call(&core, "GET", &path, Value::Null).1, json!([]));
}

#[test]
fn a_pdf_highlight_is_saved_for_syncing_and_stays_out_of_the_local_quotes() {
    let root = tempfile::tempdir().unwrap();
    let core = core(root.path());
    let pdf = root.path().join("book.pdf");
    fs::write(&pdf, include_bytes!("fixtures/field-guide.pdf")).unwrap();
    let id = core.store.add_file(&pdf, None).unwrap();
    let locator = json!({"href":"publication.pdf","type":"application/pdf",
        "locations":{"position":1,"rects":[[0.1,0.2,0.5,0.22]]},"text":{"highlight":"a line"}});
    let path = format!("/api/books/{id}/highlights");
    let body = json!({"locator":locator,"note":"A note","color":"sage","updatedAt":10});
    assert_eq!(call(&core, "PUT", &format!("{path}/pdf-1"), body).0, 200);
    let (_, listed) = call(&core, "GET", &path, Value::Null);
    assert_eq!(listed[0]["value"]["locator"], locator);
    assert_eq!(listed[0]["value"]["note"], "A note");
    assert_eq!(call(&core, "GET", &format!("/api/local/books/{id}/quotes"), Value::Null).1, json!([]));
}
