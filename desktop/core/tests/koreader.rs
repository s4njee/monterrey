//! A KOReader sync server for the books on this computer (backlog B12.2).
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::{fs, thread};

use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

type Places = Arc<Mutex<HashMap<String, Value>>>;

/// A sync server that knows "reader", whose password is "secret".
fn sync_server(places: Places) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let mut reader = BufReader::new(stream);
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            let mut headers = HashMap::new();
            loop {
                let mut header = String::new();
                reader.read_line(&mut header).unwrap();
                let Some((name, value)) = header.trim().split_once(": ") else { break };
                headers.insert(name.to_lowercase(), value.to_string());
            }
            let length = headers.get("content-length").map_or(0, |n| n.parse().unwrap());
            let mut body = Vec::new();
            reader.by_ref().take(length).read_to_end(&mut body).unwrap();
            let signed_in = headers.get("x-auth-user").is_some_and(|u| u == "reader")
                && headers.get("x-auth-key").is_some_and(|k| k == "5ebe2294ecd0e0f08eab7690d2a6ee69");
            let path = line.split(' ').nth(1).unwrap();
            let (status, answer) = if !signed_in {
                ("401 Unauthorized", json!({"code": 2001, "message": "Unauthorized"}))
            } else if line.starts_with("PUT /syncs/progress") {
                let mut place: Value = serde_json::from_slice(&body).unwrap();
                place["timestamp"] = json!(1_800_000_000);
                let document = place["document"].as_str().unwrap().to_string();
                places.lock().unwrap().insert(document, place);
                ("200 OK", json!({}))
            } else if let Some(document) = path.strip_prefix("/syncs/progress/") {
                ("200 OK", places.lock().unwrap().get(document).cloned().unwrap_or(json!({})))
            } else {
                ("200 OK", json!({"authorized": "OK"}))
            };
            let answer = answer.to_string();
            let mut stream = reader.into_inner();
            write!(
                stream,
                "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{answer}",
                answer.len()
            )
            .unwrap();
        }
    });
    address
}

fn core(root: &Path) -> Core {
    Core::new(Store::open(root.join("data"), root.join("cache")))
}

fn call(core: &Core, method: &str, path: &str, value: Value) -> (u16, Value) {
    let response = core.handle(&Request { method, path, query: "", body: &serde_json::to_vec(&value).unwrap() });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

#[test]
fn places_go_to_a_sync_server_and_come_back() {
    let root = tempfile::tempdir().unwrap();
    let core = core(root.path());
    let add = |name: &str, bytes: &[u8]| {
        let path = root.path().join(name);
        fs::write(&path, bytes).unwrap();
        core.store.add_file(&path, None).unwrap()
    };
    let epub = add("book.epub", include_bytes!("fixtures/epub3.epub"));
    let pdf = add("guide.pdf", include_bytes!("fixtures/field-guide.pdf"));
    let of = |id: &str| format!("/api/books/{id}/koreader");
    assert_eq!(call(&core, "GET", &of(&epub), Value::Null), (200, json!({"place": null})), "no sync server yet");

    let places = Places::default();
    let url = sync_server(places.clone());
    let account = "/api/local/koreader";
    let (status, said) = call(&core, "PUT", account, json!({"url": url, "user": "reader", "password": "wrong"}));
    assert_eq!(status, 403, "{said}");
    assert_eq!(call(&core, "GET", account, Value::Null).1, json!({"account": null}));
    let (status, said) = call(&core, "PUT", account, json!({"url": url, "user": "reader", "password": "secret"}));
    assert_eq!((status, &said["account"]["user"]), (200, &json!("reader")), "{said}");

    let (status, empty) = call(&core, "GET", &of(&epub), Value::Null);
    assert_eq!((status, &empty["place"]), (200, &Value::Null));
    assert_eq!(empty["server"], json!(url.trim_start_matches("http://")));
    assert_eq!(call(&core, "POST", &of(&epub), Value::Null).0, 409, "nothing read yet");

    // This computer's place, as KOReader reads it.
    let href = |n: usize| {
        let (_, manifest) = call(&core, "GET", &format!("/api/books/{epub}/pub/manifest.json"), Value::Null);
        manifest["readingOrder"][n]["href"].as_str().unwrap().to_string()
    };
    let locator =
        json!({"href": href(1), "type": "application/xhtml+xml", "locations": {"progression": 0, "position": 2}});
    let saved = json!({"locator": locator, "totalProgression": 0.4});
    assert_eq!(call(&core, "PUT", &format!("/api/books/{epub}/progress"), saved).0, 200);
    let (status, sent) = call(&core, "POST", &of(&epub), Value::Null);
    assert_eq!(status, 200, "{sent}");
    assert_eq!(sent["place"]["locator"]["href"], json!(href(1)));
    let (document, place) = places.lock().unwrap().drain().next().unwrap();
    assert!(place["progress"].as_str().unwrap().starts_with("/body/DocFragment[2]/body/"), "{place}");
    assert_eq!(place["percentage"], json!(0.4));

    // KOReader's place, which doesn't move this computer's.
    let theirs = json!({"document": document, "progress": "/body/DocFragment[3]/body.0", "percentage": 0.8, "device": "Kobo", "timestamp": 1_800_000_100});
    places.lock().unwrap().insert(document, theirs);
    let (_, found) = call(&core, "GET", &of(&epub), Value::Null);
    assert_eq!(found["place"]["device"], "Kobo");
    assert_eq!(found["place"]["updatedAt"], json!(1_800_000_100_000_i64));
    assert_eq!(found["place"]["locator"]["href"], json!(href(2)));
    let (_, still) = call(&core, "GET", &format!("/api/books/{epub}/progress"), Value::Null);
    assert_eq!(still["totalProgression"], json!(0.4));

    // Pages of a PDF are numbers.
    let locator = json!({"href": "publication.pdf", "type": "application/pdf", "locations": {"position": 2}});
    call(&core, "PUT", &format!("/api/books/{pdf}/progress"), json!({"locator": locator, "totalProgression": 0.5}));
    let (_, sent) = call(&core, "POST", &of(&pdf), Value::Null);
    assert_eq!(sent["place"]["locator"]["locations"]["position"], 2, "{sent}");

    let state = fs::read_to_string(root.path().join("data/state.json")).unwrap();
    assert!(!state.contains("5ebe2294") && !state.contains("secret"), "the password isn't in the library's files");
    assert_eq!(call(&core, "DELETE", account, Value::Null).1, json!({"account": null}));
    assert_eq!(call(&core, "GET", &of(&epub), Value::Null).1, json!({"place": null}));
}
