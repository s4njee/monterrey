//! Epic 10 for books on this computer: series, what to read next, the home page, names
//! to browse by, filters, reviews, statistics and reading lists, over the local API.

use std::fs;
use std::io::{Cursor, Write};
use std::path::Path;

use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

fn cbz(path: &Path, info: &str) {
    let mut page = Vec::new();
    image::codecs::jpeg::JpegEncoder::new(&mut page)
        .encode(&[80, 90, 70, 80, 90, 70], 2, 1, image::ExtendedColorType::Rgb8)
        .unwrap();
    let mut writer = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let options = zip::write::SimpleFileOptions::default();
    writer.start_file("001.jpg", options).unwrap();
    writer.write_all(&page).unwrap();
    writer.start_file("about.txt", options).unwrap();
    writer.write_all(path.to_string_lossy().as_bytes()).unwrap();
    if !info.is_empty() {
        writer.start_file("ComicInfo.xml", options).unwrap();
        writer.write_all(format!("<ComicInfo>{info}</ComicInfo>").as_bytes()).unwrap();
    }
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, writer.finish().unwrap().into_inner()).unwrap();
}

struct Library {
    core: Core,
    dir: tempfile::TempDir,
}

impl Library {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let lib = dir.path().join("Comics");
        let saga = |n: i64, more: &str| {
            let info = format!(
                "<Series>Saga</Series><Number>{n}</Number><Year>2012</Year><Writer>Brian K. Vaughan</Writer><Penciller>Fiona Staples</Penciller><Genre>Space opera, Drama</Genre><Publisher>Image</Publisher>{more}"
            );
            cbz(&lib.join(format!("Saga 00{n}.cbz")), &info);
        };
        for n in [1, 2, 4] {
            saga(n, "");
        }
        saga(9, "<Format>Annual</Format>");
        for n in 1..=2 {
            let info = format!(
                "<Series>Akira</Series><Number>{n}</Number><Year>198{n}</Year><Writer>Katsuhiro Otomo</Writer><AgeRating>Unknown</AgeRating>"
            );
            cbz(&lib.join(format!("Akira {n}.cbz")), &info);
        }
        cbz(&lib.join("Watchmen.cbz"), "<Title>Watchmen</Title>");
        let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
        let report = core.store.add_folder(&lib).unwrap();
        assert_eq!((report.added, report.failed.len()), (7, 0));
        Self { core, dir }
    }

    fn ask(&self, method: &str, url: &str, body: Value) -> (u16, Value) {
        let (path, query) = url.split_once('?').unwrap_or((url, ""));
        let body = if body.is_null() { Vec::new() } else { serde_json::to_vec(&body).unwrap() };
        let r = self.core.handle(&Request { method, path, query, body: &body });
        (r.status, serde_json::from_slice(&r.body).unwrap_or(Value::Null))
    }

    fn get(&self, url: &str) -> Value {
        let (status, value) = self.ask("GET", url, Value::Null);
        assert_eq!(status, 200, "{url}: {value}");
        value
    }

    fn put(&self, url: &str, body: Value) -> Value {
        let (status, value) = self.ask("PUT", url, body);
        assert!(status < 300, "{url}: {status} {value}");
        value
    }

    fn id(&self, title: &str) -> String {
        let books = self.get("/api/books?limit=100");
        let book = books["items"].as_array().unwrap().iter().find(|b| b["title"] == title);
        book.unwrap_or_else(|| panic!("no {title} in {books:#}"))["id"].as_str().unwrap().into()
    }

    fn series(&self, name: &str) -> Value {
        let list = self.get("/api/series");
        let found = list["items"].as_array().unwrap().iter().find(|s| s["name"] == name);
        self.get(&format!("/api/series/{}", found.unwrap()["id"].as_str().unwrap()))
    }
}

fn now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as i64
}

#[test]
fn series_of_local_comics_and_what_to_read_next() {
    let lib = Library::new();
    let all = lib.get("/api/series?sort=title");
    let names: Vec<&str> = all["items"].as_array().unwrap().iter().map(|s| s["name"].as_str().unwrap()).collect();
    assert_eq!(names, ["Akira", "Saga"], "a comic with no series isn't one");
    let alone = lib.get("/api/books?series=none");
    assert!(alone["total"].as_i64().unwrap() > 0);
    assert_eq!(all["others"], alone["total"], "it says how many there are");
    let saga = lib.series("Saga");
    assert_eq!((saga["books"].as_i64(), &saga["kind"]), (Some(4), &json!("comics")));
    let numbers: Vec<f64> =
        saga["items"].as_array().unwrap().iter().filter_map(|b| b["seriesIndex"].as_f64()).collect();
    assert_eq!(numbers, [1.0, 2.0, 4.0, 9.0]);
    assert_eq!(saga["items"][3]["special"], true);
    assert_eq!(saga["continue"]["id"], saga["items"][0]["id"]);

    let item = |i: usize| saga["items"][i]["id"].as_str().unwrap();
    let next = |url: &str| lib.get(url)["next"]["id"].clone();
    assert_eq!(next(&format!("/api/books/{}/next", item(1))), item(2), "over the gap");
    assert_eq!(next(&format!("/api/books/{}/next", item(2))), Value::Null, "an annual doesn't follow the issues");
    let akira = lib.series("Akira");
    let last = akira["items"][1]["id"].as_str().unwrap();
    assert_eq!(next(&format!("/api/books/{last}/next?decade=1980")), Value::Null);
    let first = akira["items"][0]["id"].as_str().unwrap();
    assert_eq!(next(&format!("/api/books/{first}/next?decade=1980")), last);

    // On deck: a series partway through with no book open.
    lib.put(&format!("/api/books/{}/state", item(0)), json!({"status": "finished"}));
    let home = lib.get("/api/home/shelves");
    let shelf =
        |home: &Value, id: &str| home["shelves"].as_array().unwrap().iter().find(|s| s["id"] == id).unwrap().clone();
    assert_eq!(shelf(&home, "ondeck")["books"][0]["id"], item(1));
    assert_eq!(shelf(&home, "updated")["series"].as_array().unwrap().len(), 2);

    let id = saga["id"].as_str().unwrap();
    let marked = lib.put(&format!("/api/series/{id}/state"), json!({"status": "finished"}));
    assert_eq!((marked["finished"].as_i64(), &marked["continue"]), (Some(4), &Value::Null));
    assert_eq!(lib.get("/api/series?status=finished")["total"], 1);

    // A folder said to hold manga reads right to left and numbers volumes.
    let folder = lib.get("/api/local")["folders"][0].clone();
    assert_eq!(folder["kind"], "comics");
    lib.put("/api/local/folders/kind", json!({"id": folder["id"], "kind": "manga"}));
    let akira = lib.series("Akira");
    assert_eq!((&akira["kind"], &akira["readingDirection"]), (&json!("manga"), &json!("rtl")));
    let first = format!("/api/books/{}", akira["items"][0]["id"].as_str().unwrap());
    assert_eq!(lib.get(&first)["readingDirection"], "rtl");
    assert_eq!(lib.get(&format!("{first}/pages"))["readingDirection"], "rtl");
    // It holds after a rescan and a restart.
    let reopened = Core::new(Store::open(lib.dir.path().join("data"), lib.dir.path().join("cache")));
    let r = reopened.handle(&Request { method: "GET", path: "/api/local", query: "", body: b"" });
    assert_eq!(serde_json::from_slice::<Value>(&r.body).unwrap()["folders"][0]["kind"], "manga");
}

#[test]
fn names_filters_and_the_home_page() {
    let lib = Library::new();
    let names = |role: &str| -> Vec<(String, i64)> {
        let list = lib.get(&format!("/api/browse/{role}"));
        let items = list["items"].as_array().unwrap().iter();
        items.map(|i| (i["name"].as_str().unwrap().to_string(), i["books"].as_i64().unwrap())).collect()
    };
    assert_eq!(names("author"), [("Brian K. Vaughan".into(), 4), ("Katsuhiro Otomo".into(), 2)]);
    assert_eq!(names("artist"), [("Fiona Staples".into(), 4)]);
    assert_eq!(names("genre"), [("Drama".into(), 4), ("Space opera".into(), 4)]);
    let total = |query: &str| lib.get(&format!("/api/books?{query}"))["total"].as_i64().unwrap();
    assert_eq!(total("person=Fiona%20Staples&genre=Drama&yearFrom=2010&kind=comics&format=comics"), 4);
    assert_eq!(total("person=Fiona%20Staples&person=Katsuhiro%20Otomo"), 0);
    assert_eq!(total("yearTo=1981"), 1);
    assert_eq!(total("status=unread"), 7);
    assert_eq!(lib.ask("GET", "/api/books?kind=films", Value::Null).0, 400);
    let detail = lib.get(&format!("/api/books/{}", lib.series("Akira")["items"][0]["id"].as_str().unwrap()));
    assert_eq!(detail["credits"], json!({"writers": ["Katsuhiro Otomo"]}));
    assert!(detail["seriesId"].is_string());

    let filter = json!({"name": "Space", "query": "genre=Space+opera", "series": true, "pinned": true});
    lib.put("/api/me/items/filter/f1", json!({"updatedAt": now() - 10, "value": filter}));
    let layout = json!({"order": ["filter:f1", "want", "continue"], "hidden": ["added"]});
    lib.put("/api/me/items/shelves/home", json!({"updatedAt": now() - 10, "value": layout}));
    let home = lib.get("/api/home/shelves");
    let ids: Vec<&str> = home["shelves"].as_array().unwrap().iter().map(|s| s["id"].as_str().unwrap()).collect();
    assert_eq!(ids, ["filter:f1", "want", "continue", "ondeck", "added", "updated"]);
    assert_eq!(home["shelves"][0]["series"][0]["name"], "Saga");
    assert_eq!((&home["shelves"][4]["hidden"], &home["shelves"][4]["books"]), (&json!(true), &Value::Null));
    lib.put("/api/me/items/filter/f1", json!({"updatedAt": now(), "deleted": true}));
    assert_eq!(lib.get("/api/me/items?kind=filter"), json!([]));
    let names = json!({"names": {"rose": "Disagree"}});
    lib.put("/api/me/items/colors/names", json!({"updatedAt": now(), "value": names}));
    assert_eq!(lib.get("/api/me/items?kind=colors")[0]["value"], names);
}

#[test]
fn reviews_readings_time_and_collections() {
    let lib = Library::new();
    let id = lib.id("Watchmen");
    let book = format!("/api/books/{id}");
    assert_eq!(lib.ask("PUT", &format!("{book}/review"), json!({"rating": 6, "updatedAt": now()})).0, 400);
    lib.put(&format!("{book}/review"), json!({"rating": 4, "text": "Again soon", "updatedAt": now()}));
    assert_eq!(lib.get("/api/books?rating=4")["total"], 1);
    assert_eq!(lib.get("/api/books?rating=5")["total"], 0);

    let at = now() - 60_000;
    let place = json!({"locator": {"href": "1"}, "totalProgression": 0.5, "updatedAt": at});
    lib.put(&format!("{book}/progress"), place);
    lib.put(&format!("{book}/state"), json!({"status": "finished", "updatedAt": at + 1000}));
    let diary = lib.get(&format!("{book}/diary"));
    assert_eq!((&diary[0]["kind"], &diary[1]["value"]["startedAt"]), (&json!("review"), &json!(at)));
    assert_eq!(diary[1]["value"]["finishedAt"], at + 1000);

    let today = chrono::Local::now().date_naive().to_string();
    for (seconds, pages) in [(60, 2), (120, 5)] {
        let sent = json!({"day": today, "seconds": seconds, "pages": pages});
        lib.put(&format!("{book}/sessions/s1"), sent);
    }
    let stats = lib.get("/api/me/stats");
    assert_eq!(stats["total"], json!({"seconds": 120, "pages": 5, "finished": 1}), "a session that grew counts once");
    assert_eq!((stats["currentStreak"].as_i64(), &stats["finished"][0]["title"]), (Some(1), &json!("Watchmen")));
    let csv = String::from_utf8(lib.core.export_stats("days").unwrap()).unwrap();
    assert_eq!(csv, format!("day,title,authors,minutes,pages\n{today},Watchmen,,2.0,5\n"));

    // Stopped: off Continue, and not finished.
    lib.put(&format!("{book}/state"), json!({"opened": true, "status": "stopped"}));
    let home = lib.get("/api/home");
    assert_eq!((&home["continueReading"], &home["counts"]["stopped"]), (&Value::Null, &json!(1)));

    lib.put(&format!("{book}/collection"), json!({"name": "Old", "updatedAt": now()}));
    assert_eq!(lib.ask("PATCH", "/api/collections/Old", json!({"name": "New"})).0, 200);
    assert_eq!(lib.get("/api/collections"), json!([{"name": "New", "books": 1}]));
    assert_eq!(lib.ask("DELETE", "/api/collections/New", Value::Null).0, 200);
    assert_eq!(lib.get("/api/collections"), json!([]));
    assert_eq!(lib.ask("DELETE", "/api/collections/New", Value::Null).0, 404);
}

#[test]
fn reading_lists_on_this_computer() {
    let lib = Library::new();
    let cbl = br#"<?xml version="1.0"?><ReadingList><Name>Space &amp; time</Name><Books>
        <Book Series="Saga" Number="2" Volume="2012" Year="2012"><Id>1</Id></Book>
        <Book Series="Akira" Number="1" Year="1981"/>
        <Book Series="Saga" Number="3" Year="2012"/></Books></ReadingList>"#;
    let request = Request { method: "POST", path: "/api/lists/import", query: "filename=Space.cbl", body: cbl };
    let r = lib.core.handle(&request);
    let list: Value = serde_json::from_slice(&r.body).unwrap();
    assert_eq!((r.status, &list["name"]), (201, &json!("Space & time")));
    assert_eq!((list["entries"].as_i64(), list["books"].as_i64()), (Some(3), Some(2)));
    assert_eq!((&list["items"][2]["book"], &list["items"][2]["series"]), (&Value::Null, &json!("Saga")));
    let id = list["id"].as_str().unwrap().to_string();
    let first = list["items"][0]["bookId"].as_str().unwrap();
    let second = list["items"][1]["bookId"].as_str().unwrap();
    assert_eq!(lib.get(&format!("/api/books/{first}/next?list={id}"))["next"]["id"], second);
    lib.put(&format!("/api/books/{first}/state"), json!({"status": "finished"}));
    assert_eq!(lib.get(&format!("/api/lists/{id}"))["continue"]["id"], second);

    // The missing issue arrives, and the list finds it.
    let info = "<Series>Saga</Series><Number>3</Number><Year>2012</Year>";
    cbz(&lib.dir.path().join("Comics/Saga 003.cbz"), info);
    assert_eq!(lib.ask("POST", "/api/local/rescan", Value::Null).0, 200);
    assert_eq!(lib.get(&format!("/api/lists/{id}"))["books"], 3);

    let reversed: Vec<Value> = [second, first].iter().map(|id| json!({"bookId": id})).collect();
    let (status, changed) = lib.ask("PATCH", &format!("/api/lists/{id}"), json!({"name": "Two", "entries": reversed}));
    assert_eq!((status, &changed["name"], &changed["items"][0]["bookId"]), (200, &json!("Two"), &json!(second)));
    assert!(lib.get("/api/lists")[0]["cover"].is_object());
    assert_eq!(lib.ask("DELETE", &format!("/api/lists/{id}"), Value::Null).0, 204);
    assert_eq!(lib.get("/api/lists"), json!([]));
}
