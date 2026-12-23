//! A server restored from a backup numbers its changes from an earlier point. The desktop
//! reads everything again, sends what the backup didn't have, and lets what the backup
//! brought back stay.

use monterrey_core::{Core, MemorySecrets, Secrets, Store};
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

#[derive(Default)]
struct Feed {
    history: String,
    changes: Vec<Value>,
    asked: Vec<i64>,
    sent: Vec<String>,
}

fn serve(feed: Arc<Mutex<Feed>>) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    std::thread::spawn(move || {
        for socket in listener.incoming() {
            let Ok(mut socket) = socket else { return };
            let mut input = BufReader::new(socket.try_clone().unwrap());
            let mut line = String::new();
            let _ = input.read_line(&mut line);
            let mut length = 0;
            loop {
                let mut header = String::new();
                if input.read_line(&mut header).unwrap_or(0) == 0 || header == "\r\n" {
                    break;
                }
                if let Some(n) = header.to_lowercase().strip_prefix("content-length:") {
                    length = n.trim().parse().unwrap();
                }
            }
            let mut body = vec![0; length];
            let _ = input.read_exact(&mut body);
            let mut words = line.split_whitespace();
            let (method, target) = (words.next().unwrap_or(""), words.next().unwrap_or(""));
            let (path, query) = target.split_once('?').unwrap_or((target, ""));
            let mut feed = feed.lock().unwrap();
            let answer = match (method, path) {
                ("GET", "/api/sync") => {
                    let since = query.split('&').find_map(|q| q.strip_prefix("since=")).unwrap().parse().unwrap();
                    feed.asked.push(since);
                    let found: Vec<_> =
                        feed.changes.iter().filter(|c| c["seq"].as_i64() > Some(since)).cloned().collect();
                    let latest = feed.changes.last().map_or(0, |c| c["seq"].as_i64().unwrap());
                    let next = found.last().map_or(since.min(latest), |c| c["seq"].as_i64().unwrap());
                    json!({"changes": found, "nextCursor": next, "hasMore": false, "history": feed.history})
                }
                ("GET", "/api/books") => json!({"items": [{"id": "a", "format": "epub", "title": "A"},
                    {"id": "b", "format": "epub", "title": "B"}], "total": 2, "nextCursor": ""}),
                ("GET", "/api/libraries" | "/api/me/items" | "/api/me/sessions" | "/api/lists") => json!([]),
                ("GET", "/api/series") => json!({"items": [], "total": 0, "nextCursor": ""}),
                ("PUT", _) => {
                    let at = serde_json::from_slice::<Value>(&body).unwrap()["updatedAt"].clone();
                    feed.sent.push(format!("{} {at}", path.trim_start_matches("/api/books/")));
                    json!({})
                }
                _ => json!({}),
            };
            let answer = answer.to_string();
            let _ = write!(
                socket,
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{answer}",
                answer.len()
            );
        }
    });
    address
}

fn change(seq: i64, kind: &str, book: &str, id: &str, at: i64, value: Value) -> Value {
    json!({"seq": seq, "kind": kind, "bookId": book, "id": id, "updatedAt": at, "value": value})
}

fn place(page: i64, at: i64) -> Value {
    json!({"locator": {"href": "c.xhtml", "type": "application/xhtml+xml", "locations": {"position": page}},
        "totalProgression": page as f64 / 100.0, "progressUpdatedAt": at, "status": "reading", "statusUpdatedAt": 10,
        "openedUpdatedAt": 0})
}

fn restored(history: &str, caught_up: bool) {
    let feed = Arc::new(Mutex::new(Feed {
        history: "one".into(),
        changes: vec![
            change(41, "book", "a", "", 20, place(20, 20)),
            change(42, "book", "b", "", 50, place(50, 50)),
            change(43, "highlight", "a", "since", 60, json!({"note": "since"})),
            change(44, "highlight", "a", "removed", 61, json!({"deleted": true})),
            change(45, "collection", "a", "Sea", 62, json!({"deleted": true})),
        ],
        ..Feed::default()
    }));
    let address = serve(feed.clone());
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir(&data).unwrap();
    let account = json!({"url": address, "name": "Fixture", "username": "fixture", "userId": 1, "deviceId": 2,
        "deviceName": "desktop"});
    std::fs::write(data.join("server.json"), json!({"schemaVersion": 1, "account": account}).to_string()).unwrap();
    let secrets = MemorySecrets::default();
    secrets.set(&format!("fixture@{address}"), "synthetic-credential").unwrap();
    let core = Core::with_secrets(Store::open(data.clone(), dir.path().join("cache")), Box::new(secrets));
    core.sync_now(true).unwrap();
    assert_eq!(feed.lock().unwrap().asked, [0]);

    {
        let mut feed = feed.lock().unwrap();
        feed.history = history.into();
        feed.changes = vec![
            change(10, "highlight", "a", "removed", 16, json!({"note": "back"})),
            change(11, "collection", "a", "Sea", 17, json!({"deleted": false})),
            change(12, "book", "b", "", 12, place(12, 12)),
            change(if caught_up { 90 } else { 13 }, "book", "a", "", 70, place(70, 70)),
        ];
        (feed.asked, feed.sent) = (Vec::new(), Vec::new());
    }
    core.sync_now(true).unwrap();
    assert_eq!(feed.lock().unwrap().asked, [45, 0]);
    let at = |book: &str| core.store.state(book).progress.unwrap().progress_updated_at;
    assert_eq!((at("a"), at("b")), (70, 50), "another device's place, and the newer one kept here");
    let notes: Vec<_> = core.store.highlights("a").iter().map(|h| h.value["note"].clone()).collect();
    assert_eq!(notes, ["back", "since"]);
    assert!(core.store.collections()["Sea"].contains_key("a"));

    core.sync_now(true).unwrap();
    let feed = feed.lock().unwrap();
    assert_eq!(feed.asked, [45, 0, feed.changes[3]["seq"].as_i64().unwrap()], "read again only once");
    for lost in ["b/progress 50", "a/highlights/since 60"] {
        assert!(feed.sent.iter().any(|s| s == lost), "{lost} wasn't sent back: {:?}", feed.sent);
    }
}

#[test]
fn a_restored_server_is_read_again_and_gets_what_it_lost() {
    restored("two", false);
}

#[test]
fn the_numbers_having_caught_up_makes_no_difference() {
    restored("two", true);
}

#[test]
fn a_backup_put_back_by_hand_is_noticed_by_its_lower_cursor() {
    restored("one", false);
}

/// A desktop that kept its bookmarks to itself (before B4.2) reads the feed once more for the
/// server's, and sends its own of the books that are there.
#[test]
fn an_older_desktop_sends_its_bookmarks_and_gets_the_servers_once() {
    let mark = |page: i64| {
        json!({"kind": "bookmark", "deleted": false, "note": "", "createdAt": 5,
        "locator": {"href": "c.xhtml", "type": "application/xhtml+xml", "locations": {"position": page}}})
    };
    let feed = Arc::new(Mutex::new(Feed {
        history: "one".into(),
        changes: vec![
            change(3, "mark", "a", "from-app", 30, mark(3)),
            change(4, "mark", "a", "newer-there", 40, mark(4)),
            change(5, "book", "b", "", 50, place(50, 50)),
        ],
        ..Feed::default()
    }));
    let address = serve(feed.clone());
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir(&data).unwrap();
    let account = json!({"url": address, "name": "Fixture", "username": "fixture", "userId": 1, "deviceId": 2,
        "deviceName": "desktop"});
    let server = json!({"schemaVersion": 1, "account": account, "cursor": 5, "history": "one"});
    std::fs::write(data.join("server.json"), server.to_string()).unwrap();
    let kept = |id: &str, at: i64| json!({"id": id, "createdAt": at, "locator": mark(9)["locator"]});
    let state = json!({"schemaVersion": 1, "books": {
        "a": {"bookmarks": {"here": kept("here", 20), "newer-there": kept("newer-there", 10)}},
        "only-here": {"bookmarks": {"private": kept("private", 20)}},
    }});
    std::fs::write(data.join("state.json"), state.to_string()).unwrap();
    let secrets = MemorySecrets::default();
    secrets.set(&format!("fixture@{address}"), "synthetic-credential").unwrap();
    let core = Core::with_secrets(Store::open(data.clone(), dir.path().join("cache")), Box::new(secrets));
    core.sync_now(true).unwrap();
    core.sync_now(true).unwrap();
    {
        let feed = feed.lock().unwrap();
        assert_eq!(feed.asked, [5, 0, 5], "everything is read again once");
        assert_eq!(feed.sent, ["a/marks/here 20", "a/marks/from-app 30", "a/marks/newer-there 40"]);
    }
    let marks: Vec<_> = core
        .store
        .marks("a")
        .iter()
        .map(|m| (m.id.clone(), m.value["locator"]["locations"]["position"].clone()))
        .collect();
    assert_eq!(
        marks,
        [("from-app".into(), json!(3)), ("here".into(), json!(9)), ("newer-there".into(), json!(4))]
            .map(|(id, page): (String, Value)| (id, page))
    );
    assert_eq!(core.store.marks("only-here").len(), 1, "a book only on this computer keeps its bookmark here");
}
