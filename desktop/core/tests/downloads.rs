//! PAR-3 against a small fake server: the download queue (resume, pause, cancel,
//! restart), "Download next 3 in series", "Remove finished books", the storage
//! limit, and home and away addresses.

use monterrey_core::{Core, MemorySecrets, Request, Response, Secrets, Store};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

fn call(core: &Core, method: &str, path_and_query: &str, body: Value) -> Response {
    let (path, query) = path_and_query.split_once('?').unwrap_or((path_and_query, ""));
    let bytes = if body.is_null() { Vec::new() } else { serde_json::to_vec(&body).unwrap() };
    core.handle(&Request { method, path, query, body: &bytes })
}

fn json(r: &Response) -> Value {
    serde_json::from_slice(&r.body).unwrap_or(Value::Null)
}

fn fixture(name: &str) -> Vec<u8> {
    std::fs::read(Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures").join(name)).unwrap()
}

/// A request the fake server saw: its path and Range header.
#[derive(Clone, Debug)]
struct Seen {
    path: String,
    range: Option<String>,
}

/// Serves `/healthz` and `/api/books/{id}/file` for the files given, honouring
/// Range. The first request for an id in `cut` sends half the file and hangs up.
struct Fake {
    address: String,
    seen: Arc<Mutex<Vec<Seen>>>,
}

fn fake_server(files: HashMap<String, Vec<u8>>, cut: &[&str]) -> Fake {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    let seen = Arc::new(Mutex::new(Vec::<Seen>::new()));
    let log = seen.clone();
    let mut cut: Vec<String> = cut.iter().map(|s| s.to_string()).collect();
    std::thread::spawn(move || {
        for socket in listener.incoming() {
            let Ok(mut socket) = socket else { return };
            let mut input = BufReader::new(socket.try_clone().unwrap());
            let mut line = String::new();
            if input.read_line(&mut line).is_err() {
                continue;
            }
            let path = line.split_whitespace().nth(1).unwrap_or("").to_string();
            let mut range = None;
            loop {
                let mut header = String::new();
                if input.read_line(&mut header).unwrap_or(0) == 0 || header == "\r\n" {
                    break;
                }
                if let Some((name, value)) = header.trim().split_once(':')
                    && name.eq_ignore_ascii_case("range")
                {
                    range = Some(value.trim().to_string());
                }
            }
            log.lock().unwrap().push(Seen { path: path.clone(), range: range.clone() });
            if path == "/healthz" {
                let _ = write!(socket, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok");
                continue;
            }
            let id = path.strip_prefix("/api/books/").and_then(|p| p.strip_suffix("/file")).unwrap_or("");
            let Some(bytes) = files.get(id) else {
                let _ = write!(socket, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                continue;
            };
            let start = range
                .as_deref()
                .and_then(|r| r.strip_prefix("bytes="))
                .and_then(|r| r.strip_suffix('-'))
                .and_then(|n| n.parse::<usize>().ok());
            let head = "Content-Type: application/epub+zip\r\nConnection: close";
            if let Some(start) = start {
                let rest = &bytes[start..];
                let _ = write!(
                    socket,
                    "HTTP/1.1 206 Partial Content\r\n{head}\r\nContent-Range: bytes {start}-{}/{}\r\nContent-Length: {}\r\n\r\n",
                    bytes.len() - 1,
                    bytes.len(),
                    rest.len()
                );
                let _ = socket.write_all(rest);
            } else if let Some(i) = cut.iter().position(|c| c == id) {
                cut.remove(i);
                let _ = write!(socket, "HTTP/1.1 200 OK\r\n{head}\r\nContent-Length: {}\r\n\r\n", bytes.len());
                let _ = socket.write_all(&bytes[..bytes.len() / 2]);
            } else {
                let _ = write!(socket, "HTTP/1.1 200 OK\r\n{head}\r\nContent-Length: {}\r\n\r\n", bytes.len());
                let _ = socket.write_all(bytes);
            }
        }
    });
    Fake { address, seen }
}

/// A profile signed in to `home` (and `away`) that lists `books` from the server.
fn profile(dir: &Path, home: &str, away: Option<&str>, books: Value) -> Core {
    let data = dir.join("data");
    std::fs::create_dir_all(&data).unwrap();
    let mut account = json!({"url": home, "name": "Fixture", "username": "fixture", "userId": 1, "deviceId": 2,
        "deviceName": "desktop"});
    if let Some(away) = away {
        account["awayUrl"] = json!(away);
    }
    std::fs::write(
        data.join("server.json"),
        serde_json::to_vec(&json!({"schemaVersion": 1, "account": account, "books": books})).unwrap(),
    )
    .unwrap();
    open(dir, home)
}

/// A profile folder reached through a symlink on Unix, so that a path as given and its
/// canonical form differ there, as they always do on Windows (`\\?\C:\...`).
fn linked(dir: &Path) -> PathBuf {
    #[cfg(unix)]
    {
        let real = dir.join("real");
        std::fs::create_dir(&real).unwrap();
        std::os::unix::fs::symlink(&real, dir.join("link")).unwrap();
        dir.join("link")
    }
    #[cfg(not(unix))]
    dir.to_path_buf()
}

fn open(dir: &Path, home: &str) -> Core {
    let secrets = MemorySecrets::default();
    secrets.set(&format!("fixture@{home}"), "synthetic-credential").unwrap();
    Core::with_secrets(Store::open(dir.join("data"), dir.join("cache")), Box::new(secrets))
}

fn book(title: &str, series: Option<(&str, f64)>, size: usize) -> Value {
    let mut summary = json!({"format": "epub", "title": title, "fileSize": size});
    if let Some((name, index)) = series {
        summary["series"] = json!(name);
        summary["seriesIndex"] = json!(index);
    }
    json!({"summary": summary, "addedAt": 1})
}

fn queue(core: &Core) -> Value {
    json(&call(core, "GET", "/api/local/server/downloads", Value::Null))
}

fn downloaded(core: &Core, id: &str) -> bool {
    json(&call(core, "GET", &format!("/api/books/{id}"), Value::Null))["desktop"]["local"] == true
}

fn finish(core: &Core, id: &str, at: i64) {
    let r = call(core, "PUT", &format!("/api/books/{id}/state"), json!({"status": "finished", "updatedAt": at}));
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
}

#[test]
fn an_interrupted_download_resumes_after_a_restart() {
    let file = fixture("epub3.epub");
    let fake = fake_server(HashMap::from([("a".to_string(), file.clone())]), &["a"]);
    let dir = tempfile::tempdir().unwrap();
    let core = profile(dir.path(), &fake.address, None, json!({"a": book("A", None, file.len())}));

    let r = call(&core, "POST", "/api/local/server/downloads", json!({"id": "a"}));
    assert_eq!(r.status, 202, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(json(&r)["state"], "queued");
    core.run_downloads();
    let q = queue(&core);
    assert_eq!(q["items"][0]["state"], "queued", "a dropped connection keeps the book queued");
    assert_eq!(q["items"][0]["received"], file.len() / 2, "the part file keeps what arrived");
    assert!(!q["error"].as_str().unwrap().is_empty(), "the queue says why it stopped");
    assert!(!downloaded(&core, "a"));
    drop(core);

    // A restart keeps the queue and the part file; the rest is asked for by range.
    let core = open(dir.path(), &fake.address);
    assert_eq!(queue(&core)["items"][0]["id"], "a");
    core.run_downloads();
    let seen: Vec<Seen> = fake.seen.lock().unwrap().iter().filter(|s| s.path.ends_with("/file")).cloned().collect();
    assert_eq!(seen.len(), 2, "{seen:?}");
    assert_eq!(seen[0].range, None);
    assert_eq!(seen[1].range.as_deref(), Some(format!("bytes={}-", file.len() / 2).as_str()));
    let q = queue(&core);
    assert_eq!(q["items"], json!([]));
    assert_eq!(q["error"], "");
    assert!(downloaded(&core, "a"));
    let detail = json(&call(&core, "GET", "/api/books/a", Value::Null));
    assert_eq!(std::fs::read(detail["file"]["path"].as_str().unwrap()).unwrap(), file, "the pieces join up");
    let downloads = dir.path().join("data/downloads");
    assert!(
        std::fs::read_dir(&downloads).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().ends_with(".part"))
    );
}

#[test]
fn queued_downloads_pause_resume_and_cancel() {
    let (a, b) = (fixture("epub3.epub"), fixture("typography.epub"));
    let fake = fake_server(HashMap::from([("a".to_string(), a.clone()), ("b".to_string(), b.clone())]), &[]);
    let dir = tempfile::tempdir().unwrap();
    let core = profile(
        &linked(dir.path()),
        &fake.address,
        None,
        json!({"a": book("A", None, a.len()), "b": book("B", None, b.len()), "c": book("C", None, 10),
            "p": {"summary": {"format": "mobi", "title": "P"}, "addedAt": 1}}),
    );
    for id in ["a", "b", "c"] {
        assert_eq!(call(&core, "POST", "/api/local/server/downloads", json!({"id": id})).status, 202);
    }
    assert_eq!(call(&core, "POST", "/api/local/server/downloads", json!({"id": "p"})).status, 422);
    assert_eq!(call(&core, "POST", "/api/local/server/downloads", json!({"id": "nope"})).status, 404);
    let paused = json(&call(&core, "POST", "/api/local/server/downloads/a/pause", Value::Null));
    assert_eq!(paused["state"], "paused");
    let cancelled = json(&call(&core, "POST", "/api/local/server/downloads/c/cancel", Value::Null));
    assert_eq!(cancelled["state"], "none");

    core.run_downloads();
    assert!(downloaded(&core, "b"));
    assert!(!downloaded(&core, "a"), "a paused book waits");
    let q = queue(&core);
    assert_eq!(q["items"].as_array().unwrap().len(), 1);
    assert_eq!(q["items"][0]["title"], "A");
    assert_eq!(q["items"][0]["state"], "paused");
    assert!(fake.seen.lock().unwrap().iter().all(|s| s.path != "/api/books/a/file" && s.path != "/api/books/c/file"));

    let resumed = json(&call(&core, "POST", "/api/local/server/downloads/a/resume", Value::Null));
    assert_eq!(resumed["state"], "queued");
    core.run_downloads();
    assert!(downloaded(&core, "a"));
    assert_eq!(queue(&core)["items"], json!([]));
    assert_eq!(queue(&core)["used"], a.len() + b.len());
    let again = call(&core, "POST", "/api/local/server/downloads", json!({"id": "a"}));
    assert_eq!(json(&again)["state"], "none", "a downloaded book isn't queued again");

    // Signing out drops the queue with the account.
    call(&core, "POST", "/api/local/server/downloads", json!({"id": "c"}));
    call(&core, "POST", "/api/local/server/sign-out", Value::Null);
    assert_eq!(queue(&core)["items"], json!([]));
    assert_eq!(call(&core, "POST", "/api/local/server/downloads", json!({"id": "c"})).status, 404);
}

#[test]
fn next_in_series_remove_finished_and_the_storage_limit() {
    let files =
        [("s2", "epub3.epub"), ("s4", "typography.epub"), ("s5", "scripted.epub"), ("x", "epub3-fidelity.epub")];
    let files: HashMap<String, Vec<u8>> = files.iter().map(|(id, f)| (id.to_string(), fixture(f))).collect();
    let size = |id: &str| files[id].len();
    let fake = fake_server(files.clone(), &[]);
    let dir = tempfile::tempdir().unwrap();
    let core = profile(
        &linked(dir.path()),
        &fake.address,
        None,
        json!({
            "s1": book("Saga 1", Some(("Saga", 1.0)), 10),
            "s2": book("Saga 2", Some(("Saga", 2.0)), size("s2")),
            "s3": book("Saga 3", Some(("Saga", 3.0)), 10),
            "s4": book("Saga 4", Some(("saga", 4.0)), size("s4")),
            "s5": book("Saga 5", Some(("Saga", 5.0)), size("s5")),
            "s6": book("Saga 6", Some(("Saga", 6.0)), 10),
            "o2": book("Other 2", Some(("Other", 2.0)), 10),
            "x": book("Loose", None, size("x")),
        }),
    );
    finish(&core, "s3", 1_000);
    let next = call(&core, "POST", "/api/local/server/downloads/next", json!({"id": "s1"}));
    assert_eq!(next.status, 200, "{}", String::from_utf8_lossy(&next.body));
    assert_eq!(json(&next)["queued"], json!(["s2", "s4", "s5"]), "finished and other series left out");
    let loose = call(&core, "POST", "/api/local/server/downloads/next", json!({"id": "x"}));
    assert_eq!(loose.status, 422);
    call(&core, "POST", "/api/local/server/downloads", json!({"id": "x"}));
    core.run_downloads();
    for id in ["s2", "s4", "s5", "x"] {
        assert!(downloaded(&core, id), "{id}");
    }
    let all = size("s2") + size("s4") + size("s5") + size("x");
    assert_eq!(queue(&core)["used"], all);

    // Remove finished books.
    finish(&core, "s2", 2_000);
    let removed = json(&call(&core, "POST", "/api/local/server/downloads/remove-finished", Value::Null));
    assert_eq!(removed["removed"], 1);
    assert!(!downloaded(&core, "s2"));
    assert_eq!(core.store.state("s2").status, "finished", "the reading state stays");

    // The limit removes finished books, oldest finished first, and never unfinished ones.
    finish(&core, "s4", 3_000);
    finish(&core, "s5", 4_000);
    let limit = (size("s5") + size("x")) as u64;
    let set = json(&call(&core, "PUT", "/api/local/server/downloads/limit", json!({"limit": limit})));
    assert_eq!(set["limit"], limit);
    assert!(!downloaded(&core, "s4"));
    assert!(downloaded(&core, "s5") && downloaded(&core, "x"));
    call(&core, "PUT", "/api/local/server/downloads/limit", json!({"limit": 1}));
    assert!(!downloaded(&core, "s5"));
    assert!(downloaded(&core, "x"), "an unfinished book stays over the limit");
    assert_eq!(call(&core, "PUT", "/api/local/server/downloads/limit", json!({"limit": "lots"})).status, 400);
}

#[test]
fn the_away_address_is_used_when_home_does_not_answer() {
    let file = fixture("epub3.epub");
    let fake = fake_server(HashMap::from([("a".to_string(), file.clone())]), &[]);
    let home = {
        let closed = TcpListener::bind("127.0.0.1:0").unwrap();
        format!("http://{}", closed.local_addr().unwrap())
    };
    let dir = tempfile::tempdir().unwrap();
    let core = profile(dir.path(), &home, None, json!({"a": book("A", None, file.len())}));
    let status = json(&call(&core, "GET", "/api/local/server", Value::Null));
    assert_eq!(status["account"]["using"], "home");
    assert_eq!(status["account"]["away"], Value::Null);

    let same = call(&core, "PUT", "/api/local/server/addresses", json!({"away": home}));
    assert_eq!(same.status, 400);
    let set = call(&core, "PUT", "/api/local/server/addresses", json!({"away": fake.address}));
    assert_eq!(set.status, 200, "{}", String::from_utf8_lossy(&set.body));
    let status = json(&set);
    assert_eq!(status["account"]["away"], fake.address.as_str());
    assert_eq!(status["account"]["using"], "away");

    call(&core, "POST", "/api/local/server/downloads", json!({"id": "a"}));
    core.run_downloads();
    assert!(downloaded(&core, "a"), "the download went to the away address");

    let cleared = json(&call(&core, "PUT", "/api/local/server/addresses", json!({"away": ""})));
    assert_eq!(cleared["account"]["away"], Value::Null);
    assert_eq!(cleared["account"]["using"], "home");
    let saved: Value = serde_json::from_slice(&std::fs::read(dir.path().join("data/server.json")).unwrap()).unwrap();
    assert!(saved["account"].get("awayUrl").is_none());
}
