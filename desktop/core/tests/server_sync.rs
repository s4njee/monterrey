//! D2 against a real Monterrey server (skipped unless one is given):
//!
//!   MONTERREY_TEST_SERVER=http://127.0.0.1:18080 MONTERREY_TEST_USER=… MONTERREY_TEST_PASSWORD=… \
//!     cargo test -p monterrey-core --test server_sync -- --nocapture
//!
//! The server should have EPUBs in its library (tools/sample-library). The test
//! signs in as this computer and as a second device, and checks that reading
//! state travels both ways, that server books can be read and downloaded, and
//! that signing out revokes the token.

use monterrey_core::remote::Client;
use monterrey_core::{Core, Request, Response, Store};
use serde_json::{Value, json};

fn call(core: &Core, method: &str, path_and_query: &str, body: Value) -> Response {
    let (path, query) = path_and_query.split_once('?').unwrap_or((path_and_query, ""));
    let bytes = if body.is_null() { Vec::new() } else { serde_json::to_vec(&body).unwrap() };
    core.handle(&Request { method, path, query, body: &bytes })
}

fn json(r: &Response) -> Value {
    serde_json::from_slice(&r.body).unwrap_or(Value::Null)
}

fn now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as i64
}

#[test]
fn a_server_pdf_is_discoverable_offline_but_cannot_be_read_or_downloaded() {
    let profile = tempfile::tempdir().unwrap();
    let data = profile.path().join("data");
    std::fs::create_dir(&data).unwrap();
    std::fs::write(
        data.join("server.json"),
        serde_json::to_vec(&json!({
            "schemaVersion": 1,
            "books": {
                "server-pdf": {
                    "summary": {"id": "server-pdf", "format": "pdf", "title": "A server PDF", "pageCount": 2},
                    "addedAt": 1,
                    "detail": {
                        "description": "A cached description",
                        "links": {"pages": "/upstream/pages", "file": "/upstream/file"},
                        "file": {"name": "Guide.pdf", "size": 100}
                    },
                },
                "server-epub": {
                    "summary": {"id": "server-epub", "format": "epub", "title": "An EPUB"},
                    "addedAt": 1
                },
                "server-cbr": {
                    "summary": {"id": "server-cbr", "format": "cbr", "title": "A comic"},
                    "addedAt": 1
                }
            }
        }))
        .unwrap(),
    )
    .unwrap();
    let core = Core::new(Store::open(data.clone(), profile.path().join("cache")));
    let details = |id| json(&call(&core, "GET", &format!("/api/books/{id}"), Value::Null));
    let pdf = details("server-pdf");
    assert_eq!(pdf["format"], "pdf");
    assert_eq!(pdf["description"], "A cached description");
    assert_eq!(pdf["file"]["name"], "Guide.pdf");
    assert_eq!(pdf["desktop"]["local"], false);
    assert_eq!(pdf["links"], json!({}));
    let reason = pdf["readingUnavailable"].as_str().unwrap();
    assert!(reason.contains("can’t open or download server PDFs"));
    let list = json(&call(&core, "GET", "/api/books?source=server", Value::Null));
    assert_eq!(list["total"], 3);
    assert!(
        list["items"].as_array().unwrap().iter().any(|b| b["id"] == "server-pdf" && b["readingUnavailable"] == reason)
    );

    for resource in ["pages", "pages/0", "file", "file/status", "pub/manifest.json", "search?q=test"] {
        let reply = call(&core, "GET", &format!("/api/books/server-pdf/{resource}"), Value::Null);
        assert_eq!(reply.status, 422, "{resource}");
        assert_eq!(json(&reply)["error"], reason, "{resource}");
        assert_eq!(reply.cache, Some("no-store"));
    }
    let reject = call(&core, "POST", "/api/local/server/downloads", json!({"id": "server-pdf"}));
    assert_eq!(reject.status, 422);
    assert_eq!(json(&reject)["error"], reason);
    assert!(!data.join("downloads").exists(), "PDF rejection reached download staging");

    for (id, millis) in [("server-epub", 1000), ("server-pdf", 2000)] {
        let state = call(
            &core,
            "PUT",
            &format!("/api/books/{id}/state"),
            json!({"opened": true, "status": "reading", "updatedAt": millis}),
        );
        assert_eq!(state.status, 200);
    }
    let home = json(&call(&core, "GET", "/api/home", Value::Null));
    assert_eq!(home["continueReading"]["book"]["id"], "server-epub");
    assert_eq!(home["counts"]["reading"], 2, "the remote PDF keeps its reading state");
    assert!(details("server-cbr")["readingUnavailable"].is_null());

    // Linking a local file under the server's ID must not disable its reader.
    let source = profile.path().join("Local.pdf");
    std::fs::write(&source, include_bytes!("fixtures/field-guide.pdf")).unwrap();
    let local = core.store.add_file(&source, None).unwrap();
    core.store.link_server_id(&local, "server-pdf").unwrap();
    let linked = details("server-pdf");
    assert!(linked["readingUnavailable"].is_null());
    assert_eq!(linked["desktop"]["local"], true);
    let range = core.handle_with_range(
        &Request { method: "GET", path: "/api/books/server-pdf/file", query: "", body: b"" },
        Some("bytes=0-7"),
    );
    assert_eq!(range.status, 206);
    assert!(range.body.starts_with(b"%PDF-"));
}

#[test]
fn syncs_with_a_server() {
    let (Ok(address), Ok(user), Ok(password)) = (
        std::env::var("MONTERREY_TEST_SERVER"),
        std::env::var("MONTERREY_TEST_USER"),
        std::env::var("MONTERREY_TEST_PASSWORD"),
    ) else {
        eprintln!("skipped: set MONTERREY_TEST_SERVER, MONTERREY_TEST_USER and MONTERREY_TEST_PASSWORD");
        return;
    };
    let dir = std::env::temp_dir().join(format!("monterrey-d2-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let core = Core::new(Store::open(dir.join("data"), dir.join("cache")));

    // Wrong password, then sign in.
    let r = call(
        &core,
        "POST",
        "/api/local/server/sign-in",
        json!({"address": address, "username": user, "password": "nope"}),
    );
    assert_eq!(r.status, 401, "{}", String::from_utf8_lossy(&r.body));
    let r = call(
        &core,
        "POST",
        "/api/local/server/sign-in",
        json!({"address": address, "name": "Test server", "username": user, "password": password}),
    );
    let status = json(&r);
    assert_eq!(r.status, 200, "{status}");
    assert_eq!(status["state"], "online", "{status}");
    assert!(status["books"].as_u64().unwrap() > 0, "{status}");
    eprintln!("signed in: {} books on the server", status["books"]);

    // A second device, to change things "elsewhere".
    let login = json!({"username": user, "password": password, "client": "device", "deviceName": "Test iPad", "platform": "ios"});
    let other = Client::new(&address, None).json("POST", "/api/auth/login", Some(&login)).unwrap();
    let other_device = other["device"]["id"].as_i64().unwrap();
    let other = Client::new(&address, other["token"].as_str().map(String::from));

    // The server's books are in the library; pick an EPUB.
    let list = json(&call(&core, "GET", "/api/books?source=server&sort=title&limit=500", Value::Null));
    let book = list["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|b| b["format"] == "epub")
        .expect("an EPUB on the server")
        .clone();
    let id = book["id"].as_str().unwrap().to_string();
    eprintln!("reading {} ({id})", book["title"]);
    let local = json(&call(&core, "GET", "/api/books?source=computer", Value::Null));
    assert_eq!(local["total"], 0);

    // Detail and reading go through the server.
    let detail = json(&call(&core, "GET", &format!("/api/books/{id}"), Value::Null));
    assert_eq!(detail["desktop"]["server"], true);
    assert_eq!(detail["desktop"]["local"], false);
    assert!(!detail["contents"].as_array().unwrap().is_empty());
    let manifest = call(&core, "GET", &format!("/api/books/{id}/pub/manifest.json"), Value::Null);
    assert_eq!(manifest.status, 200);
    let manifest = json(&manifest);
    let first = manifest["readingOrder"][0]["href"].as_str().unwrap().to_string();
    let chapter = call(&core, "GET", &format!("/api/books/{id}/pub/{first}"), Value::Null);
    assert_eq!(chapter.status, 200, "{first}");
    assert!(chapter.mime.contains("html"), "{}", chapter.mime);
    let cover = call(&core, "GET", &format!("/api/books/{id}/cover?size=sm"), Value::Null);
    assert_eq!(cover.status, if book["cover"].is_null() { 404 } else { 200 });

    // A position here reaches the server (and the other device).
    let t = now();
    let locator = json!({"href": first, "type": "application/xhtml+xml", "locations": {"position": 3, "progression": 0.5, "totalProgression": 0.01}, "text": {"before": "First paragraph. ", "highlight": "A sentence saved on desktop.", "after": " The rest of the page."}});
    let r = call(
        &core,
        "PUT",
        &format!("/api/books/{id}/progress"),
        json!({"locator": locator, "totalProgression": 0.01, "updatedAt": t}),
    );
    assert_eq!(r.status, 200);
    call(&core, "PUT", &format!("/api/books/{id}/state"), json!({"status": "reading", "opened": true, "updatedAt": t}));
    core.sync_now(true).unwrap();
    let there = other.json("GET", &format!("/api/books/{id}/progress"), None).unwrap();
    assert_eq!(there["progressUpdatedAt"], t);
    assert_eq!(there["locator"], locator);
    assert_eq!(json(&call(&core, "GET", "/api/local/server", Value::Null))["pending"], 0);

    // A newer position and a highlight from the other device arrive here.
    let t2 = t + 1000;
    let locator2 = json!({"href": first, "type": "application/xhtml+xml", "locations": {"position": 5, "progression": 0.9, "totalProgression": 0.02}, "text": {"before": "The opening sentence. ", "highlight": "A sentence saved on iPad.", "after": " The next sentence."}});
    other
        .json(
            "PUT",
            &format!("/api/books/{id}/progress"),
            Some(&json!({"locator": locator2, "totalProgression": 0.02, "updatedAt": t2, "deviceId": other_device})),
        )
        .unwrap();
    let highlight = json!({"locator": {"href": first, "type": "application/xhtml+xml", "text": {"highlight": "a sentence"}}, "color": "sage", "note": "from the iPad", "updatedAt": t2});
    other.json("PUT", &format!("/api/books/{id}/highlights/d2-test"), Some(&highlight)).unwrap();
    core.sync_now(false).unwrap();
    let here = json(&call(&core, "GET", &format!("/api/books/{id}/progress"), Value::Null));
    assert_eq!(here["progressUpdatedAt"], t2);
    assert_eq!(here["deviceName"], "Test iPad");
    assert_eq!(here["locator"], locator2);
    let highlights = json(&call(&core, "GET", &format!("/api/books/{id}/highlights"), Value::Null));
    assert!(
        highlights.as_array().unwrap().iter().any(|h| h["id"] == "d2-test" && h["value"]["note"] == "from the iPad")
    );
    // An older write from this computer loses.
    call(
        &core,
        "PUT",
        &format!("/api/books/{id}/progress"),
        json!({"locator": locator, "totalProgression": 0.01, "updatedAt": t + 10}),
    );
    let here = json(&call(&core, "GET", &format!("/api/books/{id}/progress"), Value::Null));
    assert_eq!(here["progressUpdatedAt"], t2);

    // Reading settings: the newer side wins.
    let settings_at = now();
    call(
        &core,
        "PUT",
        "/api/me/settings",
        json!({"settings": {"justify": false}, "version": 2, "updatedAt": settings_at}),
    );
    core.sync_now(false).unwrap();
    let there = other.json("GET", "/api/me/settings", None).unwrap();
    assert_eq!(there["updatedAt"], settings_at);
    assert_eq!(there["settings"]["justify"], false);

    // Download, read locally, remove.
    let r = call(&core, "POST", "/api/local/server/downloads", json!({"id": id}));
    assert_eq!(r.status, 202, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(json(&r)["state"], "queued");
    core.run_downloads();
    let queue = json(&call(&core, "GET", "/api/local/server/downloads", Value::Null));
    assert_eq!(queue["items"], json!([]), "a finished download leaves the queue");
    assert!(queue["used"].as_u64().unwrap() > 0);
    let detail = json(&call(&core, "GET", &format!("/api/books/{id}"), Value::Null));
    assert_eq!(detail["id"], id.as_str(), "the local fingerprint matches the server's id");
    assert_eq!(
        detail["desktop"],
        json!({"local": true, "server": true, "downloaded": true, "serverName": "Test server"})
    );
    assert_eq!(detail["state"]["locator"]["locations"]["position"], 5, "the downloaded copy keeps the synced place");
    let local = json(&call(&core, "GET", "/api/books?source=computer", Value::Null));
    assert_eq!(local["total"], 1);
    let download_path = detail["file"]["path"].as_str().unwrap().to_owned();
    let owned = format!("/api/local/server/downloads/{id}");
    assert_eq!(call(&core, "DELETE", &owned, Value::Null).status, 409);
    assert_eq!(call(&core, "DELETE", &owned, json!({"confirmPath": "/a/different/file"})).status, 409);
    assert!(std::path::Path::new(&download_path).is_file());
    assert_eq!(call(&core, "DELETE", &owned, json!({"confirmPath": download_path})).status, 204);
    let detail = json(&call(&core, "GET", &format!("/api/books/{id}"), Value::Null));
    assert_eq!(detail["desktop"]["local"], false);

    if let Some(pdf) = list["items"].as_array().unwrap().iter().find(|book| book["format"] == "pdf") {
        let pdf_id = pdf["id"].as_str().unwrap();
        let base = format!("/api/books/{pdf_id}");
        let pages = json(&call(&core, "GET", &format!("{base}/pages"), Value::Null));
        assert!(pages["remotePdf"]["size"].as_u64().unwrap() > 8);
        let file = format!("{base}/file");
        assert_eq!(call(&core, "GET", &file, Value::Null).status, 416);
        let first =
            core.handle_with_range(&Request { method: "GET", path: &file, query: "", body: b"" }, Some("bytes=0-7"));
        assert_eq!(first.status, 206, "{:?}", String::from_utf8_lossy(&first.body));
        assert_eq!(first.body.len(), 8);
        assert!(first.body.starts_with(b"%PDF-"));
        let page_count = pages["pages"].as_array().unwrap().len();
        let percent = |page| (page as f64) / (page_count as f64);
        let position = |page| {
            json!({
                "href": "publication.pdf", "type": "application/pdf",
                "locations": {"position": page, "fragments": [format!("page={page}")],
                    "progression": 0, "totalProgression": percent(page)}
            })
        };
        call(
            &core,
            "PUT",
            &format!("{base}/progress"),
            json!({"locator": position(1), "totalProgression": percent(1), "updatedAt": t2}),
        );
        core.sync_now(false).unwrap();
        assert_eq!(other.json("GET", &format!("{base}/progress"), None).unwrap()["locator"], position(1));
        other
            .json(
                "PUT",
                &format!("{base}/progress"),
                Some(&json!({
                    "locator": position(2), "totalProgression": percent(2), "updatedAt": t2+5, "deviceId": other_device
                })),
            )
            .unwrap();
        core.sync_now(false).unwrap();
        assert_eq!(json(&call(&core, "GET", &format!("{base}/progress"), Value::Null))["locator"], position(2));
        let downloaded = call(&core, "POST", "/api/local/server/downloads", json!({"id": pdf_id}));
        assert_eq!(downloaded.status, 202, "{}", String::from_utf8_lossy(&downloaded.body));
        core.run_downloads();
        let detail = json(&call(&core, "GET", &base, Value::Null));
        let pdf_path = detail["file"]["path"].clone();
        assert!(pdf_path.as_str().unwrap().ends_with(".pdf"));
        assert_eq!(detail["pdfImport"]["state"], "pending");
        assert_eq!(detail["state"]["locator"], position(2));
        assert_eq!(
            call(&core, "DELETE", &format!("/api/local/server/downloads/{pdf_id}"), json!({"confirmPath": pdf_path}))
                .status,
            204
        );
    }

    // Import a renamed but byte-identical EPUB before sign-in. The catalog
    // links it to the server without downloading or replacing the file.
    let source = dir.join("Different Filename.epub");
    std::fs::write(&source, other.get(&format!("/api/books/{id}/file")).unwrap().body).unwrap();
    let linked = Core::new(Store::open(dir.join("linked-data"), dir.join("linked-cache")));
    let old_id = linked.store.add_file(&source, None).unwrap();
    call(&linked, "PUT", &format!("/api/books/{old_id}/state"), json!({"status":"want", "updatedAt":t2+10}));
    let login = call(
        &linked,
        "POST",
        "/api/local/server/sign-in",
        json!({"address":address, "username":user, "password":password}),
    );
    assert_eq!(login.status, 200, "{}", String::from_utf8_lossy(&login.body));
    let copies = json(&call(&linked, "GET", "/api/books?source=computer", Value::Null));
    assert_eq!(copies["total"], 1);
    assert_eq!(copies["items"][0]["id"], id.as_str());
    assert_eq!(copies["items"][0]["state"]["status"], "want");
    assert_eq!(call(&linked, "DELETE", &owned, json!({"confirmPath":source})).status, 400);
    assert!(source.is_file());
    call(&linked, "POST", "/api/local/server/sign-out", Value::Null);

    // Sign out revokes this computer's token.
    let token = core.server.client().unwrap();
    let r = call(&core, "POST", "/api/local/server/sign-out", Value::Null);
    assert_eq!(json(&r)["state"], "signed-out");
    assert!(token.json("GET", "/api/me", None).unwrap_err().signed_out());
    let local = json(&call(&core, "GET", "/api/books?source=server", Value::Null));
    assert_eq!(local["total"], 0, "no server books after signing out");
    let _ = other.json("POST", "/api/auth/logout", None);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn cancelling_a_transfer_discards_staging_without_importing() {
    use monterrey_core::{MemorySecrets, Secrets};
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::sync::mpsc;
    use std::time::Duration;

    const TRANSFER_BYTES: usize = 256 * 1024;
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir(&data).unwrap();
    std::fs::write(data.join("server.json"), serde_json::to_vec(&json!({
        "schemaVersion":1,
        "account":{"url":address,"name":"Slow fixture","username":"fixture","userId":1,"deviceId":2,"deviceName":"desktop"},
        "books":{"slow-book":{"summary":{"id":"slow-book","format":"epub","title":"Slow fixture","fileSize":TRANSFER_BYTES},"addedAt":1}}
    })).unwrap()).unwrap();
    let secrets = MemorySecrets::default();
    secrets.set(&format!("fixture@{address}"), "synthetic-credential").unwrap();
    let core = Core::with_secrets(Store::open(data.join("."), dir.path().join("cache")), Box::new(secrets));

    let (release, proceed) = mpsc::channel();
    let server = std::thread::spawn(move || {
        let (mut socket, _) = listener.accept().unwrap();
        socket.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        let mut input = BufReader::new(&mut socket);
        let mut request = String::new();
        input.read_line(&mut request).unwrap();
        assert!(request.starts_with("GET /api/books/slow-book/file "));
        let mut auth = false;
        loop {
            request.clear();
            if input.read_line(&mut request).unwrap() == 0 || request == "\r\n" {
                break;
            }
            auth |= request.trim().to_lowercase() == "authorization: bearer synthetic-credential";
        }
        assert!(auth);
        write!(socket, "HTTP/1.1 200 OK\r\nContent-Type: application/epub+zip\r\nContent-Length: {TRANSFER_BYTES}\r\nConnection: close\r\n\r\n").unwrap();
        socket.write_all(&vec![0x41; TRANSFER_BYTES / 2]).unwrap();
        if proceed.recv_timeout(Duration::from_secs(10)).is_ok() {
            let _ = socket.write_all(&vec![0x42; TRANSFER_BYTES / 2]);
        }
    });

    let queued = call(&core, "POST", "/api/local/server/downloads", json!({"id":"slow-book"}));
    assert_eq!(queued.status, 202);
    std::thread::scope(|scope| {
        let download = scope.spawn(|| core.run_downloads());
        let progress = "/api/local/server/downloads/slow-book/progress";
        let mut seen = Value::Null;
        for _ in 0..100 {
            seen = json(&call(&core, "GET", progress, Value::Null));
            if seen["received"].as_u64().is_some_and(|n| n > 0) {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        let cancel = call(&core, "POST", "/api/local/server/downloads/slow-book/cancel", Value::Null);
        let _ = release.send(());
        download.join().unwrap();
        assert_eq!(seen["active"], true);
        assert_eq!(seen["state"], "downloading");
        assert_eq!(seen["total"], TRANSFER_BYTES);
        assert!(seen["received"].as_u64().unwrap() < TRANSFER_BYTES as u64);
        assert_eq!(json(&cancel)["cancelling"], true);
        let after = json(&call(&core, "GET", progress, Value::Null));
        assert_eq!(after["active"], false);
        assert_eq!(after["state"], "none", "a cancelled book leaves the queue");
    });
    server.join().unwrap();
    assert!(core.store.book("slow-book").is_none());
    assert_eq!(std::fs::read_dir(data.join("downloads")).unwrap().count(), 0);
}

/// B14.2: an invite link makes a reader and signs this computer in, and what they may not
/// do is refused in words they can use.
#[test]
fn joining_with_an_invite_link() {
    let (Ok(address), Ok(admin), Ok(admin_password)) = (
        std::env::var("MONTERREY_TEST_SERVER"),
        std::env::var("MONTERREY_TEST_USER"),
        std::env::var("MONTERREY_TEST_PASSWORD"),
    ) else {
        eprintln!("skipped: set MONTERREY_TEST_SERVER, MONTERREY_TEST_USER and MONTERREY_TEST_PASSWORD");
        return;
    };
    let login = json!({"username": admin, "password": admin_password, "client": "device", "deviceName": "B14.2 test"});
    let reply = Client::new(&address, None).json("POST", "/api/auth/login", Some(&login)).unwrap();
    let admin = Client::new(&address, reply["token"].as_str().map(String::from));
    let made =
        admin.json("POST", "/api/admin/invites", Some(&json!({"note": "B14.2 test", "canDownload": false}))).unwrap();
    let link = format!("{address}{}", made["invite"].as_str().unwrap());
    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let join = |body: Value| call(&core, "POST", "/api/local/server/join", body);

    assert_eq!(join(json!({"link": "https://books.example.com"})).status, 400);
    let who = join(json!({"link": link}));
    assert_eq!((who.status, json(&who)["new"].as_bool()), (200, Some(true)));
    let user = format!("b142-{}", std::process::id());
    let password = "paper and ink and more";
    assert_eq!(join(json!({"link": link, "username": user, "password": "short"})).status, 400);
    let joined = join(json!({"link": link, "username": user, "password": password}));
    assert_eq!(joined.status, 200, "{}", json(&joined));
    assert_eq!(json(&joined)["account"]["username"], json!(user));
    let again = join(json!({"link": link, "username": "other", "password": password}));
    assert_eq!(again.status, 404);
    assert!(json(&again)["error"].as_str().unwrap().contains("invite has expired"));

    // Reading works; a download says why it doesn't.
    let books = json(&call(&core, "GET", "/api/books?limit=100", Value::Null));
    let id = books["items"].as_array().unwrap().iter().find(|b| b["format"] == "epub").unwrap()["id"].as_str().unwrap();
    assert_eq!(call(&core, "GET", &format!("/api/books/{id}/pub/manifest.json"), Value::Null).status, 200);
    call(&core, "POST", "/api/local/server/downloads", json!({"id": id}));
    core.run_downloads();
    let queue = json(&call(&core, "GET", "/api/local/server/downloads", Value::Null));
    assert!(queue["items"][0]["error"].as_str().unwrap().contains("can't download"), "{queue}");

    let users = admin.json("GET", "/api/admin/users", None).unwrap();
    let made = users.as_array().unwrap().iter().find(|u| u["username"] == json!(user)).unwrap();
    admin.json("DELETE", &format!("/api/admin/users/{}", made["id"]), None).unwrap();
}

/// B14.3: the server's provider, in the system's browser, which this test plays: it takes
/// the address it's given to a server with a provider that agrees at once.
#[test]
fn signing_in_with_the_browser() {
    use std::io::{Read, Write};
    // A server that knows who it is, and trades one code for a token.
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    let asked = std::sync::Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
    let heard = asked.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            let mut buf = vec![0u8; 8192];
            let mut request = String::new();
            loop {
                let n = stream.read(&mut buf).unwrap();
                request.push_str(&String::from_utf8_lossy(&buf[..n]));
                let done = request.split_once("\r\n\r\n").is_some_and(|(head, body)| {
                    let head = head.to_lowercase();
                    let length =
                        head.split("content-length: ").nth(1).and_then(|l| l.lines().next()?.trim().parse().ok());
                    body.len() >= length.unwrap_or(0)
                });
                if n == 0 || done {
                    break;
                }
            }
            let (status, body) = if request.starts_with("GET /api/info ") {
                ("200 OK", json!({"service": "monterrey", "version": "1", "singleSignOn": "Authentik"}))
            } else if request.starts_with("POST /api/auth/oidc/finish ") && request.contains("\"code\":\"right\"") {
                ("200 OK", json!({"token": "t", "user": {"id": 7, "username": "kit"}, "device": {"id": 3}}))
            } else if request.starts_with("POST /api/auth/oidc/finish ") {
                ("403 Forbidden", json!({"error": "The sign-in was cancelled."}))
            } else {
                ("404 Not Found", json!({"error": "not found"}))
            };
            heard.lock().unwrap().push(request);
            let body = body.to_string();
            let _ = write!(
                stream,
                "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            );
        }
    });
    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let options = call(&core, "POST", "/api/local/server/sign-in-options", json!({"address": address}));
    assert_eq!(json(&options)["singleSignOn"], json!("Authentik"));

    let body = json!({"address": address}).to_string();
    let challenge = std::sync::Mutex::new(String::new());
    let come_back = |code: &'static str| {
        let challenge = &challenge;
        move |url: &url::Url| {
            assert_eq!(url.path(), "/api/auth/oidc");
            let query: std::collections::HashMap<String, String> = url.query_pairs().into_owned().collect();
            *challenge.lock().unwrap() = query["challenge"].clone();
            let back = query["redirect"].clone();
            assert!(back.starts_with("http://127.0.0.1:"), "{back}");
            std::thread::spawn(move || {
                let base = back.trim_end_matches("/signed-in");
                assert_eq!(Client::new(base, None).get("/favicon.ico").unwrap().status, 404);
                let page = Client::new(base, None).get(&format!("/signed-in?code={code}")).unwrap();
                assert!(String::from_utf8_lossy(&page.body).contains("close this page"));
            });
            true
        }
    };
    let refused = core.browser_sign_in(body.as_bytes(), come_back("wrong"));
    assert_eq!((refused.status, json(&refused)["error"].as_str()), (403, Some("The sign-in was cancelled.")));
    let done = core.browser_sign_in(body.as_bytes(), come_back("right"));
    assert_eq!(json(&done)["account"]["username"], json!("kit"), "{}", json(&done));
    // The server is told the secret that the challenge was made from.
    let sent = asked.lock().unwrap().iter().rfind(|r| r.contains("\"right\"")).unwrap().clone();
    let sent: Value = serde_json::from_str(sent.split_once("\r\n\r\n").unwrap().1).unwrap();
    use base64::Engine;
    use sha2::Digest;
    let digest = sha2::Sha256::digest(sent["verifier"].as_str().unwrap());
    assert_eq!(*challenge.lock().unwrap(), base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(digest));

    // Cancelled here while the browser is open.
    std::thread::scope(|s| {
        let waiting = s.spawn(|| core.browser_sign_in(body.as_bytes(), |_| true));
        std::thread::sleep(std::time::Duration::from_millis(500));
        call(&core, "DELETE", "/api/local/server/browser-sign-in", Value::Null);
        assert_eq!(waiting.join().unwrap().status, 408);
    });
    assert_eq!(core.browser_sign_in(body.as_bytes(), |_| false).status, 500);
}

/// PAR-2: the account's password and devices from the Server page, and a sign-in the
/// server revokes. The test admin creates a user for it, so the other tests' sign-ins
/// aren't touched, and removes it afterwards.
#[test]
fn account_password_and_devices_on_the_server() {
    let (Ok(address), Ok(admin), Ok(admin_password)) = (
        std::env::var("MONTERREY_TEST_SERVER"),
        std::env::var("MONTERREY_TEST_USER"),
        std::env::var("MONTERREY_TEST_PASSWORD"),
    ) else {
        eprintln!("skipped: set MONTERREY_TEST_SERVER, MONTERREY_TEST_USER and MONTERREY_TEST_PASSWORD");
        return;
    };
    let login = json!({"username": admin, "password": admin_password, "client": "device", "deviceName": "PAR-2 test"});
    let reply = Client::new(&address, None).json("POST", "/api/auth/login", Some(&login)).unwrap();
    let admin = Client::new(&address, reply["token"].as_str().map(String::from));
    let user = format!("par2-{}", std::process::id());
    let password = format!("{user}-first-password");
    let created = admin
        .json("POST", "/api/admin/users", Some(&json!({"username": user, "password": password, "isAdmin": false})))
        .unwrap();
    let user_id = created["id"].as_i64().unwrap();
    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let sign_in = |password: &str| {
        call(
            &core,
            "POST",
            "/api/local/server/sign-in",
            json!({"address": address, "username": user, "password": password}),
        )
    };
    assert_eq!(sign_in(&password).status, 200);
    let device = |name: &str, password: &str| {
        let login =
            json!({"username": user, "password": password, "client": "device", "deviceName": name, "platform": "ios"});
        let reply = Client::new(&address, None).json("POST", "/api/auth/login", Some(&login)).unwrap();
        (reply["device"]["id"].as_i64().unwrap(), Client::new(&address, reply["token"].as_str().map(String::from)))
    };

    // Devices: this computer is marked, and another device can be signed out.
    let (ipad_id, ipad) = device("Test iPad", &password);
    let list = json(&call(&core, "GET", "/api/local/server/devices", Value::Null));
    let here = list.as_array().unwrap().iter().find(|d| d["current"] == true).expect("this computer").clone();
    assert!(list.as_array().unwrap().iter().any(|d| d["id"] == ipad_id && d["current"] == false), "{list}");
    for (id, name) in [(&here["id"], "Study computer"), (&json!(ipad_id), "Kitchen iPad")] {
        let r = call(&core, "PATCH", &format!("/api/local/server/devices/{id}"), json!({"name": format!(" {name} ")}));
        assert_eq!(r.status, 200);
        assert!(json(&r).as_array().unwrap().iter().any(|d| d["id"] == *id && d["name"] == name));
    }
    assert_eq!(json(&call(&core, "GET", "/api/local/server", Value::Null))["account"]["deviceName"], "Study computer");
    let r = call(&core, "PATCH", &format!("/api/local/server/devices/{ipad_id}"), json!({"name": " "}));
    assert_eq!(r.status, 400);
    let r = call(&core, "DELETE", &format!("/api/local/server/devices/{}", here["id"]), Value::Null);
    assert_eq!(r.status, 409, "this computer signs out with Sign out");
    let r = call(&core, "DELETE", &format!("/api/local/server/devices/{ipad_id}"), Value::Null);
    assert_eq!(r.status, 200);
    assert!(!json(&r).as_array().unwrap().iter().any(|d| d["id"] == ipad_id));
    assert!(ipad.json("GET", "/api/me", None).unwrap_err().signed_out());

    // Send to Kindle is the server's: its answers, and its refusals, come through.
    let r = call(&core, "PUT", "/api/me/kindle", json!({"address": "reader@example.com"}));
    assert_eq!(r.status, 400);
    let r = call(&core, "PUT", "/api/me/kindle", json!({"address": "reader@kindle.com"}));
    assert_eq!(json(&r)["address"], "reader@kindle.com");
    assert_eq!(json(&call(&core, "GET", "/api/me/kindle", Value::Null))["from"], "", "no mail server");
    let books = json(&call(&core, "GET", "/api/books", Value::Null));
    let epub = books["items"].as_array().unwrap().iter().find(|b| b["format"] == "epub").unwrap();
    let r = call(&core, "POST", &format!("/api/books/{}/kindle", epub["id"].as_str().unwrap()), Value::Null);
    assert_eq!(r.status, 409, "{}", String::from_utf8_lossy(&r.body));
    // So is AniList, which no admin set up there.
    let r = json(&call(&core, "GET", "/api/me/tracker", Value::Null));
    assert_eq!((&r["connectPage"], &r["name"]), (&json!(""), &json!("")));
    let r = core.handle(&Request { method: "GET", path: "/api/me/tracker/search", query: "q=a%20name", body: b"" });
    assert_eq!(r.status, 409, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(call(&core, "PUT", "/api/series/none/tracker", json!({"mediaId": 0})).status, 400);

    // Password: the current one is checked, other devices are signed out, this one stays in.
    let (_, ipad) = device("Test iPad", &password);
    let changed = format!("{password}-changed");
    let r = call(&core, "POST", "/api/local/server/password", json!({"current": "nope-nope-nope", "new": changed}));
    assert_eq!(r.status, 403);
    assert_eq!(json(&r)["error"], "The current password isn't right.");
    let r = call(&core, "POST", "/api/local/server/password", json!({"current": password, "new": changed}));
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(json(&r)["state"], "online");
    assert_eq!(json(&r)["account"]["deviceName"], "Study computer", "keeps the name it was given");
    assert!(ipad.json("GET", "/api/me", None).unwrap_err().signed_out());
    assert_eq!(call(&core, "GET", "/api/local/server/devices", Value::Null).status, 200);
    let r = call(&core, "POST", "/api/local/server/password", json!({"current": changed, "new": password}));
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));

    // Revoked from elsewhere: the sign-in expires, the server's books stay listed, and
    // signing in again carries on.
    let books = json(&call(&core, "GET", "/api/local/server", Value::Null))["books"].clone();
    let here = json(&call(&core, "GET", "/api/local/server/devices", Value::Null))
        .as_array()
        .unwrap()
        .iter()
        .find(|d| d["current"] == true)
        .unwrap()["id"]
        .as_i64()
        .unwrap();
    let (_, ipad) = device("Test iPad", &password);
    ipad.json("DELETE", &format!("/api/me/devices/{here}"), None).unwrap();
    let r = call(&core, "GET", "/api/local/server/devices", Value::Null);
    assert_eq!(r.status, 401);
    let status = json(&call(&core, "GET", "/api/local/server", Value::Null));
    assert_eq!(status["state"], "expired", "{status}");
    assert_eq!(status["account"]["username"], user.as_str());
    assert_eq!(status["books"], books);
    assert_eq!(json(&sign_in(&password))["state"], "online");
    call(&core, "POST", "/api/local/server/sign-out", Value::Null);
    admin.json("DELETE", &format!("/api/admin/users/{user_id}"), None).unwrap();
    let _ = ipad.json("POST", "/api/auth/logout", None);
    let _ = admin.json("POST", "/api/auth/logout", None);
}

/// Epic 10: series, saved filters, reviews, times read and reading lists travel both ways.
#[test]
fn series_and_personal_data_sync_with_a_server() {
    let (Ok(address), Ok(user), Ok(password)) = (
        std::env::var("MONTERREY_TEST_SERVER"),
        std::env::var("MONTERREY_TEST_USER"),
        std::env::var("MONTERREY_TEST_PASSWORD"),
    ) else {
        eprintln!("skipped: set MONTERREY_TEST_SERVER, MONTERREY_TEST_USER and MONTERREY_TEST_PASSWORD");
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let get = |url: &str| {
        let r = call(&core, "GET", url, Value::Null);
        assert_eq!(r.status, 200, "{url}: {}", json(&r));
        json(&r)
    };
    let send = |method: &str, url: &str, body: Value| {
        let r = call(&core, method, url, body);
        assert!(r.status < 300, "{method} {url}: {} {}", r.status, json(&r));
        json(&r)
    };
    // A filter made before signing in goes to the account; one for a folder here stays.
    let mark = now();
    let value = |query: &str| json!({"name": format!("Test {mark}"), "query": query, "series": false, "pinned": false});
    let (mine, here) = (format!("t{mark}"), format!("h{mark}"));
    send("PUT", &format!("/api/me/items/filter/{mine}"), json!({"updatedAt": now(), "value": value("status=want")}));
    send("PUT", &format!("/api/me/items/filter/{here}"), json!({"updatedAt": now(), "value": value("folder=abc")}));
    let account = json!({"address": address, "username": user, "password": password});
    send("POST", "/api/local/server/sign-in", account);
    let login = json!({"username": user, "password": password, "client": "device", "deviceName": "Test iPad", "platform": "ios"});
    let other = Client::new(&address, None).json("POST", "/api/auth/login", Some(&login)).unwrap();
    let other_device = other["device"]["id"].as_i64().unwrap();
    let other = Client::new(&address, other["token"].as_str().map(String::from));
    let theirs = |url: &str| other.json("GET", url, None).unwrap();
    let ids = |items: &Value| -> Vec<String> {
        items.as_array().unwrap().iter().map(|i| i["id"].as_str().unwrap().to_string()).collect()
    };
    core.sync_now(true).unwrap();
    let filters = ids(&theirs("/api/me/items?kind=filter"));
    assert!(filters.contains(&mine) && !filters.contains(&here), "{filters:?}");

    // The same series, in the same order, as the server's own answer.
    let list = theirs("/api/series?sort=title&limit=500");
    assert_eq!(ids(&get("/api/series?sort=title&limit=500")["items"]), ids(&list["items"]));
    let series = list["items"].as_array().unwrap().iter().find(|s| s["books"].as_i64() > Some(2)).expect("a series");
    let url = format!("/api/series/{}", series["id"].as_str().unwrap());
    let (ours, server) = (get(&url), theirs(&url));
    for key in ["name", "kind", "books", "finished", "readingDirection", "firstYear", "library", "libraryId"] {
        assert_eq!(ours[key], server[key], "{key}");
    }
    let order = ids(&ours["items"]);
    assert_eq!(order, ids(&server["items"]));
    for role in ["author", "genre", "publisher"] {
        assert_eq!(
            get(&format!("/api/browse/{role}"))["items"],
            theirs(&format!("/api/browse/{role}"))["items"],
            "{role}"
        );
    }

    // Marked, rated and timed here; seen there.
    let book = format!("/api/books/{}", order[0]);
    send("PUT", &format!("{book}/review"), json!({"rating": 3, "text": "From the desktop", "updatedAt": now()}));
    send(
        "PUT",
        &format!("{book}/readings/r{mark}"),
        json!({"startedAt": 1000, "finishedAt": 2000, "updatedAt": now()}),
    );
    let day = chrono::Local::now().date_naive().to_string();
    let before = get("/api/me/stats")["total"]["seconds"].as_i64().unwrap();
    send("PUT", &format!("{book}/sessions/s{mark}"), json!({"day": day, "seconds": 60, "pages": 3}));
    assert_eq!(get("/api/me/stats")["total"]["seconds"], before + 60);
    core.sync_now(true).unwrap();
    assert_eq!(get("/api/me/stats")["total"]["seconds"], before + 60, "sending it doesn't count it twice");
    let diary = theirs(&format!("{book}/diary"));
    assert_eq!(diary[0]["value"]["text"], "From the desktop");
    assert!(ids(&diary).contains(&format!("r{mark}")), "{diary}");
    assert_eq!(theirs("/api/me/stats")["total"]["seconds"], before + 60);

    // Rated there and a filter taken away there; seen here.
    let later = now() + 1;
    other
        .json(
            "PUT",
            &format!("{book}/review"),
            Some(&json!({"rating": 5, "text": "From the iPad", "updatedAt": later})),
        )
        .unwrap();
    let gone = json!({"deleted": true, "updatedAt": later});
    other.json("PUT", &format!("/api/me/items/filter/{mine}"), Some(&gone)).unwrap();
    core.sync_now(true).unwrap();
    assert_eq!(get(&format!("{book}/diary"))[0]["value"]["rating"], 5);
    let filters = ids(&get("/api/me/items?kind=filter"));
    assert!(filters.contains(&here) && !filters.contains(&mine), "{filters:?}");

    // A list of the server's books is kept there, and read here when it can't be reached.
    let entries: Vec<Value> = order.iter().take(3).rev().map(|id| json!({"bookId": id})).collect();
    let made = send("POST", "/api/lists", json!({"name": "Backwards", "entries": entries}));
    assert_eq!((made["local"].as_bool(), made["books"].as_i64()), (Some(false), Some(3)));
    let list = format!("/api/lists/{}", made["id"].as_str().unwrap());
    assert_eq!(theirs(&list)["items"][0]["bookId"], order[2]);
    other.json("PATCH", &list, Some(&json!({"name": "Forwards"}))).unwrap();
    send("POST", "/api/local/server/sync", Value::Null);
    assert_eq!(get(&list)["name"], "Forwards");
    let next = get(&format!("/api/books/{}/next?list={}", order[2], made["id"].as_str().unwrap()));
    assert_eq!(next["next"]["id"], order[1]);

    // Tidy up on the server, and sign out.
    send("DELETE", &list, Value::Null);
    assert!(other.json("GET", &list, None).is_err());
    let at = now().max(later + 1);
    other.json("PUT", &format!("{book}/review"), Some(&json!({"rating": 0, "text": "", "updatedAt": at}))).unwrap();
    other.json("PUT", &format!("{book}/readings/r{mark}"), Some(&json!({"deleted": true, "updatedAt": at}))).unwrap();
    other.json("DELETE", &format!("/api/me/devices/{other_device}"), None).unwrap();
    send("POST", "/api/local/server/sign-out", Value::Null);
}

#[test]
fn private_books_are_hidden_until_the_pin() {
    let (Ok(address), Ok(admin), Ok(admin_password)) = (
        std::env::var("MONTERREY_TEST_SERVER"),
        std::env::var("MONTERREY_TEST_USER"),
        std::env::var("MONTERREY_TEST_PASSWORD"),
    ) else {
        eprintln!("skipped: set MONTERREY_TEST_SERVER, MONTERREY_TEST_USER and MONTERREY_TEST_PASSWORD");
        return;
    };
    let login = json!({"username": admin, "password": admin_password, "client": "device", "deviceName": "B14.10 test"});
    let reply = Client::new(&address, None).json("POST", "/api/auth/login", Some(&login)).unwrap();
    let admin = Client::new(&address, reply["token"].as_str().map(String::from));
    let user = format!("private-{}", std::process::id());
    let password = format!("{user}-password");
    let account = json!({"username": user, "password": password, "isAdmin": false});
    let user_id = admin.json("POST", "/api/admin/users", Some(&account)).unwrap()["id"].as_i64().unwrap();
    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let signed = call(
        &core,
        "POST",
        "/api/local/server/sign-in",
        json!({"address": address, "username": user, "password": password}),
    );
    assert_eq!(signed.status, 200);

    let total = || json(&call(&core, "GET", "/api/books?limit=500", Value::Null))["total"].as_u64().unwrap();
    let all = total();
    let list = json(&call(&core, "GET", "/api/books?sort=title&limit=500", Value::Null));
    // A book whose title no other has, to look for in what's listed.
    let book = list["items"].as_array().unwrap().iter().find(|b| b["format"] == "epub").unwrap().clone();
    let id = book["id"].as_str().unwrap();
    call(&core, "PUT", &format!("/api/books/{id}/state"), json!({"status": "finished"}));
    let entries = json!([{"bookId": id, "series": "Kept quiet", "number": "4"}]);
    let made = json(&call(&core, "POST", "/api/lists", json!({"name": "Mine", "entries": entries})));
    let mine = format!("/api/lists/{}", made["id"].as_str().unwrap());

    let state = || json(&call(&core, "GET", "/api/me/private", Value::Null));
    assert_eq!(state(), json!({"on": false, "unlocked": false}));
    assert_eq!(call(&core, "PATCH", "/api/me/private", json!({"private": true, "books": [id]})).status, 409);
    assert_eq!(call(&core, "PUT", "/api/me/private", json!({"new": "2468"})).status, 200);
    assert_eq!(call(&core, "PATCH", "/api/me/private", json!({"private": true, "books": [id]})).status, 200);
    assert_eq!(state(), json!({"on": true, "unlocked": true, "books": [id], "libraries": []}));
    assert_eq!(total(), all);
    let note = json!({"kind": "pageNote", "note": "Kept quiet", "createdAt": 1, "updatedAt": 1,
        "locator": {"href": "1", "type": "image/png", "locations": {"position": 1}}});
    assert_eq!(call(&core, "PUT", &format!("/api/books/{id}/marks/quiet"), note).status, 200);
    let notes = String::from_utf8(call(&core, "GET", "/api/notes", Value::Null).body).unwrap();
    assert!(notes.contains("Kept quiet"), "{notes}");
    // The notes folder leaves it out all the same, since a file can't be locked.
    assert!(core.private_ids().contains(id));

    call(&core, "POST", "/api/me/private/lock", Value::Null);
    assert!(core.private_ids().contains(id));
    assert_eq!(state(), json!({"on": true, "unlocked": false}));
    assert_eq!(total(), all - 1);
    // A sync, which asks for everything, brings nothing back and loses nothing.
    core.sync_now(true).unwrap();
    for path in [
        "/api/home",
        "/api/home/shelves",
        "/api/books?limit=500",
        "/api/series",
        "/api/browse/author",
        "/api/me/history?of=all",
        "/api/me/stats",
        "/api/lists",
        "/api/notes",
        mine.as_str(),
    ] {
        let body = String::from_utf8(call(&core, "GET", path, Value::Null).body).unwrap();
        assert!(!body.contains(id) || path == mine, "{path}: {body}");
        assert!(!body.contains("Kept quiet"), "{path}: {body}");
    }
    assert_eq!(call(&core, "GET", &format!("/api/books/{id}"), Value::Null).status, 200);
    let shown = json(&call(&core, "GET", &mine, Value::Null));
    assert_eq!(shown["items"][0]["series"], "A private book");
    assert_eq!(
        call(&core, "PATCH", &mine, json!({"entries": [{"bookId": id, "series": "A private book"}]})).status,
        200
    );

    assert_eq!(call(&core, "PATCH", "/api/me/private", json!({"private": false, "books": [id]})).status, 403);
    assert_eq!(call(&core, "POST", "/api/me/private/unlock", json!({"pin": "0000"})).status, 403);
    assert_eq!(total(), all - 1);
    assert_eq!(call(&core, "POST", "/api/me/private/unlock", json!({"pin": "2468"})).status, 200);
    assert_eq!(total(), all);
    assert_eq!(json(&call(&core, "GET", &mine, Value::Null))["items"][0]["series"], "Kept quiet");

    let off = call(&core, "POST", "/api/me/private/off", json!({"password": password}));
    assert_eq!(json(&off), json!({"on": false, "unlocked": false}));
    assert_eq!(total(), all);
    admin.json("DELETE", &format!("/api/admin/users/{user_id}"), None).unwrap();
}

/// B12.5: two accounts signed in at once, each with its own books, shelves, downloads and
/// unsent changes. `MONTERREY_TEST_SERVER_2` is another server with the same administrator.
#[test]
fn several_servers() {
    let (Ok(address), Ok(second), Ok(admin), Ok(admin_password)) = (
        std::env::var("MONTERREY_TEST_SERVER"),
        std::env::var("MONTERREY_TEST_SERVER_2"),
        std::env::var("MONTERREY_TEST_USER"),
        std::env::var("MONTERREY_TEST_PASSWORD"),
    ) else {
        eprintln!("skipped: set MONTERREY_TEST_SERVER, MONTERREY_TEST_SERVER_2 and the test user");
        return;
    };
    // A reader of its own on both, so the other tests' reading isn't touched.
    let user = format!("several-{}", std::process::id());
    let password = format!("{user}-password");
    let admins = [&address, &second].map(|address| {
        let login = json!({"username": admin, "password": admin_password, "client": "device", "deviceName": "Test admin", "platform": "ios"});
        let reply = Client::new(address, None).json("POST", "/api/auth/login", Some(&login)).unwrap();
        let client = Client::new(address, reply["token"].as_str().map(String::from));
        let libraries: Vec<Value> = client.json("GET", "/api/libraries", None).unwrap().as_array().unwrap().iter().map(|l| l["id"].clone()).collect();
        let new = json!({"username": user, "password": password, "isAdmin": false, "libraryIds": libraries});
        let id = client.json("POST", "/api/admin/users", Some(&new)).unwrap()["id"].clone();
        (client, id)
    });
    let dir = tempfile::tempdir().unwrap();
    let open = || Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
    let core = open();
    let status = |core: &Core| json(&call(core, "GET", "/api/local/server", Value::Null));
    let sign_in = |core: &Core, address: &str, name: &str| {
        let login = json!({"address": address, "name": name, "username": user, "password": password});
        let r = call(core, "POST", "/api/local/server/sign-in", login);
        assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
        json(&r)
    };
    let elsewhere = |address: &str| {
        let login = json!({"username": user, "password": password, "client": "device", "deviceName": "Test iPad", "platform": "ios"});
        let reply = Client::new(address, None).json("POST", "/api/auth/login", Some(&login)).unwrap();
        Client::new(address, reply["token"].as_str().map(String::from))
    };
    let shelf = |core: &Core, name: &str| {
        let value = json!({"value": {"name": name, "query": "q=x"}, "updatedAt": now()});
        assert!(call(core, "PUT", &format!("/api/me/items/filter/{name}"), value).status < 300);
    };
    let shelves = |core: &Core| {
        let items = json(&call(core, "GET", "/api/me/items", Value::Null));
        let mut ids: Vec<String> =
            items.as_array().unwrap().iter().map(|i| i["id"].as_str().unwrap().to_string()).collect();
        ids.retain(|id| ["home", "friend"].contains(&id.as_str()));
        ids
    };

    // A book downloaded from the first server, and a shelf there.
    sign_in(&core, &address, "Home");
    shelf(&core, "home");
    let list = json(&call(&core, "GET", "/api/books?source=server&limit=500", Value::Null));
    let find = |list: &Value| {
        let id = list["items"].as_array().unwrap().iter().find(|b| b["format"] == "epub").unwrap()["id"].clone();
        id.as_str().unwrap().to_string()
    };
    let mine = find(&list);
    assert_eq!(call(&core, "POST", "/api/local/server/downloads", json!({"id": mine})).status, 202);
    core.run_downloads();
    core.sync_now(true).unwrap();
    assert_eq!(status(&core)["downloaded"], 1);

    // Private on the first server (B14.10): it stays out of sight on the second too.
    let pin = json!({"new": "2468", "pin": "2468"});
    assert_eq!(call(&core, "PUT", "/api/me/private", pin.clone()).status, 200);
    let hide = |core: &Core, private: bool| {
        assert_eq!(call(core, "PATCH", "/api/me/private", json!({"private": private, "books": [mine]})).status, 200);
    };
    hide(&core, true);
    let lists = |core: &Core| {
        let list = json(&call(core, "GET", "/api/books?limit=500", Value::Null));
        list["items"].as_array().unwrap().iter().any(|b| b["id"] == mine.as_str())
    };
    assert!(lists(&core), "unlocked");

    // The second server's books come in place of the first's, whose download can still be read.
    let there = sign_in(&core, &second, "Friend");
    assert_eq!(there["account"]["name"], "Friend");
    assert_eq!(there["others"][0]["name"], "Home");
    assert_eq!(there["downloaded"], 0, "the download is the other server's");
    assert_eq!(shelves(&core), Vec::<String>::new(), "shelves stay with their server");
    assert!(!lists(&core), "private to the other account");
    shelf(&core, "friend");
    let theirs = find(&json(&call(&core, "GET", "/api/books?source=server&limit=500", Value::Null)));
    assert_ne!(mine, theirs);
    assert_eq!(call(&core, "GET", &format!("/api/books/{mine}/pub/manifest.json"), Value::Null).status, 200);
    let read = |core: &Core, id: &str, at: i64| {
        let locator = json!({"href": "a.xhtml", "type": "application/xhtml+xml", "locations": {"position": 1}});
        let body = json!({"locator": locator, "totalProgression": 0.2, "updatedAt": at});
        assert_eq!(call(core, "PUT", &format!("/api/books/{id}/progress"), body).status, 200);
    };
    let at = now() + 5000;
    read(&core, &mine, at);
    read(&core, &theirs, at + 1);
    assert_eq!(status(&core)["others"][0]["pending"], 1, "waits for its own server");
    assert_eq!(status(&core)["pending"], 1);
    core.sync_now(true).unwrap();
    assert_eq!(status(&core)["others"][0]["pending"], 0, "and is sent without switching");
    let place = |server: &Client, id: &str| server.json("GET", &format!("/api/books/{id}/progress"), None);
    let (home, friend) = (elsewhere(&address), elsewhere(&second));
    assert_eq!(place(&home, &mine).unwrap()["progressUpdatedAt"], at);
    assert_eq!(place(&friend, &theirs).unwrap()["progressUpdatedAt"], at + 1);
    let there = friend.json("GET", "/api/me/items", None).unwrap();
    assert!(!there.as_array().unwrap().iter().any(|i| i["id"] == "home"), "{there}");

    // Unsent changes outlast switching and a restart (its keychain is forgotten here).
    read(&core, &theirs, at + 10);
    let key = status(&core)["others"][0]["key"].clone();
    let back = json(&call(&core, "POST", "/api/local/server/switch", json!({"key": key})));
    assert_eq!(back["account"]["name"], "Home");
    assert_eq!(back["others"][0]["pending"], 1);
    assert_eq!(back["downloaded"], 1);
    assert_eq!(shelves(&core), ["home"]);
    assert!(!lists(&core), "locked again");
    assert_eq!(call(&core, "PUT", "/api/me/private", pin).status, 200);
    assert!(lists(&core));
    hide(&core, false);
    assert_eq!(call(&core, "POST", "/api/local/server/switch", json!({"key": "nobody"})).status, 404);
    drop(core);
    let core = open();
    assert_eq!(status(&core)["state"], "expired");
    assert_eq!(status(&core)["others"][0]["pending"], 1);
    let again = sign_in(&core, &second, "Friend");
    assert_eq!(again["others"][0]["name"], "Home", "{again}");
    core.sync_now(true).unwrap();
    assert_eq!(shelves(&core), ["friend"]);
    assert_eq!(place(&friend, &theirs).unwrap()["progressUpdatedAt"], at + 10);

    // Signing out goes back to the other one.
    let left = json(&call(&core, "POST", "/api/local/server/sign-out", Value::Null));
    assert_eq!((&left["account"]["name"], &left["others"]), (&json!("Home"), &json!([])));
    let left = json(&call(&core, "POST", "/api/local/server/sign-out", Value::Null));
    assert_eq!(left["state"], "signed-out");
    for (client, id) in admins {
        client.json("DELETE", &format!("/api/admin/users/{id}"), None).unwrap();
        let _ = client.json("POST", "/api/auth/logout", None);
    }
}
