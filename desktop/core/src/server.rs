//! D2: a Monterrey server beside the local library.
//!
//! - **Sign-in** uses the device flow (`client: "device"`) like the apps; the
//!   token goes to the OS keychain through [`Secrets`], never to a file.
//! - **The server's books** are listed with the local ones. A book on the server
//!   only is read through the server (manifest, resources, comic pages), or
//!   downloaded to read offline. Books have the same id everywhere (the content
//!   fingerprint), so a local copy of a server book is the same book.
//! - **Sync** follows the apps (app/lib/data/sync_client.dart): reading changes
//!   to books the server has go into a queue (kept in `server.json`) and are sent
//!   when the server is reachable; the server's change feed (`/api/sync`) is
//!   applied to the local state. Every value carries its own clock, and the
//!   newer write wins on both sides. Books only on this computer are never sent.
//!
//! State lives in `server.json` in the data folder: the account (no secret), the
//! server's book list, the queue and the feed cursor.

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::api::{Core, Response};
use crate::discovery::Discovery;
use crate::model::{Book, Kind};
use crate::remote::{Client, Error, address_label, device_name, platform, server_address};
use crate::util::{fingerprint, now_ms, sort_title};

/// Where the device token is kept: the OS keychain in the app, memory in tests.
pub trait Secrets: Send + Sync {
    fn get(&self, key: &str) -> Option<String>;
    fn set(&self, key: &str, secret: &str) -> Result<(), String>;
    fn delete(&self, key: &str);
}

/// Keeps secrets for this run only.
#[derive(Default)]
pub struct MemorySecrets(Mutex<HashMap<String, String>>);

impl Secrets for MemorySecrets {
    fn get(&self, key: &str) -> Option<String> {
        self.0.lock().ok()?.get(key).cloned()
    }
    fn set(&self, key: &str, secret: &str) -> Result<(), String> {
        self.0.lock().map_err(|e| e.to_string())?.insert(key.into(), secret.into());
        Ok(())
    }
    fn delete(&self, key: &str) {
        if let Ok(mut m) = self.0.lock() {
            m.remove(key);
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Account {
    /// Normalized address, e.g. "http://192.168.1.10:8080".
    pub url: String,
    pub name: String,
    pub username: String,
    pub user_id: i64,
    /// The server's id for this device's token (sent with positions).
    pub device_id: i64,
    pub device_name: String,
}

impl Account {
    fn key(&self) -> String {
        format!("{}@{}", self.username, self.url)
    }
}

/// A book in the server's library, as its list returns it (without the state).
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteBook {
    pub summary: Value,
    /// When this computer first saw it (the server's list has no date).
    pub added_at: i64,
    /// The last book detail fetched, for showing it offline.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<Value>,
}

/// A reading change waiting for the server.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Change {
    /// progress, status, opened, highlight or collection.
    pub kind: String,
    pub book_id: String,
    /// The highlight id or collection name; empty for the others.
    #[serde(default)]
    pub id: String,
    pub updated_at: i64,
    pub value: Value,
    #[serde(default)]
    pub attempts: u32,
    #[serde(default)]
    pub retry_at: i64,
}

impl Change {
    pub fn new(kind: &str, book_id: &str, id: &str, updated_at: i64, value: Value) -> Self {
        Self { kind: kind.into(), book_id: book_id.into(), id: id.into(), updated_at, value, attempts: 0, retry_at: 0 }
    }
    fn same_key(&self, other: &Change) -> bool {
        self.kind == other.kind && self.book_id == other.book_id && self.id == other.id
    }
}

#[derive(Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ServerFile {
    #[serde(default)]
    account: Option<Account>,
    #[serde(default)]
    cursor: i64,
    #[serde(default)]
    synced_at: i64,
    #[serde(default)]
    library_at: i64,
    #[serde(default)]
    books: BTreeMap<String, RemoteBook>,
    #[serde(default)]
    outbox: Vec<Change>,
}

/// Runtime state that isn't saved.
#[derive(Default)]
struct Live {
    token: Option<String>,
    /// The server refused the token: sign in again.
    expired: bool,
    online: Option<bool>,
    error: String,
    failures: u32,
    progress_sent: HashMap<String, i64>,
    speed: Vec<Value>,
    wake: bool,
    flush: bool,
    keychain_error: String,
}

/// Positions are sent at most this often per book (unless flushed).
const PROGRESS_INTERVAL: i64 = 10_000;
/// The server's change feed is checked this often while the app is open.
const POLL: Duration = Duration::from_secs(30);
/// The server's book list is refreshed this often.
const LIBRARY_MAX_AGE: i64 = 5 * 60_000;

pub struct Server {
    path: PathBuf,
    downloads: PathBuf,
    file: Mutex<ServerFile>,
    live: Mutex<Live>,
    wake: Condvar,
    secrets: Box<dyn Secrets>,
    sync_lock: Mutex<()>,
    notify: Mutex<Option<Box<dyn Fn() + Send + Sync>>>,
    pub discovery: Discovery,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

impl Server {
    pub fn open(data_dir: &Path, secrets: Box<dyn Secrets>) -> Self {
        let path = data_dir.join("server.json");
        let file: ServerFile = fs::read(&path).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        let token = file.account.as_ref().and_then(|a| secrets.get(&a.key()));
        let expired = file.account.is_some() && token.is_none();
        Self {
            path,
            downloads: data_dir.join("downloads"),
            file: Mutex::new(file),
            live: Mutex::new(Live { token, expired, ..Live::default() }),
            wake: Condvar::new(),
            secrets,
            sync_lock: Mutex::new(()),
            notify: Mutex::new(None),
            discovery: Discovery::default(),
        }
    }

    /// Called after a sync brought changes or new books (the app tells the page).
    pub fn set_notify(&self, f: Box<dyn Fn() + Send + Sync>) {
        *lock(&self.notify) = Some(f);
    }

    fn notify(&self) {
        if let Some(f) = lock(&self.notify).as_ref() {
            f();
        }
    }

    fn update<R>(&self, f: impl FnOnce(&mut ServerFile) -> R) -> R {
        let mut file = lock(&self.file);
        let out = f(&mut file);
        if let Ok(bytes) = serde_json::to_vec(&*file) {
            let tmp = self.path.with_extension("json.tmp");
            if fs::write(&tmp, bytes).is_ok() {
                let _ = fs::rename(&tmp, &self.path);
            }
        }
        out
    }

    pub fn account(&self) -> Option<Account> {
        lock(&self.file).account.clone()
    }

    pub fn downloads_dir(&self) -> &Path {
        &self.downloads
    }

    /// A client for the signed-in account, unless the sign-in has expired.
    pub fn client(&self) -> Option<Client> {
        let account = self.account()?;
        let live = lock(&self.live);
        let token = live.token.clone().filter(|_| !live.expired)?;
        Some(Client::new(&account.url, Some(token)))
    }

    pub fn remote_book(&self, id: &str) -> Option<RemoteBook> {
        lock(&self.file).books.get(id).cloned()
    }

    pub fn remote_books(&self) -> BTreeMap<String, RemoteBook> {
        lock(&self.file).books.clone()
    }

    pub fn on_server(&self, id: &str) -> bool {
        lock(&self.file).books.contains_key(id)
    }

    /// Queues a change for a book the server has (others stay on this computer).
    pub fn enqueue(&self, change: Change) {
        let queued = self.update(|f| {
            if f.account.is_none() || !f.books.contains_key(&change.book_id) {
                return false;
            }
            match f.outbox.iter_mut().find(|c| c.same_key(&change)) {
                Some(old) if old.updated_at >= change.updated_at => return false,
                Some(old) => *old = change,
                None => f.outbox.push(change),
            }
            true
        });
        if queued {
            self.wake(false);
        }
    }

    /// Reading speed samples go along with the next sync (best effort).
    pub fn add_speed_samples(&self, samples: Value) {
        if self.client().is_some() {
            lock(&self.live).speed.push(samples);
        }
    }

    /// Asks the sync thread to run now; `flush` also sends throttled positions.
    pub fn wake(&self, flush: bool) {
        let mut live = lock(&self.live);
        live.wake = true;
        live.flush |= flush;
        self.wake.notify_all();
    }

    /// Waits for a wake-up or the timeout; returns whether to flush.
    fn wait(&self, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        let mut live = lock(&self.live);
        while !live.wake {
            let now = Instant::now();
            if now >= deadline {
                break;
            }
            live = self.wake.wait_timeout(live, deadline - now).map(|(g, _)| g).unwrap_or_else(|e| e.into_inner().0);
        }
        live.wake = false;
        std::mem::take(&mut live.flush)
    }

    /// When to sync next: soon for throttled or retried changes, else the poll.
    fn next_delay(&self, ok: bool) -> Duration {
        let failures = lock(&self.live).failures;
        if !ok && failures > 0 {
            return Duration::from_secs((2u64 << failures.min(8)).min(300));
        }
        let now = now_ms();
        let live = lock(&self.live);
        let soonest = lock(&self.file)
            .outbox
            .iter()
            .map(|c| {
                let sent = if c.kind == "progress" {
                    live.progress_sent.get(&c.book_id).map_or(0, |t| t + PROGRESS_INTERVAL)
                } else {
                    0
                };
                c.retry_at.max(sent)
            })
            .min();
        match soonest {
            Some(at) => Duration::from_millis((at - now).clamp(500, POLL.as_millis() as i64) as u64),
            None => POLL,
        }
    }

    /// Records how a sync went.
    fn record(&self, result: &Result<(), Error>) {
        let mut live = lock(&self.live);
        match result {
            Ok(()) => {
                live.online = Some(true);
                live.error.clear();
                live.failures = 0;
            }
            Err(e) if e.signed_out() => {
                live.expired = true;
                live.online = Some(true);
                live.error = "The server signed this computer out. Sign in again to keep syncing.".into();
            }
            Err(e) => {
                live.online = Some(matches!(e, Error::Status(..)));
                live.error = e.message();
                live.failures += 1;
            }
        }
    }

    /// Account, connection and queue, for the Server page.
    pub fn status(&self, downloaded: usize) -> Value {
        let file = lock(&self.file);
        let live = lock(&self.live);
        let state = match (&file.account, live.expired, live.online) {
            (None, ..) => "signed-out",
            (Some(_), true, _) => "expired",
            (Some(_), false, Some(true)) => "online",
            (Some(_), false, Some(false)) => "offline",
            (Some(_), false, None) => "connecting",
        };
        json!({
            "state": state,
            "account": file.account.as_ref().map(|a| json!({
                "address": a.url, "label": address_label(&a.url), "name": a.name,
                "username": a.username, "deviceName": a.device_name,
            })),
            "lastSyncedAt": file.synced_at,
            "pending": file.outbox.len(),
            "books": file.books.len(),
            "downloaded": downloaded,
            "error": live.error,
            "keychainError": live.keychain_error,
        })
    }
}

/// A server book as a library [`Book`], for listing beside local ones.
pub fn remote_as_book(id: &str, rb: &RemoteBook) -> Book {
    let s = &rb.summary;
    let text = |k: &str| s[k].as_str().unwrap_or("").to_string();
    let cover_version = s["cover"]["small"]
        .as_str()
        .and_then(|u| u.split("v=").nth(1))
        .and_then(|v| i64::from_str_radix(v.split('&').next().unwrap_or(""), 36).ok())
        .unwrap_or(0);
    let title = text("title");
    Book {
        id: id.to_string(),
        path: PathBuf::new(),
        kind: if s["format"] == "epub" { Kind::Epub } else { Kind::Cbz },
        fingerprint: String::new(),
        size: 0,
        mtime: 0,
        added_at: rb.added_at,
        updated_at: cover_version,
        extract_version: 0,
        folder: None,
        sort_title: sort_title(&title),
        title,
        subtitle: text("subtitle"),
        authors: s["authors"]
            .as_array()
            .map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect())
            .unwrap_or_default(),
        series: text("series"),
        series_index: s["seriesIndex"].as_f64(),
        year: s["year"].as_i64(),
        language: String::new(),
        publisher: String::new(),
        description: String::new(),
        identifiers: Vec::new(),
        reading_direction: if s["readingDirection"] == "rtl" { "rtl".into() } else { "ltr".into() },
        page_count: s["pageCount"].as_u64().unwrap_or(0) as usize,
        word_count: 0,
        has_cover: !s["cover"].is_null(),
        spine: Vec::new(),
        toc: Vec::new(),
        pages: Vec::new(),
        remote: true,
        server_id: Some(id.to_string()),
        local_id: id.to_string(),
    }
}

/// The request that sends a queued change.
fn request_for(c: &Change, device_id: i64) -> (&'static str, String, Value) {
    let book = format!("/api/books/{}", c.book_id);
    let mut body = c.value.clone();
    if !body.is_object() {
        body = json!({});
    }
    body["updatedAt"] = json!(c.updated_at);
    match c.kind.as_str() {
        "progress" => {
            if device_id > 0 {
                body["deviceId"] = json!(device_id);
            }
            ("PUT", format!("{book}/progress"), body)
        }
        "highlight" => ("PUT", format!("{book}/highlights/{}", c.id), body),
        "collection" => (
            "PUT",
            format!("{book}/collection"),
            json!({
                "name": c.id, "deleted": c.value["deleted"].as_bool().unwrap_or(false), "updatedAt": c.updated_at,
            }),
        ),
        // status and opened
        _ => ("PUT", format!("{book}/state"), body),
    }
}

fn retry_delay(attempts: u32) -> i64 {
    ((2i64 << attempts.min(8)) * 1000).min(300_000)
}

impl Core {
    /// Starts the background sync (runs for the life of the app).
    pub fn start_sync(self: &std::sync::Arc<Self>) {
        let core = self.clone();
        std::thread::spawn(move || {
            let mut delay = Duration::from_millis(500);
            loop {
                let flush = core.server.wait(delay);
                let ok = core.sync_now(flush).is_ok();
                delay = core.server.next_delay(ok);
            }
        });
    }

    /// One sync: refresh the book list if stale, send the queue, apply the feed,
    /// and reconcile reading settings. Errors leave the queue for next time.
    pub fn sync_now(&self, flush: bool) -> Result<(), String> {
        let _one = lock(&self.server.sync_lock);
        let Some(client) = self.server.client() else { return Ok(()) };
        let result = self.sync_with(&client, flush);
        self.server.record(&result);
        if let Err(e) = &result
            && e.signed_out()
        {
            self.forget_token();
        }
        result.map_err(|e| e.message())
    }

    fn sync_with(&self, c: &Client, flush: bool) -> Result<(), Error> {
        let mut changed = false;
        let stale = now_ms() - lock(&self.server.file).library_at > LIBRARY_MAX_AGE;
        if stale {
            changed |= self.refresh_library(c)?;
        }
        self.push(c, flush)?;
        changed |= self.pull(c)?;
        changed |= self.sync_settings(c)?;
        let speed: Vec<Value> = std::mem::take(&mut lock(&self.server.live).speed);
        for samples in speed {
            let _ = c.json("POST", "/api/me/reading-speed", Some(&samples));
        }
        self.server.update(|f| f.synced_at = now_ms());
        if changed {
            self.server.notify();
        }
        Ok(())
    }

    /// Reloads the server's book list. Returns whether it changed.
    fn refresh_library(&self, c: &Client) -> Result<bool, Error> {
        let mut items: Vec<Value> = Vec::new();
        let mut cursor = String::new();
        loop {
            let mut path = "/api/books?sort=added&limit=500".to_string();
            if !cursor.is_empty() {
                path.push_str(&format!("&cursor={}", crate::util::encode_query(&cursor)));
            }
            let page = c.json("GET", &path, None)?;
            items.extend(page["items"].as_array().cloned().unwrap_or_default());
            let next = page["nextCursor"].as_str().unwrap_or("").to_string();
            if next.is_empty() || next == cursor {
                break;
            }
            cursor = next;
        }
        // PDFs are read in the web and the app; this reader doesn't open them.
        items.retain(|item| matches!(item["format"].as_str(), Some("epub" | "cbz")));
        let now = now_ms();
        Ok(self.server.update(|f| {
            let changed = items.len() != f.books.len()
                || items.iter().any(|item| {
                    let id = item["id"].as_str().unwrap_or("");
                    f.books.get(id).is_none_or(|o| {
                        let mut s = item.clone();
                        if let Some(o) = s.as_object_mut() {
                            o.remove("state");
                        }
                        o.summary != s
                    })
                });
            let mut books = BTreeMap::new();
            for (i, mut item) in items.into_iter().enumerate() {
                let Some(id) = item["id"].as_str().map(String::from) else { continue };
                if let Some(o) = item.as_object_mut() {
                    o.remove("state");
                }
                let old = f.books.remove(&id);
                // Newest first: keep the server's order for books seen together.
                let added_at = old.as_ref().map_or(now - i as i64, |o| o.added_at);
                let detail = old.as_ref().filter(|o| o.summary == item).and_then(|o| o.detail.clone());
                books.insert(id, RemoteBook { summary: item, added_at, detail });
            }
            f.books = books;
            f.library_at = now;
            changed
        }))
    }

    fn push(&self, c: &Client, flush: bool) -> Result<(), Error> {
        let device_id = self.server.account().map_or(0, |a| a.device_id);
        let mut pending = lock(&self.server.file).outbox.clone();
        pending.sort_by_key(|c| c.updated_at);
        for change in pending {
            let now = now_ms();
            if change.retry_at > now {
                continue;
            }
            if change.kind == "progress" && !flush {
                let sent = lock(&self.server.live).progress_sent.get(&change.book_id).copied().unwrap_or(0);
                if sent + PROGRESS_INTERVAL > now {
                    continue;
                }
            }
            let (method, path, body) = request_for(&change, device_id);
            let outcome = c.json(method, &path, Some(&body));
            match outcome {
                // 404: the book left the server; nothing to keep it for.
                Ok(_) | Err(Error::Status(404, _)) => {
                    if change.kind == "progress" {
                        lock(&self.server.live).progress_sent.insert(change.book_id.clone(), now_ms());
                    }
                    self.server
                        .update(|f| f.outbox.retain(|q| !(q.same_key(&change) && q.updated_at == change.updated_at)));
                }
                Err(Error::Status(s, _)) if s != 401 && s < 500 && s != 429 => {
                    // Refused (bad data, no access): retry later, less and less often.
                    self.server.update(|f| {
                        if let Some(q) =
                            f.outbox.iter_mut().find(|q| q.same_key(&change) && q.updated_at == change.updated_at)
                        {
                            q.attempts += 1;
                            q.retry_at = now_ms() + retry_delay(q.attempts);
                        }
                    });
                }
                Err(e) => return Err(e),
            }
        }
        Ok(())
    }

    /// Applies the server's change feed. Returns whether anything changed here.
    fn pull(&self, c: &Client) -> Result<bool, Error> {
        let mut cursor = lock(&self.server.file).cursor;
        let mut changed = false;
        loop {
            let page = c.json("GET", &format!("/api/sync?since={cursor}"), None)?;
            for item in page["changes"].as_array().map(Vec::as_slice).unwrap_or_default() {
                changed |= self.apply_change(item);
            }
            let next = page["nextCursor"].as_i64().unwrap_or(cursor);
            if next > cursor {
                self.server.update(|f| f.cursor = next);
            }
            if page["hasMore"] != true || next <= cursor {
                break;
            }
            cursor = next;
        }
        Ok(changed)
    }

    fn apply_change(&self, item: &Value) -> bool {
        let (Some(book), Some(kind)) = (item["bookId"].as_str(), item["kind"].as_str()) else { return false };
        let id = item["id"].as_str().unwrap_or("");
        let at = item["updatedAt"].as_i64().unwrap_or(0);
        let value = &item["value"];
        match kind {
            "book" => self.store.apply_remote_book(book, value),
            "highlight" if !id.is_empty() => {
                let before = self.store.highlights(book).iter().find(|h| h.id == id).map(|h| h.updated_at);
                if before.is_some_and(|b| b >= at) {
                    return false;
                }
                self.store.put_highlight(book, id, at, value.clone());
                true
            }
            "collection" if !id.is_empty() => {
                let deleted = value["deleted"].as_bool().unwrap_or(false);
                self.store.set_collection(book, id, deleted, at);
                true
            }
            _ => false,
        }
    }

    /// Reading settings: the newer of the server's and ours wins.
    fn sync_settings(&self, c: &Client) -> Result<bool, Error> {
        let remote = c.json("GET", "/api/me/settings", None)?;
        let remote_at = remote["updatedAt"].as_i64().unwrap_or(0);
        let local = self.store.settings();
        let local_at = local.as_ref().map_or(0, |s| s.updated_at);
        if remote_at > local_at && remote["settings"].is_object() {
            self.store.put_settings(remote["settings"].clone(), remote_at);
            return Ok(true);
        }
        if let Some(s) = local.filter(|_| local_at > remote_at) {
            let body = json!({"settings": s.settings, "version": 2, "updatedAt": local_at});
            match c.json("PUT", "/api/me/settings", Some(&body)) {
                Ok(_) | Err(Error::Status(400, _)) => {}
                Err(e) => return Err(e),
            }
        }
        Ok(false)
    }

    /// After signing in: queue this computer's reading of books the server also
    /// has, so both sides end up with the newer values.
    fn reconcile(&self) {
        let books = self.server.remote_books();
        for (id, st) in self.store.states() {
            if !books.contains_key(&id) {
                continue;
            }
            if let Some(p) = st.progress.filter(|p| p.locator.is_object() && p.progress_updated_at > 0) {
                self.server.enqueue(Change::new(
                    "progress",
                    &id,
                    "",
                    p.progress_updated_at,
                    json!({"locator": p.locator, "totalProgression": p.total_progression}),
                ));
            }
            if st.status_updated_at > 0 {
                self.server.enqueue(Change::new("status", &id, "", st.status_updated_at, json!({"status": st.status})));
            }
            if let Some(at) = st.last_opened_at {
                self.server.enqueue(Change::new("opened", &id, "", at, json!({"opened": true})));
            }
            for h in st.highlights.values() {
                self.server.enqueue(Change::new("highlight", &id, &h.id, h.updated_at, h.value.clone()));
            }
        }
        for (name, members) in self.store.collections() {
            for (id, at) in members {
                if books.contains_key(&id) {
                    self.server.enqueue(Change::new("collection", &id, &name, at, json!({"deleted": false})));
                }
            }
        }
    }

    fn forget_token(&self) {
        if let Some(a) = self.server.account() {
            self.server.secrets.delete(&a.key());
        }
        lock(&self.server.live).token = None;
    }

    // --- endpoints (/api/local/server/...) -----------------------------------------

    pub(crate) fn server_status(&self) -> Response {
        let downloads = self.server.downloads_dir();
        let downloaded = self.store.books().iter().filter(|b| b.folder.as_deref() == Some(downloads)).count();
        Response::json(&self.server.status(downloaded)).no_store()
    }

    pub(crate) fn discover(&self) -> Response {
        let (servers, error) = self.server.discovery.servers();
        Response::json(&json!({"servers": servers, "error": error})).no_store()
    }

    pub(crate) fn sign_in(&self, body: Value) -> Response {
        let address = match server_address(body["address"].as_str().unwrap_or("")) {
            Ok(a) => a,
            Err(e) => return Response::error(400, &e),
        };
        let username = body["username"].as_str().unwrap_or("").trim().to_string();
        let password = body["password"].as_str().unwrap_or("");
        if username.is_empty() || password.is_empty() {
            return Response::error(400, "Enter your username and password.");
        }
        let device = device_name();
        let login = json!({
            "username": username, "password": password, "client": "device",
            "deviceName": device, "platform": platform(),
        });
        let reply = match Client::new(&address, None).json("POST", "/api/auth/login", Some(&login)) {
            Ok(r) => r,
            Err(Error::Status(401, _)) => return Response::error(401, "The username or password isn't right."),
            Err(Error::Status(404 | 405, _)) => return Response::error(422, "That address isn't a Monterrey server."),
            Err(Error::Status(s, m)) => return Response::error(s, &m),
            Err(e) => return Response::error(502, &e.message()),
        };
        let Some(token) = reply["token"].as_str().filter(|t| !t.is_empty()).map(String::from) else {
            return Response::error(502, "The server didn't return a device token. Is it up to date?");
        };
        let name = body["name"].as_str().map(str::trim).filter(|n| !n.is_empty()).map(String::from);
        let account = Account {
            name: name.unwrap_or_else(|| address_label(&address)),
            url: address,
            username: reply["user"]["username"].as_str().unwrap_or(&username).to_string(),
            user_id: reply["user"]["id"].as_i64().unwrap_or(0),
            device_id: reply["device"]["id"].as_i64().unwrap_or(0),
            device_name: device,
        };
        // Another server or user: start afresh. The same account keeps its queue.
        let previous = self.server.account();
        if let Some(p) = &previous {
            self.server.secrets.delete(&p.key());
        }
        let same = previous.as_ref().is_some_and(|p| p.url == account.url && p.user_id == account.user_id);
        let keychain = self.server.secrets.set(&account.key(), &token);
        self.server.update(|f| {
            if !same {
                *f = ServerFile::default();
            }
            f.account = Some(account.clone());
            f.library_at = 0;
        });
        {
            let mut live = lock(&self.server.live);
            *live = Live { token: Some(token.clone()), ..Live::default() };
            if let Err(e) = keychain {
                live.keychain_error =
                    format!("Signed in for this session only: the system keychain couldn't store the sign-in ({e}).");
            }
        }
        let client = Client::new(&account.url, Some(token));
        let _sync = lock(&self.server.sync_lock);
        let loaded = self.refresh_library(&client);
        self.server.record(&loaded.as_ref().map(|_| ()).map_err(Clone::clone));
        drop(_sync);
        if loaded.is_ok() {
            self.reconcile();
        }
        self.server.wake(true);
        self.server_status()
    }

    pub(crate) fn sign_out(&self) -> Response {
        if let Some(c) = self.server.client() {
            // Revoke the token on the server when it's reachable (best effort).
            let _ = c.json("POST", "/api/auth/logout", None);
        }
        self.forget_token();
        self.server.update(|f| *f = ServerFile::default());
        *lock(&self.server.live) = Live::default();
        self.server.notify();
        self.server_status()
    }

    pub(crate) fn sync_request(&self) -> Response {
        if self.server.client().is_none() {
            return Response::error(409, "Sign in to a server first.");
        }
        lock(&self.server.file).library_at = 0;
        let _ = self.sync_now(true);
        self.server_status()
    }

    /// Downloads a server book to read offline. It joins the library as a local
    /// book linked to the server's id, so its reading state keeps syncing.
    pub(crate) fn download(&self, body: Value) -> Response {
        let Some(id) = body["id"].as_str() else { return Response::error(400, "id is required") };
        if self.store.book(id).is_some() {
            return Response::json(&json!({"id": id}));
        }
        let Some(client) = self.server.client() else { return Response::error(409, "Sign in to the server first.") };
        let Some(rb) = self.server.remote_book(id) else { return Response::error(404, "book not found") };
        let dir = self.server.downloads_dir().to_path_buf();
        if let Err(e) = fs::create_dir_all(&dir) {
            return Response::error(500, &e.to_string());
        }
        let part = dir.join(format!(".{id}.part"));
        let (suggested, etag) = match client.download(&format!("/api/books/{id}/file"), &part) {
            Ok(n) => n,
            Err(e) if e.signed_out() => {
                self.server.record(&Err(e));
                self.forget_token();
                return Response::error(401, "The server signed this computer out. Sign in again.");
            }
            Err(e) => return Response::error(502, &e.message()),
        };
        let fingerprint = match fingerprint(&part) {
            Ok(f) => f,
            Err(e) => {
                let _ = fs::remove_file(&part);
                return Response::error(500, &e.to_string());
            }
        };
        // The server's ETag is its fingerprint of the file: a mismatch is a broken download.
        if etag.as_ref().is_some_and(|t| t.len() == 32 && *t != fingerprint) {
            let _ = fs::remove_file(&part);
            return Response::error(502, "The download didn't arrive complete. Try again.");
        }
        let local_id = &fingerprint[..20];
        // The same file is already in a library folder: link that copy instead.
        if self.store.book(local_id).is_some() {
            let _ = fs::remove_file(&part);
            self.store.link_server_id(local_id, id);
            self.server.notify();
            return Response::json(&json!({"id": id}));
        }
        let ext = if rb.summary["format"] == "epub" { "epub" } else { "cbz" };
        let title = rb.summary["title"].as_str().unwrap_or(id);
        let mut name = suggested.unwrap_or_else(|| format!("{}.{ext}", safe_name(title)));
        if !name.to_lowercase().ends_with(&format!(".{ext}")) {
            name.push('.');
            name.push_str(ext);
        }
        let dest = unique_path(&dir.join(name));
        if let Err(e) = fs::rename(&part, &dest) {
            let _ = fs::remove_file(&part);
            return Response::error(500, &e.to_string());
        }
        match self.store.add_file(&dest, Some(&dir)) {
            Ok(new_id) => {
                self.store.link_server_id(&new_id, id);
                self.server.notify();
                Response::json(&json!({"id": id, "path": dest}))
            }
            Err(e) => {
                let _ = fs::remove_file(&dest);
                Response::error(422, &format!("The downloaded file couldn't be read: {e}"))
            }
        }
    }

    /// Deletes a downloaded copy (the book stays on the server, with its state).
    pub(crate) fn remove_download(&self, id: &str) -> Response {
        let Some(b) = self.store.book(id) else { return Response::error(404, "book not found") };
        if b.folder.as_deref() != Some(self.server.downloads_dir()) {
            return Response::error(400, "Only downloaded books can be removed here.");
        }
        let _ = fs::remove_file(&b.path);
        self.store.remove_book(&b.id);
        let _ = fs::remove_dir_all(self.store.cache_dir().join("pages").join(id));
        let _ = fs::remove_dir_all(self.store.cache_dir().join("pages").join(&b.id));
        Response::no_content()
    }

    /// Passes a request for a server-only book on to the server.
    pub(crate) fn proxy(&self, path: &str, query: &str) -> Response {
        let Some(client) = self.server.client() else {
            return Response::error(409, "Sign in to the server again to read this book, or download it.");
        };
        let target = if query.is_empty() { path.to_string() } else { format!("{path}?{query}") };
        match client.get(&target) {
            Ok(r) => Response {
                status: r.status,
                mime: r.mime,
                body: r.body,
                cache: r.cache.filter(|c| c.contains("max-age")).map(|_| "max-age=86400"),
            },
            Err(e) => {
                self.server.record(&Err(e.clone()));
                if e.signed_out() {
                    self.forget_token();
                }
                Response::error(503, &format!("{} Download the book to read it offline.", e.message()))
            }
        }
    }

    /// A server book's cover, kept on disk so the library shows it offline.
    pub(crate) fn remote_cover(&self, b: &Book, size: &str) -> Response {
        let path = self.store.cache_dir().join("server-covers").join(format!("{}-{size}-{}.jpg", b.id, b.updated_at));
        if let Ok(body) = fs::read(&path) {
            return Response::bytes("image/jpeg", body).cached("max-age=31536000, immutable");
        }
        let r = self.proxy(&format!("/api/books/{}/cover", b.id), &format!("size={size}"));
        if r.status == 200 && fs::create_dir_all(path.parent().unwrap_or(Path::new("."))).is_ok() {
            let tmp = path.with_extension("tmp");
            if fs::write(&tmp, &r.body).is_ok() {
                let _ = fs::rename(&tmp, &path);
            }
        }
        r
    }

    /// Book detail for a server-only book: the server's (cached for offline), with
    /// this computer's reading state laid over it.
    pub(crate) fn remote_detail(&self, b: &Book) -> Response {
        let fresh = self.server.client().map(|c| c.json("GET", &format!("/api/books/{}", b.id), None));
        let mut d = match fresh {
            Some(Ok(d)) => {
                self.server.update(|f| {
                    if let Some(rb) = f.books.get_mut(&b.id) {
                        rb.detail = Some(d.clone());
                    }
                });
                d
            }
            Some(Err(Error::Status(404, _))) => return Response::error(404, "book not found"),
            other => {
                if let Some(Err(e)) = other {
                    self.server.record(&Err(e));
                }
                match self.server.remote_book(&b.id).and_then(|rb| rb.detail) {
                    Some(d) => d,
                    None => {
                        json!({"description": "", "wordCount": 0, "minutesLeft": 0, "contents": [], "highlights": 0})
                    }
                }
            }
        };
        let st = self.store.state(&b.id);
        let summary = self.summarize(b, &st);
        if let (Some(d), Some(s)) = (d.as_object_mut(), summary.as_object()) {
            for (k, v) in s {
                d.insert(k.clone(), v.clone());
            }
        }
        // Chapters: read, current or unread from this computer's position.
        let current = st.progress.as_ref().and_then(|p| p.locator["locations"]["position"].as_u64()).unwrap_or(0);
        if let Some(chapters) = d["contents"].as_array_mut() {
            for c in chapters {
                let start = c["startPosition"].as_u64().unwrap_or(0);
                let end = start + c["pages"].as_u64().unwrap_or(0);
                c["state"] = json!(if current == 0 || current < start {
                    "unread"
                } else if current >= end {
                    "read"
                } else {
                    "current"
                });
            }
        }
        let words = d["wordCount"].as_f64().unwrap_or(0.0);
        let done = st.progress.as_ref().map_or(0.0, |p| p.total_progression);
        if b.kind == Kind::Epub {
            d["minutesLeft"] = json!((words * (1.0 - done) / self.store.reading_speed()).ceil() as i64);
        }
        d["highlights"] =
            json!(st.highlights.values().filter(|h| !h.value["deleted"].as_bool().unwrap_or(false)).count());
        let server = self.server.account().map(|a| a.name).unwrap_or_default();
        d["file"]["library"] = json!(server);
        if let Some(links) = d["links"].as_object_mut() {
            links.remove("file");
        }
        d["desktop"] = json!({"local": false, "server": true, "downloaded": false, "serverName": server});
        Response::json(&d).no_store()
    }
}

fn safe_name(title: &str) -> String {
    let name: String =
        title.chars().map(|c| if c.is_control() || "/\\:*?\"<>|".contains(c) { '_' } else { c }).collect();
    let name = name.trim().trim_start_matches('.').chars().take(120).collect::<String>();
    if name.is_empty() { "book".into() } else { name }
}

fn unique_path(path: &Path) -> PathBuf {
    if !path.exists() {
        return path.to_path_buf();
    }
    let stem = path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    let ext = path.extension().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    (2..)
        .map(|n| path.with_file_name(format!("{stem} ({n}).{ext}")))
        .find(|p| !p.exists())
        .unwrap_or_else(|| path.to_path_buf())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests() {
        let c = Change::new("progress", "abc", "", 5, json!({"locator": {"href": "a"}, "totalProgression": 0.5}));
        let (m, p, b) = request_for(&c, 7);
        assert_eq!((m, p.as_str()), ("PUT", "/api/books/abc/progress"));
        assert_eq!(b["deviceId"], 7);
        assert_eq!(b["updatedAt"], 5);
        let c = Change::new("collection", "abc", "Favourites", 9, json!({"deleted": true}));
        let (_, p, b) = request_for(&c, 7);
        assert_eq!(p, "/api/books/abc/collection");
        assert_eq!(b, json!({"name": "Favourites", "deleted": true, "updatedAt": 9}));
        let c = Change::new("opened", "abc", "", 3, json!({"opened": true}));
        assert_eq!(request_for(&c, 7).1, "/api/books/abc/state");
    }

    #[test]
    fn queue_keeps_the_newest_change() {
        let dir = std::env::temp_dir().join(format!("monterrey-queue-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let s = Server::open(&dir, Box::new(MemorySecrets::default()));
        // Not signed in: nothing is queued.
        s.enqueue(Change::new("status", "b1", "", 1, json!({"status": "reading"})));
        assert!(lock(&s.file).outbox.is_empty());
        s.update(|f| {
            f.account = Some(Account {
                url: "http://127.0.0.1:1".into(),
                name: "Test".into(),
                username: "u".into(),
                user_id: 1,
                device_id: 2,
                device_name: "d".into(),
            });
            f.books.insert("b1".into(), RemoteBook { summary: json!({"id": "b1"}), added_at: 0, detail: None });
        });
        s.enqueue(Change::new("status", "b1", "", 2, json!({"status": "reading"})));
        s.enqueue(Change::new("status", "b1", "", 1, json!({"status": "want"})));
        s.enqueue(Change::new("status", "local-only", "", 3, json!({"status": "want"})));
        s.enqueue(Change::new("status", "b1", "", 4, json!({"status": "finished"})));
        let outbox = lock(&s.file).outbox.clone();
        assert_eq!(outbox.len(), 1);
        assert_eq!(outbox[0].value["status"], "finished");
        // The queue survives a restart.
        let again = Server::open(&dir, Box::new(MemorySecrets::default()));
        assert_eq!(lock(&again.file).outbox.len(), 1);
        assert_eq!(again.status(0)["state"], "expired");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn server_books_as_library_books() {
        let rb = RemoteBook {
            summary: json!({
                "id": "x", "format": "cbz", "title": "The Akira", "authors": ["Otomo"], "pageCount": 360,
                "readingDirection": "rtl", "cover": {"small": "/api/books/x/cover?size=sm&v=zz"}, "seriesIndex": 1.0,
            }),
            added_at: 42,
            detail: None,
        };
        let b = remote_as_book("x", &rb);
        assert!(b.remote && b.has_cover);
        assert_eq!(b.kind, Kind::Cbz);
        assert_eq!(b.updated_at, 36 * 35 + 35);
        assert_eq!(b.sort_title, sort_title("The Akira"));
        assert_eq!((b.page_count, b.reading_direction.as_str(), b.added_at), (360, "rtl", 42));
    }

    #[test]
    fn file_names() {
        assert_eq!(safe_name("A/B: C?"), "A_B_ C_");
        assert_eq!(safe_name("..."), "book");
    }
}
