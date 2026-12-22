use std::{fs, path::Path};

use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

fn core(root: &Path) -> Core {
    Core::new(Store::open(root.join("data"), root.join("cache")))
}

fn call(core: &Core, method: &str, path: &str, value: Value) -> (u16, Value) {
    let response = core.handle(&Request { method, path, query: "", body: &serde_json::to_vec(&value).unwrap() });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

#[test]
fn kept_words_stay_with_their_book_through_restart_and_backup() {
    let root = tempfile::tempdir().unwrap();
    let first = core(root.path());
    let epub = root.path().join("original.epub");
    fs::write(&epub, include_bytes!("fixtures/typography.epub")).unwrap();
    let book = first.store.add_file(&epub, None).unwrap();
    let path = format!("/api/books/{book}/words/6bf0ef3b4a94bf2f");
    let word = |card: u8, at: i64| {
        json!({"word": "lamp", "meaning": "a light", "sentence": "The lamp burned.", "language": "en",
            "box": card, "due": 5, "createdAt": 5, "updatedAt": at})
    };
    assert_eq!(call(&first, "PUT", &path, word(0, 10)).0, 200);
    assert_eq!(call(&first, "PUT", &path, word(2, 20)).0, 200);
    // An older change, an invalid card, and a book that isn't here.
    assert_eq!(call(&first, "PUT", &path, word(1, 15)).0, 200);
    assert_eq!(call(&first, "PUT", &path, word(7, 30)).0, 400);
    assert_eq!(call(&first, "PUT", &path, json!({"word": " ", "updatedAt": 30})).0, 400);
    assert_eq!(call(&first, "PUT", "/api/books/none/words/a", word(0, 10)).0, 404);
    drop(first);

    let second = core(root.path());
    let (_, list) = call(&second, "GET", "/api/words", Value::Null);
    let kept = &list["words"][0];
    assert_eq!((&kept["bookId"], &kept["id"]), (&json!(book), &json!("6bf0ef3b4a94bf2f")));
    assert_eq!((&kept["value"]["word"], &kept["value"]["box"]), (&json!("lamp"), &json!(2)));
    assert!(!kept["bookTitle"].as_str().unwrap().is_empty());

    let backup = root.path().join("backup.zip");
    second.store.export_backup(fs::File::create(&backup).unwrap()).unwrap();
    let other = tempfile::tempdir().unwrap();
    let restored = core(other.path());
    restored.store.import_backup(&backup).unwrap();
    assert_eq!(call(&restored, "GET", "/api/words", Value::Null).1, list);

    assert_eq!(call(&second, "PUT", &path, json!({"deleted": true, "updatedAt": 40})).0, 200);
    assert_eq!(call(&second, "GET", "/api/words", Value::Null).1, json!({"words": []}));
    // Restoring the older backup doesn't bring it back.
    second.store.import_backup(&backup).unwrap();
    assert_eq!(call(&second, "GET", "/api/words", Value::Null).1, json!({"words": []}));
}

#[test]
fn dictionaries_answer_the_same_requests_as_the_server() {
    let root = tempfile::tempdir().unwrap();
    let core = core(root.path());
    assert_eq!(call(&core, "GET", "/api/dictionaries", Value::Null).1, json!({"dictionaries": []}));
    assert_eq!(call(&core, "GET", "/api/dictionaries/lookup", Value::Null).0, 400);
    assert_eq!(call(&core, "DELETE", "/api/local/dictionaries/0123456789abcdef", Value::Null).0, 404);
}
