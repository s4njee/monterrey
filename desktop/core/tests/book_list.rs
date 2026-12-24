//! A saved filter as a library of its own, and the library as a list (B17.10).
use std::fs;

use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

fn call(core: &Core, method: &str, url: &str, body: Value) -> (u16, Value) {
    let (path, query) = url.split_once('?').unwrap_or((url, ""));
    let body = serde_json::to_vec(&body).unwrap();
    let response = core.handle(&Request { method, path, query, body: &body });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

#[test]
fn a_saved_filter_is_a_library_and_lists_become_csv() {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    for (name, title) in [("a.txt", "=SUM(A1)"), ("b.txt", "Tides"), ("c.txt", "Tidal pools")] {
        fs::write(dir.path().join(name), format!("Words of {name}.")).unwrap();
        let id = core.store.add_file(&dir.path().join(name), None).unwrap();
        let tags = if title.starts_with('T') { json!(["sea", "north"]) } else { json!([]) };
        let edit = json!({"metadata": {"title": title, "authors": ["Ann", "Bo"], "series": "", "seriesIndex": null, "tags": tags}});
        let (status, answer) = call(&core, "PUT", &format!("/api/local/books/{id}/metadata"), edit);
        assert!(status < 300, "{answer}");
        call(&core, "PUT", &format!("/api/books/{id}/collection"), json!({"name": "Shelf", "updatedAt": 5}));
        if title == "Tides" {
            call(&core, "PUT", &format!("/api/books/{id}/state"), json!({"status": "finished"}));
        }
    }
    let save = |id: &str, value: Value| {
        let at = value["at"].as_i64().unwrap_or(10);
        let (status, answer) = call(
            &core,
            "PUT",
            &format!("/api/me/items/filter/{id}"),
            json!({"updatedAt": at, "deleted": value["deleted"], "value": value}),
        );
        assert!(status < 300, "{answer}");
    };
    let filter = |name: &str, query: &str| json!({"name": name, "query": query, "series": false, "pinned": false});
    save("sea", filter("Sea", "tag=sea&sort=title"));
    save("done", filter("Done", "folder=filter%3Asea&status=finished"));
    save("ring", filter("Ring", "folder=filter%3Aring"));
    let titles = |url: &str| -> Vec<String> {
        let (status, list) = call(&core, "GET", url, Value::Null);
        assert_eq!(status, 200, "{list}");
        list["items"].as_array().unwrap().iter().map(|b| b["title"].as_str().unwrap().into()).collect()
    };
    assert_eq!(titles("/api/books?sort=title&folder=filter%3Asea"), ["Tidal pools", "Tides"]);
    assert_eq!(titles("/api/books?folder=filter%3Asea&q=pools"), ["Tidal pools"]);
    // A filter saved within another keeps to both.
    assert_eq!(titles("/api/books?folder=filter%3Adone"), ["Tides"]);
    let (_, home) = call(&core, "GET", "/api/home?folder=filter%3Asea", Value::Null);
    assert_eq!((&home["total"], &home["counts"]["finished"]), (&json!(2), &json!(1)));
    let (_, shelves) = call(&core, "GET", "/api/collections?folder=filter%3Asea", Value::Null);
    assert_eq!(shelves[0]["books"], 2);
    for gone in ["ring", "never"] {
        assert_eq!(call(&core, "GET", &format!("/api/books?folder=filter%3A{gone}"), Value::Null).0, 404);
    }
    save("sea", json!({"deleted": true, "at": 20}));
    assert_eq!(call(&core, "GET", "/api/books?folder=filter%3Asea", Value::Null).0, 404);

    let csv = String::from_utf8(core.list_csv("sort=title&tag=sea").unwrap()).unwrap();
    let mut rows = csv::Reader::from_reader(csv.as_bytes());
    let headers = rows.headers().unwrap().clone();
    let rows: Vec<csv::StringRecord> = rows.records().map(Result::unwrap).collect();
    let field = |row: usize, name: &str| rows[row][headers.iter().position(|h| h == name).unwrap()].to_owned();
    assert_eq!(rows.len(), 2);
    assert_eq!((field(1, "title"), field(1, "authors")), ("Tides".into(), "Ann; Bo".into()));
    assert_eq!(
        (field(1, "status"), field(1, "tags"), field(1, "collections")),
        ("finished".into(), "north; sea".into(), "Shelf".into())
    );
    assert!(field(1, "file").ends_with("b.txt"));
    // A spreadsheet must not run a title.
    let all = String::from_utf8(core.list_csv("sort=title").unwrap()).unwrap();
    assert!(all.contains("'=SUM(A1)"), "{all}");
    let json: Value = serde_json::from_slice(&core.list_json("sort=title&tag=sea").unwrap()).unwrap();
    assert_eq!(
        (&json[1]["title"], &json[1]["authors"][1], &json[1]["read"]),
        (&json!("Tides"), &json!("Bo"), &json!(0.0))
    );
    assert!(core.list_csv("status=nonsense").is_err());
}
