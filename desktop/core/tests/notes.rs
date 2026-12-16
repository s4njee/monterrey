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
fn notes_migrate_the_quotes_database_and_preserve_books_edits_and_deletions() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let initial = core(root);
    let book = root.join("book.epub");
    let pdf = root.join("guide.pdf");
    let comic = root.join("comic.cbz");
    fs::write(&book, include_bytes!("fixtures/typography.epub")).unwrap();
    fs::write(&pdf, include_bytes!("fixtures/field-guide.pdf")).unwrap();
    fs::write(&comic, include_bytes!("fixtures/nested.cbz")).unwrap();
    let epub_id = initial.store.add_file(&book, None).unwrap();
    let pdf_id = initial.store.add_file(&pdf, None).unwrap();
    let comic_id = initial.store.add_file(&comic, None).unwrap();
    let notes = |id: &str| format!("/api/local/books/{id}/notes");
    let quote_path = format!("/api/local/books/{epub_id}/quotes");
    let locator = json!({"href":"OEBPS/mixed.xhtml","type":"application/xhtml+xml","locations":{"position":1},"text":{"highlight":"Passage 1."}});
    let anchor = json!({"format":"epub","locator":locator});
    assert_eq!(call(&initial, "POST", &quote_path, json!({"text":"Passage 1.","anchor":anchor})).0, 200);
    drop(initial);
    let db = Connection::open(root.join("data/quotes.sqlite3")).unwrap();
    db.execute_batch("DROP TABLE notes; PRAGMA user_version=1;").unwrap();
    drop(db);

    let live = core(root);
    assert_eq!(call(&live, "GET", &quote_path, Value::Null).1.as_array().unwrap().len(), 1);
    let annotated = json!({"kind":"text","text":"Passage 1.","anchor":anchor});
    assert_eq!(call(&live, "POST", &notes(&epub_id), json!({"body":"   ","target":annotated})).0, 400);
    assert_eq!(call(&live, "POST", &notes(&comic_id), json!({"body":"wrong book","target":annotated})).0, 400);
    let (status, first) =
        call(&live, "POST", &notes(&epub_id), json!({"body":"A café note\nSecond line","target":annotated}));
    assert_eq!(status, 200, "{first}");
    assert_eq!(first["target"]["text"], "Passage 1.");
    let (status, second) =
        call(&live, "POST", &notes(&pdf_id), json!({"body":"On the PDF cover","target":{"kind":"page","page":1}}));
    assert_eq!(status, 200, "{second}");
    assert_eq!(
        call(
            &live,
            "POST",
            &notes(&comic_id),
            json!({"body":"Page out of range","target":{"kind":"page","page":9999}})
        )
        .0,
        400
    );
    let (status, third) = call(
        &live,
        "POST",
        &notes(&comic_id),
        json!({"body":"Notes work without OCR","target":{"kind":"page","page":1}}),
    );
    assert_eq!(status, 200, "{third}");
    let note_path = |book: &str, id: &Value| format!("{}/{}", notes(book), id.as_str().unwrap());
    assert_eq!(
        call(&live, "PUT", &note_path(&pdf_id, &first["id"]), json!({"body":"Accessing the wrong book"})).0,
        404
    );
    let snapshot = root.join("notes-backup.zip");
    live.store.export_backup(File::create(&snapshot).unwrap()).unwrap();
    let (status, edited) = call(&live, "PUT", &note_path(&epub_id, &first["id"]), json!({"body":"Edited note"}));
    assert_eq!(status, 200);
    assert_eq!(edited["target"], first["target"]);
    assert_eq!(call(&live, "DELETE", &note_path(&pdf_id, &second["id"]), Value::Null).0, 204);
    live.store.import_backup(&snapshot).unwrap();
    drop(live);

    let restarted = core(root);
    assert_eq!(call(&restarted, "GET", &notes(&epub_id), Value::Null).1, json!([edited]));
    assert_eq!(call(&restarted, "GET", &notes(&pdf_id), Value::Null).1, json!([]));
    assert_eq!(call(&restarted, "GET", &notes(&comic_id), Value::Null).1, json!([third]));
    let other = tempfile::tempdir().unwrap();
    let restored = core(other.path());
    restored.store.import_backup(&snapshot).unwrap();
    assert_eq!(call(&restored, "GET", &notes(&epub_id), Value::Null).1, json!([first]));
    assert_eq!(call(&restored, "GET", &notes(&pdf_id), Value::Null).1, json!([second]));
    assert_eq!(call(&restored, "GET", &notes(&comic_id), Value::Null).1, json!([third]));
}
