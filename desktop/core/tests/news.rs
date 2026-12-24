//! A feed becomes a book on a schedule, and past issues go (B17.11).
use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

use monterrey_core::epub::Epub;
use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

fn call(core: &Core, method: &str, path: &str, body: Value) -> (u16, Value) {
    let body = serde_json::to_vec(&body).unwrap();
    let response = core.handle(&Request { method, path, query: "", body: &body });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

/// A site with a page that names its feed. The feed is whatever `feed` holds, and none when empty.
fn site(feed: Arc<Mutex<String>>) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            let mut head = [0; 2048];
            let n = stream.read(&mut head).unwrap_or(0);
            let head = String::from_utf8_lossy(&head[..n]).into_owned();
            let feed = feed.lock().unwrap().clone();
            let (status, body) = if head.starts_with("GET /feed ") && !feed.is_empty() {
                ("200 OK", feed)
            } else if head.starts_with("GET / ") {
                ("200 OK", "<html><head><link rel=\"alternate\" type=\"application/rss+xml\" href=\"/feed\"></head><body>Hi</body></html>".into())
            } else {
                ("404 Not Found", String::new())
            };
            let _ = write!(
                stream,
                "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            );
        }
    });
    address
}

fn rss(items: std::ops::RangeInclusive<u32>) -> String {
    let items: String = items
        .rev()
        .map(|n| format!("<item><title>Story {n}</title><guid>{n}</guid><description>Words {n}.</description></item>"))
        .collect();
    format!("<rss version=\"2.0\"><channel><title>Harbour News</title>{items}</channel></rss>")
}

#[test]
fn a_feed_becomes_issues_and_old_ones_go() {
    let dir = tempfile::tempdir().unwrap();
    let open = || Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let core = open();
    let feed = Arc::new(Mutex::new(rss(1..=2)));
    let address = site(feed.clone());
    let ask = |url: &str| json!({"url": url, "every": "day", "keep": 2});

    assert_eq!(call(&core, "POST", "/api/local/news", ask(&format!("{address}/none"))).0, 422);
    assert_eq!(call(&core, "GET", "/api/local/news", Value::Null).1, json!({"feeds": []}));
    // A website's address finds its feed.
    let (status, list) = call(&core, "POST", "/api/local/news", ask(&address));
    assert_eq!(status, 200, "{list}");
    assert_eq!(list["feeds"][0]["title"], "Harbour News");
    assert_eq!(list["feeds"][0]["issues"].as_array().unwrap().len(), 1);
    assert_eq!(call(&core, "POST", "/api/local/news", ask(&format!("{address}/feed"))).0, 422, "already there");
    let id = list["feeds"][0]["id"].as_str().unwrap().to_owned();
    let now = format!("/api/local/news/{id}/now");
    let first = list["feeds"][0]["issues"][0]["book"].as_str().unwrap().to_owned();
    let epub = Epub::open(&core.store.book(&first).unwrap().path).unwrap();
    assert_eq!(epub.meta.toc.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(), ["Story 2", "Story 1"]);
    let (_, shown) = call(&core, "GET", &format!("/api/books/{first}"), Value::Null);
    assert_eq!((&shown["series"], &shown["seriesIndex"]), (&json!("Harbour News"), &json!(1.0)));

    // Nothing new, nothing due: no new issue. Later ones hold only what is new.
    assert!(!core.make_news());
    assert_eq!(call(&core, "POST", &now, Value::Null).1["feeds"][0]["issues"].as_array().unwrap().len(), 1);
    core.store.put_highlight(&first, "h1", 10, json!({"note": "keep me"})).unwrap();
    let mut made = vec![first.clone()];
    for n in 3..=5 {
        *feed.lock().unwrap() = rss(1..=n);
        let (_, list) = call(&core, "POST", &now, Value::Null);
        let newest = list["feeds"][0]["issues"][0]["book"].as_str().unwrap().to_owned();
        let epub = Epub::open(&core.store.book(&newest).unwrap().path).unwrap();
        assert_eq!(epub.meta.toc.len(), 1);
        assert_eq!(epub.meta.toc[0].title, format!("Story {n}"));
        made.push(newest);
    }
    // Two are kept, and the one with a highlight.
    let there = |core: &Core| made.iter().map(|id| core.store.book(id).is_some()).collect::<Vec<_>>();
    assert_eq!(there(&core), [true, false, true, true]);
    assert_eq!(std::fs::read_dir(dir.path().join("data/news").join(&id)).unwrap().count(), 3);

    // A site that is away is said so, and the subscription stays, also after a restart.
    feed.lock().unwrap().clear();
    assert_eq!(call(&core, "POST", &now, Value::Null).0, 422);
    drop(core);
    let core = open();
    let (_, list) = call(&core, "GET", "/api/local/news", Value::Null);
    assert_eq!(list["feeds"][0]["error"], "There is no feed at this address.");
    let path = format!("/api/local/news/{id}");
    assert_eq!(call(&core, "PUT", &path, json!({"every": "week", "keep": 0})).0, 422);
    let (_, list) = call(&core, "PUT", &path, json!({"every": "week", "keep": 1}));
    assert_eq!((&list["feeds"][0]["every"], there(&core)), (&json!("week"), vec![true, false, false, true]));
    assert_eq!(call(&core, "DELETE", &path, Value::Null).1, json!({"feeds": []}));
    assert_eq!(there(&core), [true, false, false, true], "its issues stay");
    assert_eq!(call(&core, "POST", &now, Value::Null).0, 404);
}
