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

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicU64;
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::api::{Core, Response};
use crate::discovery::Discovery;
use crate::model::{Book, Kind};
use crate::personal_api::PRIVATE;
use crate::private::Shelves;
use crate::profile::{BLOCKED, Profile, ProfileFile};
use crate::remote::{Client, Error, address_label, device_name, invite_link, platform, server_address};
use crate::store::{List, UserItem};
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
    /// A second address for the same server, used when `url` (home) doesn't answer:
    /// a Tailscale or tunnel address for away from home (PAR-3).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub away_url: Option<String>,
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
    /// progress, status, opened, highlight, mark, collection, review, reading or session.
    pub kind: String,
    pub book_id: String,
    /// The highlight, mark, reading or session id, or collection name; empty for the others.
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

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ServerFile {
    #[serde(default)]
    account: Option<Account>,
    #[serde(default)]
    cursor: i64,
    /// The run of the server's feed that the cursor is from. It changes when the server
    /// is restored from a backup.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    history: String,
    /// Whether the bookmarks and page notes kept here and there have been put together once
    /// (B4.2). Earlier versions kept them on this computer and didn't ask for the server's.
    #[serde(default)]
    marks: bool,
    /// Whether the quotes and notes on text kept here have been sent once (B7.6). Earlier
    /// versions kept them on this computer.
    #[serde(default)]
    highlights: bool,
    #[serde(default)]
    synced_at: i64,
    #[serde(default)]
    library_at: i64,
    /// When the time spent reading and the reading lists were last asked for.
    #[serde(default)]
    personal_at: i64,
    #[serde(default)]
    books: BTreeMap<String, RemoteBook>,
    /// The server's libraries and series, as it lists them (B10.1).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    libraries: Vec<Value>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    series: BTreeMap<String, Value>,
    /// The account's time spent reading, by day and book (B10.9).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    sessions: Vec<Value>,
    /// The reading lists kept there, to show offline (B10.6).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    lists: Vec<List>,
    /// What the reader keeps private (B14.10).
    #[serde(default, skip_serializing_if = "Shelves::is_empty")]
    pub(crate) private: Shelves,
    /// The downloaded books that are private to accounts not in use, or signed out of: they
    /// don't show up here.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    left_private: BTreeSet<String>,
    #[serde(default)]
    outbox: Vec<Change>,
    /// Books waiting to download, in order (PAR-3).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    queue: Vec<Queued>,
    /// Most space downloads may take, in bytes; 0 for no limit.
    #[serde(default, skip_serializing_if = "is_zero")]
    storage_limit: u64,
    /// The account's saved filters, shelves and goals while another is in use.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    items: Vec<UserItem>,
}

impl ServerFile {
    fn key(&self) -> Option<String> {
        self.account.as_ref().map(Account::key)
    }

    /// The downloaded books private to other accounts. One this account's server has too
    /// goes by what's private here.
    pub(crate) fn private_elsewhere(&self) -> BTreeSet<String> {
        self.left_private.iter().filter(|id| !self.books.contains_key(*id)).cloned().collect()
    }

    /// Adds the changes that are news to the outbox. Returns whether any was.
    fn queue_changes(&mut self, changes: &[Change]) -> bool {
        let mut news = false;
        for change in changes {
            if !self.outbox.iter().any(|old| old.same_key(change) && old.updated_at >= change.updated_at) {
                self.outbox.retain(|old| !old.same_key(change));
                self.outbox.push(change.clone());
                news = true;
            }
        }
        news
    }
}

/// The accounts signed in to but not in use (B12.5), the last one used first. Each keeps
/// its books, queue and unsent changes until it's in use again.
#[derive(Clone, Default, Serialize, Deserialize)]
struct Others {
    #[serde(default)]
    accounts: Vec<ServerFile>,
}

fn is_zero(n: &u64) -> bool {
    *n == 0
}

/// A book in the download queue. The one downloading stays queued until it's done,
/// so a restart picks it up again, from the part already on disk.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Queued {
    id: String,
    #[serde(default)]
    paused: bool,
    /// Why it failed; it waits for Retry.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    error: String,
    added_at: i64,
}

/// Why a download stopped.
enum Fail {
    Paused,
    Cancelled,
    /// The server can't be reached or the sign-in expired: tried again later.
    Offline(String),
    Error(String),
}

fn response_message(r: &Response) -> String {
    serde_json::from_slice::<Value>(&r.body)
        .ok()
        .and_then(|v| v["error"].as_str().map(String::from))
        .unwrap_or_default()
}

/// Runtime state that isn't saved.
#[derive(Default)]
pub(crate) struct Live {
    token: Option<String>,
    /// When unlocked private shelves were last used here.
    pub(crate) unlocked: Option<std::time::SystemTime>,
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
    /// Saved filters and shelves the server refused, not to be sent again as they are.
    refused: HashSet<(String, i64)>,
    /// Why the download queue is waiting (offline, signed out).
    download_error: String,
    download_wake: bool,
    /// The address in use: home or away (PAR-3).
    active: Option<String>,
    /// When the addresses were last tried, and on which network.
    probed: Option<Instant>,
    network: String,
}

/// Home and away are tried again this often, or when the network changes.
const PROBE_EVERY: Duration = Duration::from_secs(5 * 60);

/// Positions are sent at most this often per book (unless flushed).
const PROGRESS_INTERVAL: i64 = 10_000;
/// The server's change feed is checked this often while the app is open.
const POLL: Duration = Duration::from_secs(30);
/// The server's book list is refreshed this often.
const LIBRARY_MAX_AGE: i64 = 5 * 60_000;

pub struct Server {
    transfers: Mutex<HashMap<String, Arc<Mutex<Transfer>>>>,
    profile: Arc<Profile>,
    downloads: PathBuf,
    pub(crate) file: Mutex<ServerFile>,
    /// Locked after `file` when both are needed.
    others: Mutex<Others>,
    /// Tokens by account, for a keychain that doesn't keep them.
    tokens: Mutex<HashMap<String, String>>,
    pub(crate) live: Mutex<Live>,
    wake: Condvar,
    downloads_wake: Condvar,
    secrets: Arc<dyn Secrets>,
    sync_lock: Mutex<()>,
    /// Counts sign-ins begun in the browser: only the last one is waited for.
    pub(crate) browser: AtomicU64,
    notify: Mutex<Option<Box<dyn Fn() + Send + Sync>>>,
    pub discovery: Discovery,
}

#[derive(Default)]
struct Transfer {
    active: bool,
    cancelled: bool,
    pausing: bool,
    publishing: bool,
    received: u64,
    total: Option<u64>,
}

struct TransferGuard(Arc<Mutex<Transfer>>);

impl Drop for TransferGuard {
    fn drop(&mut self) {
        lock(&self.0).active = false;
    }
}

/// The first of `addresses` to answer `/healthz`, tried at once.
fn first_healthy(addresses: &[String]) -> Option<String> {
    let (tx, rx) = std::sync::mpsc::channel();
    for address in addresses {
        let (tx, address) = (tx.clone(), address.clone());
        std::thread::spawn(move || {
            let ok = crate::remote::healthy(&address);
            let _ = tx.send(ok.then_some(address));
        });
    }
    drop(tx);
    rx.iter().flatten().next()
}

pub(crate) fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// An answer an older server doesn't have is as good as an empty one.
pub(crate) fn optional(answer: Result<Value, Error>) -> Result<Value, Error> {
    match answer {
        Err(Error::Status(400 | 404 | 405, _)) => Ok(Value::Null),
        answer => answer,
    }
}

fn local_write(error: String) -> Error {
    Error::Status(507, error)
}

impl Server {
    pub fn open(profile: Arc<Profile>, secrets: Arc<dyn Secrets>) -> Self {
        let file: ServerFile = profile.load(ProfileFile::Server);
        let mut others: Others = profile.load(ProfileFile::Servers);
        // An interrupted switch leaves the account in use here too; server.json is newer.
        others.accounts.retain(|o| o.account.is_some() && o.key() != file.key());
        let token = file.account.as_ref().and_then(|a| secrets.get(&a.key()));
        let expired = file.account.is_some() && token.is_none();
        Self {
            transfers: Mutex::default(),
            downloads: profile.dir().join("downloads"),
            profile,
            file: Mutex::new(file),
            others: Mutex::new(others),
            tokens: Mutex::default(),
            live: Mutex::new(Live { token, expired, ..Live::default() }),
            wake: Condvar::new(),
            downloads_wake: Condvar::new(),
            secrets,
            sync_lock: Mutex::new(()),
            browser: AtomicU64::new(0),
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

    pub(crate) fn update<R>(&self, f: impl FnOnce(&mut ServerFile) -> R) -> Result<R, String> {
        let mut file = lock(&self.file);
        let mut next = file.clone();
        let out = f(&mut next);
        self.profile.save(ProfileFile::Server, &next)?;
        *file = next;
        Ok(out)
    }

    pub fn restore_profile(&self, file: ProfileFile) -> Result<(), String> {
        match file {
            ProfileFile::Servers => self.profile.restore::<Others>(file),
            _ => self.profile.restore::<ServerFile>(ProfileFile::Server),
        }
    }

    fn update_others<R>(&self, f: impl FnOnce(&mut Vec<ServerFile>) -> R) -> Result<R, String> {
        let mut others = lock(&self.others);
        let mut next = others.clone();
        let out = f(&mut next.accounts);
        if !(others.accounts.is_empty() && next.accounts.is_empty()) {
            self.profile.save(ProfileFile::Servers, &next)?;
        }
        *others = next;
        Ok(out)
    }

    fn token(&self, account: &Account) -> Option<String> {
        self.secrets.get(&account.key()).or_else(|| lock(&self.tokens).get(&account.key()).cloned())
    }

    fn forget_secret(&self, account: &Account) {
        self.secrets.delete(&account.key());
        lock(&self.tokens).remove(&account.key());
    }

    pub fn account(&self) -> Option<Account> {
        lock(&self.file).account.clone()
    }

    /// Most space downloads may take, in bytes; 0 for no limit.
    pub(crate) fn storage_limit(&self) -> u64 {
        lock(&self.file).storage_limit
    }

    pub fn downloads_dir(&self) -> &Path {
        &self.downloads
    }

    /// Whether a book is a downloaded copy: listed from the downloads folder, with its file
    /// directly in it. `Store::add_file` records the folder as given but the file's path
    /// canonical, which on Windows is a `\\?\` path and on macOS resolves the temporary
    /// folder's symlink, so the path is compared with the canonical folder.
    pub(crate) fn is_download(&self, book: &Book, canonical: &Path) -> bool {
        book.folder.as_deref() == Some(self.downloads.as_path()) && book.path.parent() == Some(canonical)
    }

    /// The downloads folder as `Store::add_file` writes book paths, for `is_download`.
    pub(crate) fn downloads_canonical(&self) -> PathBuf {
        fs::canonicalize(&self.downloads).unwrap_or_else(|_| self.downloads.clone())
    }

    /// A client for the signed-in account, unless the sign-in has expired.
    pub fn client(&self) -> Option<Client> {
        let account = self.account()?;
        let live = lock(&self.live);
        let token = live.token.clone().filter(|_| !live.expired)?;
        Some(Client::new(live.active.as_deref().unwrap_or(&account.url), Some(token)))
    }

    /// Picks home or away: whichever answers `/healthz` first. Tried again after
    /// [`PROBE_EVERY`], after a network error, or when the network changes; `force`
    /// tries now. With no away address, home is used.
    pub(crate) fn choose_address(&self, force: bool) {
        let Some(account) = self.account() else { return };
        let Some(away) = account.away_url.clone() else {
            lock(&self.live).active = None;
            return;
        };
        let network = crate::remote::network_signature();
        {
            let live = lock(&self.live);
            if !force
                && live.probed.is_some_and(|at| at.elapsed() < PROBE_EVERY)
                && live.network == network
                && live.active.is_some()
            {
                return;
            }
        }
        let chosen = first_healthy(&[account.url.clone(), away]);
        let changed = {
            let mut live = lock(&self.live);
            live.probed = Some(Instant::now());
            live.network = network;
            let changed = chosen.is_some() && live.active != chosen;
            if chosen.is_some() {
                live.active = chosen;
            }
            changed
        };
        if changed {
            self.notify();
        }
    }

    pub fn remote_book(&self, id: &str) -> Option<RemoteBook> {
        lock(&self.file).books.get(id).cloned()
    }

    pub fn remote_books(&self) -> BTreeMap<String, RemoteBook> {
        lock(&self.file).books.clone()
    }

    /// The books of every account signed in to.
    pub(crate) fn remote_ids(&self) -> HashSet<String> {
        let file = lock(&self.file);
        let others = lock(&self.others);
        std::iter::once(&*file).chain(&others.accounts).flat_map(|f| f.books.keys().cloned()).collect()
    }

    /// Whether changes to a book go to a server: the one in use, or another signed in to.
    pub(crate) fn syncs(&self, id: &str) -> bool {
        self.on_server(id) || self.on_another(id)
    }

    /// Whether a book is only on a server that isn't in use.
    fn on_another(&self, id: &str) -> bool {
        !self.on_server(id) && lock(&self.others).accounts.iter().any(|o| o.books.contains_key(id))
    }

    pub fn on_server(&self, id: &str) -> bool {
        lock(&self.file).books.contains_key(id)
    }

    /// Runs `f` on the server's books and libraries, as they were last listed.
    pub(crate) fn with_catalog<R>(&self, f: impl FnOnce(&BTreeMap<String, RemoteBook>, &[Value]) -> R) -> R {
        let file = lock(&self.file);
        f(&file.books, &file.libraries)
    }

    pub(crate) fn libraries(&self) -> Vec<Value> {
        lock(&self.file).libraries.clone()
    }

    /// What the server says of a series, or null.
    pub(crate) fn series_record(&self, id: &str) -> Value {
        lock(&self.file).series.get(id).cloned().unwrap_or_default()
    }

    pub(crate) fn sessions(&self) -> Vec<Value> {
        lock(&self.file).sessions.clone()
    }

    pub(crate) fn lists(&self) -> Vec<List> {
        lock(&self.file).lists.clone()
    }

    /// Keeps a list as the server answered it. Returns its id.
    pub(crate) fn keep_list(&self, answer: &Value) -> Result<String, String> {
        let list = list_of(answer).ok_or("The server didn't answer with a reading list.")?;
        let id = list.id.clone();
        self.update(|f| {
            f.lists.retain(|l| l.id != list.id);
            f.lists.push(list);
        })?;
        Ok(id)
    }

    pub(crate) fn forget_list(&self, id: &str) -> Result<(), String> {
        self.update(|f| f.lists.retain(|l| l.id != id))
    }

    /// Queues a change for a book the server has (others stay on this computer).
    pub fn enqueue(&self, change: Change) -> Result<(), String> {
        self.enqueue_all(vec![change])
    }

    pub(crate) fn enqueue_all(&self, changes: Vec<Change>) -> Result<(), String> {
        let mut file = lock(&self.file);
        if file.account.is_none() {
            return Ok(());
        }
        let (here, elsewhere): (Vec<Change>, Vec<Change>) =
            changes.into_iter().partition(|change| file.books.contains_key(&change.book_id));
        let mut next = file.clone();
        let news = next.queue_changes(&here);
        if news {
            self.profile.save(ProfileFile::Server, &next)?;
            *file = next;
        }
        drop(file);
        // A download from another of the accounts can be read while this one is in use.
        let theirs = elsewhere.iter().any(|change| self.on_another(&change.book_id));
        if theirs {
            self.update_others(|others| {
                for other in others {
                    let changes: Vec<Change> =
                        elsewhere.iter().filter(|c| other.books.contains_key(&c.book_id)).cloned().collect();
                    other.queue_changes(&changes);
                }
            })?;
        }
        if news || theirs {
            self.wake(false);
        }
        Ok(())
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

    /// Tells the download thread there's something to do.
    fn wake_downloads(&self) {
        lock(&self.live).download_wake = true;
        self.downloads_wake.notify_all();
    }

    /// Waits for [`Self::wake_downloads`] or the timeout.
    fn wait_downloads(&self, timeout: Duration) {
        let mut live = lock(&self.live);
        if !live.download_wake {
            live = self.downloads_wake.wait_timeout(live, timeout).map(|(g, _)| g).unwrap_or_else(|e| e.into_inner().0);
        }
        live.download_wake = false;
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
        let file = lock(&self.file);
        let live = lock(&self.live);
        let soonest = file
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
                if !live.online.unwrap_or(false) {
                    live.probed = None; // try home and away again
                }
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
        let active = file.account.as_ref().map(|a| live.active.clone().unwrap_or_else(|| a.url.clone()));
        json!({
            "state": state,
            "others": lock(&self.others).accounts.iter().filter_map(|o| o.account.as_ref().map(|a| json!({
                "key": a.key(), "label": address_label(&a.url), "name": a.name, "username": a.username,
                "pending": o.outbox.len(),
            }))).collect::<Vec<_>>(),
            "account": file.account.as_ref().map(|a| json!({
                "address": a.url, "label": address_label(&a.url), "name": a.name,
                "username": a.username, "deviceName": a.device_name,
                "away": a.away_url, "awayLabel": a.away_url.as_deref().map(address_label),
                "using": if a.away_url.is_some() && active.as_deref() == a.away_url.as_deref() { "away" } else { "home" },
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

/// A reading list from the server's description of it.
fn list_of(answer: &Value) -> Option<List> {
    let mut list = answer.clone();
    list["entries"] = answer["items"].clone();
    serde_json::from_value(list).ok().filter(|l: &List| !l.id.is_empty())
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
        kind: match s["format"].as_str() {
            Some("epub") => Kind::Epub,
            Some("pdf") => Kind::Pdf,
            Some("cbr") => Kind::Cbr,
            _ => Kind::Cbz,
        },
        fingerprint: s["fingerprint"]
            .as_str()
            .filter(|f| f.len() == 32 && f.bytes().all(|b| b.is_ascii_hexdigit()))
            .unwrap_or("")
            .into(),
        size: s["fileSize"].as_u64().unwrap_or_default(),
        mtime: 0,
        added_at: rb.added_at,
        updated_at: cover_version,
        extract_version: 0,
        part: String::new(),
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
        volume: s["volume"].as_f64(),
        chapter: s["chapter"].as_f64(),
        special: s["special"] == true,
        tagged: Default::default(),
        credits: Default::default(),
        year: s["year"].as_i64(),
        month: s["month"].as_i64().filter(|m| (1..=12).contains(m)),
        date_source: String::new(),
        language: String::new(),
        publisher: String::new(),
        description: String::new(),
        identifiers: Vec::new(),
        reading_direction: if s["readingDirection"] == "rtl" { "rtl".into() } else { "ltr".into() },
        fixed_layout: s["layout"] == "fixed",
        page_count: s["pageCount"].as_u64().unwrap_or(0) as usize,
        word_count: 0,
        has_cover: !s["cover"].is_null(),
        spine: Vec::new(),
        toc: Vec::new(),
        pages: Vec::new(),
        pdf_error: None,
        pdf_locked: false,
        pdf_cover_checked: false,
        pdf_title: None,
        remote: true,
        server_id: Some(id.to_string()),
        local_id: id.to_string(),
        series_id: text("seriesId"),
        library_kind: String::new(),
        library_id: s["libraryId"].as_i64().unwrap_or(0),
        remote_terms: serde_json::from_value(s["terms"].clone()).unwrap_or_default(),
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
        "mark" => ("PUT", format!("{book}/marks/{}", c.id), body),
        "collection" => (
            "PUT",
            format!("{book}/collection"),
            json!({
                "name": c.id, "deleted": c.value["deleted"].as_bool().unwrap_or(false), "updatedAt": c.updated_at,
            }),
        ),
        "review" => (
            "PUT",
            format!("{book}/review"),
            json!({
                "rating": c.value["rating"].as_i64().unwrap_or(0), "text": c.value["text"].as_str().unwrap_or(""),
                "updatedAt": c.updated_at,
            }),
        ),
        "reading" => ("PUT", format!("{book}/readings/{}", c.id), body),
        "session" => ("PUT", format!("{book}/sessions/{}", c.id), c.value.clone()),
        // status and opened
        _ => ("PUT", format!("{book}/state"), body),
    }
}

/// Whether a status refuses one change (bad data, no access), not this computer's sign-in or
/// version, or for now.
fn refuses(status: u16) -> bool {
    (400..500).contains(&status) && !matches!(status, 401 | 426 | 429)
}

fn retry_delay(attempts: u32) -> i64 {
    ((2i64 << attempts.min(8)) * 1000).min(300_000)
}

impl Core {
    /// Starts the background sync (runs for the life of the app).
    pub fn start_sync(self: &std::sync::Arc<Self>) {
        // Downloads (PAR-3): what's queued, now and after a restart; offline, every half minute.
        let downloads = self.clone();
        std::thread::spawn(move || {
            loop {
                downloads.run_downloads();
                downloads.server.wait_downloads(Duration::from_secs(30));
            }
        });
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
        if self.store.profile().blocked() {
            return Err(BLOCKED.into());
        }
        let _one = lock(&self.server.sync_lock);
        let result = self.sync_in_use(flush);
        self.push_others();
        result
    }

    fn sync_in_use(&self, flush: bool) -> Result<(), String> {
        self.server.choose_address(false);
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
        changed |= self.sync_items(c)?;
        if now_ms() - lock(&self.server.file).personal_at > LIBRARY_MAX_AGE {
            changed |= self.refresh_personal(c)?;
        }
        let speed: Vec<Value> = std::mem::take(&mut lock(&self.server.live).speed);
        for samples in speed {
            let _ = c.json("POST", "/api/me/reading-speed", Some(&samples));
        }
        self.server.update(|f| f.synced_at = now_ms()).map_err(local_write)?;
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
            let mut path = "/api/books?sort=added&limit=500&terms=1".to_string();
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
        let libraries = optional(c.json("GET", "/api/libraries", None))?.as_array().cloned().unwrap_or_default();
        let mut series = BTreeMap::new();
        let mut cursor = String::new();
        loop {
            let page = optional(c.json("GET", &format!("/api/series?sort=title&limit=500&cursor={cursor}"), None))?;
            for record in page["items"].as_array().into_iter().flatten() {
                let known = json!({"name": record["name"], "readingDirection": record["readingDirection"]});
                series.insert(record["id"].as_str().unwrap_or("").to_string(), known);
            }
            let next = crate::util::encode_query(page["nextCursor"].as_str().unwrap_or(""));
            if next.is_empty() || next == cursor {
                break;
            }
            cursor = next;
        }
        // Keep PDFs discoverable, even though the desktop can only open local
        // PDFs. Reading and downloading enforce that distinction separately.
        items.retain(|item| matches!(item["format"].as_str(), Some("epub" | "cbz" | "cbr" | "pdf")));
        let now = now_ms();
        let changed = self
            .server
            .update(|f| {
                let changed = items.len() != f.books.len()
                    || f.libraries != libraries
                    || f.series.len() != series.len()
                    || series.iter().any(|(id, s)| f.series.get(id).is_none_or(|o| o["name"] != s["name"]))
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
                    let added_at = match item["addedAt"].as_i64() {
                        Some(at) => at * 1000,
                        None => old.as_ref().map_or(now - i as i64, |o| o.added_at),
                    };
                    let detail = old.as_ref().filter(|o| o.summary == item).and_then(|o| o.detail.clone());
                    books.insert(id, RemoteBook { summary: item, added_at, detail });
                }
                f.books = books;
                for (id, record) in &mut series {
                    // Its description comes when the series is opened.
                    record["description"] = f.series.get(id).map(|o| o["description"].clone()).unwrap_or_default();
                }
                f.series = series;
                f.libraries = libraries;
                f.library_at = now;
                changed
            })
            .map_err(local_write)?;
        if changed {
            self.store.cache.keep_remote(self.server.remote_ids());
        }
        let changed = self.server.refresh_private(c)? || changed;
        let linked = self.link_fingerprints().map_err(local_write)?;
        if linked {
            self.reconcile().map_err(local_write)?;
        }
        Ok(changed || linked)
    }

    pub(crate) fn link_fingerprints(&self) -> Result<bool, String> {
        let mut candidates = HashMap::new();
        for (id, remote) in self.server.remote_books() {
            let b = remote_as_book(&id, &remote);
            if b.fingerprint.is_empty() {
                continue;
            }
            candidates
                .entry((b.kind.format(), b.fingerprint, b.size))
                .and_modify(|entry| *entry = None)
                .or_insert(Some(id));
        }
        let mut changed = false;
        for b in self.store.books() {
            if b.server_id.is_none()
                && b.kind != Kind::ImageFolder
                && let Some(Some(id)) = candidates.get(&(b.kind.format(), b.fingerprint, b.size))
            {
                self.store.link_server_id(&b.id, id)?;
                changed = true;
            }
        }
        Ok(changed)
    }

    fn push(&self, c: &Client, flush: bool) -> Result<(), Error> {
        let device_id = self.server.account().map_or(0, |a| a.device_id);
        let mut pending = lock(&self.server.file).outbox.clone();
        // A time a book was read goes before the place and shelf it comes from, which would
        // otherwise start another one there.
        pending.sort_by_key(|c| (c.kind != "reading", c.updated_at));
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
                    if change.kind == "session" {
                        let sent = |key: &str| change.value[key].as_i64().unwrap_or(0);
                        let (seconds, pages) =
                            self.store.session_sent(&change.id, sent("seconds"), sent("pages")).map_err(local_write)?;
                        // Counted with the account's from now on, until they're asked for again.
                        let row = json!({"bookId": change.book_id, "day": change.value["day"], "seconds": seconds, "pages": pages});
                        self.server.update(|f| f.sessions.push(row)).map_err(local_write)?;
                    }
                    self.server
                        .update(|f| f.outbox.retain(|q| !(q.same_key(&change) && q.updated_at == change.updated_at)))
                        .map_err(local_write)?;
                }
                Err(Error::Status(s, _)) if refuses(s) => {
                    // Refused (bad data, no access): retry later, less and less often.
                    self.server
                        .update(|f| {
                            if let Some(q) =
                                f.outbox.iter_mut().find(|q| q.same_key(&change) && q.updated_at == change.updated_at)
                            {
                                q.attempts += 1;
                                q.retry_at = now_ms() + retry_delay(q.attempts);
                            }
                        })
                        .map_err(local_write)?;
                }
                Err(e) => return Err(e),
            }
        }
        Ok(())
    }

    /// Sends what the accounts not in use still have to send. One that can't be reached
    /// keeps it for the next time.
    fn push_others(&self) {
        let waiting: Vec<ServerFile> =
            lock(&self.server.others).accounts.iter().filter(|o| !o.outbox.is_empty()).cloned().collect();
        for other in waiting {
            let Some(account) = &other.account else { continue };
            let Some(token) = self.server.token(account) else { continue };
            let addresses: Vec<String> = std::iter::once(account.url.clone()).chain(account.away_url.clone()).collect();
            let due: Vec<&Change> = other.outbox.iter().filter(|c| c.retry_at <= now_ms()).collect();
            if due.is_empty() {
                continue;
            }
            let Some(address) = first_healthy(&addresses) else { continue };
            let client = Client::new(&address, Some(token));
            let (mut sent, mut refused) = (Vec::new(), Vec::new());
            for change in due {
                let (method, path, body) = request_for(change, account.device_id);
                match client.json(method, &path, Some(&body)) {
                    Ok(_) | Err(Error::Status(404, _)) => {
                        if change.kind == "session" {
                            let count = |key: &str| change.value[key].as_i64().unwrap_or(0);
                            let _ = self.store.session_sent(&change.id, count("seconds"), count("pages"));
                        }
                        sent.push(change);
                    }
                    Err(Error::Status(s, _)) if refuses(s) => refused.push(change),
                    Err(_) => break,
                }
            }
            let same = |a: &Change, b: &Change| a.same_key(b) && a.updated_at == b.updated_at;
            let _ = self.server.update_others(|others| {
                let Some(o) = others.iter_mut().find(|o| o.key() == other.key()) else { return };
                o.outbox.retain(|q| !sent.iter().any(|c| same(c, q)));
                for q in o.outbox.iter_mut().filter(|q| refused.iter().any(|c| same(c, q))) {
                    q.attempts += 1;
                    q.retry_at = now_ms() + retry_delay(q.attempts);
                }
            });
        }
    }

    /// Applies the server's change feed. Returns whether anything changed here.
    fn pull(&self, c: &Client) -> Result<bool, Error> {
        let (kept, known, marks, highlights) = {
            let file = lock(&self.server.file);
            (file.cursor, file.history.clone(), file.marks, file.highlights)
        };
        // The highlights kept here are queued before the server's arrive, so those aren't sent back.
        if !highlights {
            self.queue_highlights().map_err(local_write)?;
        }
        let mut cursor = kept;
        let mut changed = false;
        let (mut again, mut restored) = (false, false);
        loop {
            let page = c.json("GET", &format!("/api/sync?since={cursor}&diary=1&marks=1"), None)?;
            let history = page["history"].as_str().unwrap_or("");
            let behind = page["nextCursor"].as_i64().is_some_and(|next| next < cursor);
            let other = !history.is_empty() && history != known;
            if kept > 0 && !again && (behind || other || !marks) {
                // The cursor is from before the server was restored, or from a version that
                // couldn't tell or didn't ask for marks. Read everything, and keep the old
                // cursor until that's done.
                again = true;
                restored = behind || other && !known.is_empty();
                if restored {
                    changed |= self.refresh_library(c)?;
                    // What the backup brought back stays back. Deletions still waiting to be
                    // sent are in the outbox.
                    let books = self.server.remote_books();
                    self.store.forget_deletions(&|id| books.contains_key(id)).map_err(local_write)?;
                }
                cursor = 0;
                continue;
            }
            for item in page["changes"].as_array().map(Vec::as_slice).unwrap_or_default() {
                changed |= self.apply_change(item).map_err(local_write)?;
            }
            let next = page["nextCursor"].as_i64().unwrap_or(cursor);
            if next > cursor && !again {
                self.server.update(|f| f.cursor = next).map_err(local_write)?;
            }
            if page["hasMore"] != true || next <= cursor {
                if restored {
                    // Send what this computer has that the backup didn't; the newest wins.
                    self.reconcile().map_err(local_write)?;
                }
                if !marks {
                    self.queue_marks().map_err(local_write)?;
                    self.server.update(|f| f.marks = true).map_err(local_write)?;
                }
                if !highlights {
                    self.adopt_notes(&self.all_books()).map_err(local_write)?;
                    self.server.update(|f| f.highlights = true).map_err(local_write)?;
                }
                if again || !history.is_empty() && history != known {
                    let history = history.to_string();
                    self.server
                        .update(|f| {
                            f.cursor = next;
                            f.history = history;
                            if restored {
                                f.personal_at = 0;
                            }
                        })
                        .map_err(local_write)?;
                }
                break;
            }
            cursor = next;
        }
        Ok(changed)
    }

    fn apply_change(&self, item: &Value) -> Result<bool, String> {
        let (Some(book), Some(kind)) = (item["bookId"].as_str(), item["kind"].as_str()) else { return Ok(false) };
        let id = item["id"].as_str().unwrap_or("");
        let at = item["updatedAt"].as_i64().unwrap_or(0);
        let value = &item["value"];
        match kind {
            "book" => self.store.apply_remote_book(book, value),
            "highlight" if !id.is_empty() => {
                let before = self.store.highlights(book).iter().find(|h| h.id == id).map(|h| h.updated_at);
                if before.is_some_and(|b| b >= at) {
                    return Ok(false);
                }
                self.store.put_highlight(book, id, at, value.clone())?;
                Ok(true)
            }
            "mark" if !id.is_empty() => {
                let had = self.store.state(book).marks.get(id).map(|m| m.updated_at);
                if had.is_some_and(|had| had >= at) {
                    return Ok(false);
                }
                self.store.put_mark(book, id, at, value.clone())?;
                Ok(true)
            }
            "collection" if !id.is_empty() => {
                let deleted = value["deleted"].as_bool().unwrap_or(false);
                self.store.set_collection(book, id, deleted, at)?;
                Ok(true)
            }
            "review" | "reading" => {
                let had = self.store.state(book).diary.get(&format!("{kind}/{id}")).map(|i| i.updated_at);
                if had.is_some_and(|had| had >= at) {
                    return Ok(false);
                }
                self.store.put_diary(book, kind, id, at, value.clone())?;
                Ok(true)
            }
            _ => Ok(false),
        }
    }

    /// Reading settings: the newer of the server's and ours wins.
    fn sync_settings(&self, c: &Client) -> Result<bool, Error> {
        let remote = c.json("GET", "/api/me/settings", None)?;
        let remote_at = remote["updatedAt"].as_i64().unwrap_or(0);
        let local = self.store.settings();
        let local_at = local.as_ref().map_or(0, |s| s.updated_at);
        if remote_at > local_at && remote["settings"].is_object() {
            self.store.put_settings(remote["settings"].clone(), remote_at).map_err(local_write)?;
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

    /// Saved filters, shelves, the order of collections and goals: the newer edit wins. A
    /// filter by one of this computer's folders stays here.
    fn sync_items(&self, c: &Client) -> Result<bool, Error> {
        let theirs = optional(c.json("GET", "/api/me/items?deleted=1", None))?;
        let Ok(theirs) = serde_json::from_value::<Vec<UserItem>>(theirs) else { return Ok(false) };
        let known: HashMap<(String, String), i64> =
            theirs.iter().map(|i| ((i.kind.clone(), i.id.clone()), i.updated_at)).collect();
        let changed = self.store.put_items(theirs).map_err(local_write)?;
        for item in self.store.items() {
            let key = (format!("{}/{}", item.kind, item.id), item.updated_at);
            if known.get(&(item.kind.clone(), item.id.clone())).is_some_and(|at| *at >= item.updated_at)
                || item.only_here()
                || lock(&self.server.live).refused.contains(&key)
            {
                continue;
            }
            let body = json!({"value": item.value, "deleted": item.deleted(), "updatedAt": item.updated_at});
            match c.json("PUT", &format!("/api/me/items/{}/{}", item.kind, item.id), Some(&body)) {
                Ok(_) => {}
                Err(Error::Status(400 | 404 | 405, _)) => {
                    lock(&self.server.live).refused.insert(key);
                }
                Err(e) => return Err(e),
            }
        }
        Ok(changed)
    }

    /// The account's time spent reading, and the reading lists kept on the server.
    fn refresh_personal(&self, c: &Client) -> Result<bool, Error> {
        let sessions = optional(c.json("GET", "/api/me/sessions", None))?.as_array().cloned().unwrap_or_default();
        let mut lists = Vec::new();
        for list in optional(c.json("GET", "/api/lists", None))?.as_array().into_iter().flatten() {
            let id = list["id"].as_str().unwrap_or("");
            lists.extend(list_of(&optional(c.json("GET", &format!("/api/lists/{id}"), None))?));
        }
        let changed = self
            .server
            .update(|f| {
                let changed = f.sessions != sessions || json!(f.lists) != json!(lists);
                f.sessions = sessions;
                f.lists = lists;
                f.personal_at = now_ms();
                changed
            })
            .map_err(local_write)?;
        self.store.drop_sent_sessions().map_err(local_write)?;
        Ok(changed)
    }

    /// Queues the bookmarks and page notes of books the server also has.
    fn queue_marks(&self) -> Result<(), String> {
        let marks = self.store.states().into_iter().flat_map(|(book, st)| {
            st.marks.into_values().map(move |m| Change::new("mark", &book, &m.id, m.updated_at, m.value))
        });
        self.server.enqueue_all(marks.collect())
    }

    /// Queues the highlights of books the server also has.
    fn queue_highlights(&self) -> Result<(), String> {
        let highlights = self.store.states().into_iter().flat_map(|(book, st)| {
            st.highlights.into_values().map(move |h| Change::new("highlight", &book, &h.id, h.updated_at, h.value))
        });
        self.server.enqueue_all(highlights.collect())
    }

    /// After signing in: queue this computer's reading of books the server also
    /// has, so both sides end up with the newer values.
    fn reconcile(&self) -> Result<(), String> {
        let books = self.server.remote_books();
        self.queue_marks()?;
        self.queue_highlights()?;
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
                ))?;
            }
            if st.status_updated_at > 0 {
                self.server.enqueue(Change::new(
                    "status",
                    &id,
                    "",
                    st.status_updated_at,
                    json!({"status": st.status}),
                ))?;
            }
            if let Some(at) = st.last_opened_at {
                self.server.enqueue(Change::new("opened", &id, "", at, json!({"opened": true})))?;
            }
            for item in st.diary.values() {
                self.server.enqueue(Change::new(&item.kind, &id, &item.id, item.updated_at, item.value.clone()))?;
            }
        }
        for (id, x) in self.store.sessions() {
            if x.seconds > x.sent_seconds || x.pages > x.sent_pages {
                let value = json!({"day": x.day, "seconds": x.seconds, "pages": x.pages});
                self.server.enqueue(Change::new("session", &x.book_id, &id, now_ms(), value))?;
            }
        }
        for (name, members) in self.store.collections() {
            for (id, at) in members {
                if books.contains_key(&id) {
                    self.server.enqueue(Change::new("collection", &id, &name, at, json!({"deleted": false})))?;
                }
            }
        }
        Ok(())
    }

    fn forget_token(&self) {
        if let Some(a) = self.server.account() {
            self.server.forget_secret(&a);
        }
        lock(&self.server.live).token = None;
    }

    // --- endpoints (/api/local/server/...) -----------------------------------------

    pub(crate) fn server_status(&self) -> Response {
        Response::json(&self.server.status(self.downloaded_books().len())).no_store()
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
        let away = match body["away"].as_str().map(str::trim).filter(|a| !a.is_empty()) {
            Some(a) => match server_address(a) {
                Ok(a) if a != address => Some(a),
                Ok(_) => None,
                Err(e) => return Response::error(400, &format!("Away address: {e}")),
            },
            None => None,
        };
        let username = body["username"].as_str().unwrap_or("").trim().to_string();
        let password = body["password"].as_str().unwrap_or("");
        if username.is_empty() || password.is_empty() {
            return Response::error(400, "Enter your username and password.");
        }
        let device = match body["deviceName"].as_str() {
            Some(name) if !name.is_empty() => name.to_string(),
            _ => device_name(),
        };
        let mut login = json!({
            "username": username, "password": password, "client": "device",
            "deviceName": device, "platform": platform(),
        });
        // From an authenticator app, once the server asked for one (428). An older server
        // doesn't know the field.
        if let Some(code) = body["code"].as_str().filter(|c| !c.trim().is_empty()) {
            login["code"] = json!(code);
        }
        // Home first; away when home can't be reached (signing in away from home).
        let mut used = address.clone();
        let ask = |address: &str| {
            let client = Client::new(address, None);
            client.same_api()?;
            client.json("POST", "/api/auth/login", Some(&login))
        };
        let mut attempt = ask(&address);
        if let (Err(Error::Network(_)), Some(away)) = (&attempt, &away) {
            used = away.clone();
            attempt = ask(away);
        }
        let reply = match attempt {
            Ok(r) => r,
            Err(Error::Status(401, _)) => {
                // A new server has no accounts: every sign-in fails until one is made.
                let setup = Client::new(&used, None).json("GET", "/api/setup", None);
                if setup.is_ok_and(|s| s["needsSetup"] == true) {
                    return Response::error(
                        409,
                        &format!(
                            "This server has no accounts yet. Open {used} in a browser to create the \
                             administrator account, then sign in here."
                        ),
                    );
                }
                return Response::error(401, "The username or password isn't right.");
            }
            Err(Error::Status(404 | 405, _)) => return Response::error(422, "That address isn't a Monterrey server."),
            Err(Error::Status(s, m)) => return Response::error(s, &m),
            Err(e) => return Response::error(502, &e.message()),
        };
        self.signed_in(&reply, &body, address, away, used, device)
    }

    /// Follows an invite link (B14.2). Without a password it tells whose invite it is;
    /// with one, it sets the password, or makes the new reader, and signs this computer in.
    pub(crate) fn join(&self, body: Value) -> Response {
        let Some((address, invite)) = invite_link(body["link"].as_str().unwrap_or("")) else {
            return Response::error(
                400,
                "That isn't an invite link. Copy all of it, up to the end of the letters after the #.",
            );
        };
        let address = match server_address(address) {
            Ok(a) => a,
            Err(e) => return Response::error(400, &e),
        };
        let password = body["password"].as_str().unwrap_or("");
        let device = device_name();
        let mut ask = json!({"invite": invite});
        if !password.is_empty() {
            ask = json!({
                "invite": invite, "username": body["username"].as_str().unwrap_or("").trim(), "password": password,
                "client": "device", "deviceName": device, "platform": platform(),
            });
        }
        let reply = match Client::new(&address, None).json("POST", "/api/auth/join", Some(&ask)) {
            Ok(r) => r,
            // An address that isn't a server, or one from before invites, knows nothing of them.
            Err(Error::Status(404 | 405, m)) if !m.contains("invite") => {
                return Response::error(422, "That address isn't a Monterrey server, or it's too old for invites.");
            }
            Err(Error::Status(s, m)) => return Response::error(s, &m),
            Err(e) => return Response::error(502, &e.message()),
        };
        if password.is_empty() {
            return Response::json(&json!({
                "username": reply["username"], "new": reply["new"] == true, "label": address_label(&address),
            }))
            .no_store();
        }
        self.signed_in(&reply, &body, address.clone(), None, address, device)
    }

    /// Keeps the account a sign-in answered with, and loads its library. `used` is which of
    /// the addresses answered.
    pub(crate) fn signed_in(
        &self,
        reply: &Value,
        body: &Value,
        address: String,
        away: Option<String>,
        used: String,
        device: String,
    ) -> Response {
        let Some(token) = reply["token"].as_str().filter(|t| !t.is_empty()).map(String::from) else {
            return Response::error(502, "The server didn't return a device token. Is it up to date?");
        };
        let name = body["name"].as_str().map(str::trim).filter(|n| !n.is_empty()).map(String::from);
        let account = Account {
            name: name.unwrap_or_else(|| address_label(&address)),
            url: address,
            username: reply["user"]["username"].as_str().or(body["username"].as_str()).unwrap_or("").to_string(),
            user_id: reply["user"]["id"].as_i64().unwrap_or(0),
            device_id: reply["device"]["id"].as_i64().unwrap_or(0),
            device_name: device,
            away_url: away,
        };
        // Another server or user: the account in use is kept for later. One signed in to
        // before keeps its queue.
        let _sync = lock(&self.server.sync_lock);
        let same = |a: &Account| a.url == account.url && a.user_id == account.user_id;
        let previous = self.server.account();
        let changed = if previous.as_ref().is_some_and(same) {
            self.server.update(|f| {
                f.account = Some(account.clone());
                f.library_at = 0;
            })
        } else {
            let known = lock(&self.server.others)
                .accounts
                .iter()
                .find(|o| o.account.as_ref().is_some_and(same))
                .cloned()
                .unwrap_or_default();
            self.use_account(ServerFile { account: Some(account.clone()), library_at: 0, ..known }, true)
        };
        if let Err(error) = changed {
            let _ = Client::new(&used, Some(token)).json("POST", "/api/auth/logout", None);
            return Response::error(507, &error);
        }
        if let Some(p) = previous.filter(same) {
            self.server.forget_secret(&p);
        }
        lock(&self.server.tokens).insert(account.key(), token.clone());
        let keychain = self.server.secrets.set(&account.key(), &token);
        {
            let mut live = lock(&self.server.live);
            let active = account.away_url.is_some().then(|| used.clone());
            *live = Live { token: Some(token.clone()), active, probed: Some(Instant::now()), ..Live::default() };
            if let Err(e) = keychain {
                live.keychain_error =
                    format!("Signed in for this session only: the system keychain couldn't store the sign-in ({e}).");
            }
        }
        let client = Client::new(&used, Some(token));
        let loaded = self.refresh_library(&client);
        self.server.record(&loaded.as_ref().map(|_| ()).map_err(Clone::clone));
        if loaded.is_ok()
            && let Err(error) = self.reconcile()
        {
            return Response::error(507, &error);
        }
        self.server.wake(true);
        self.server_status()
    }

    /// Puts `next` in use: another account, or none. `keep` leaves the last one signed in,
    /// with its books, queue and unsent changes. The caller holds the sync lock.
    fn use_account(&self, mut next: ServerFile, keep: bool) -> Result<(), String> {
        let last = lock(&self.server.file).clone();
        next.left_private = self.private_downloads(&last);
        let key = next.key();
        let items = std::mem::take(&mut next.items);
        // The filters and shelves of one account aren't the other's. Those made before the
        // first sign-in go to that account.
        let swap = last.account.is_some() && key.is_some();
        if keep && last.account.is_some() {
            let kept = self.store.items().into_iter().filter(|item| !item.only_here()).collect();
            let last = ServerFile { items: kept, ..last };
            self.server.update_others(|others| others.insert(0, last))?;
        }
        self.server.update(|f| *f = next)?;
        // If this isn't saved, the account is in both files, which the next start puts right.
        let _ = self.server.update_others(|others| others.retain(|o| o.key() != key));
        if swap {
            self.store.swap_items(items)?;
        }
        for t in lock(&self.server.transfers).values() {
            lock(t).cancelled = true;
        }
        self.store.cache.keep_remote(self.server.remote_ids());
        Ok(())
    }

    /// The downloaded books that are private to the account in use, or to those before it.
    fn private_downloads(&self, file: &ServerFile) -> BTreeSet<String> {
        let mut ids: BTreeSet<String> =
            file.left_private.iter().filter(|id| !file.books.contains_key(*id)).cloned().collect();
        ids.extend(self.every_book().into_iter().filter(|b| !b.remote && file.private.holds(b)).map(|b| b.id));
        ids
    }

    /// Starts syncing with the account just put in use.
    fn go_live(&self) {
        let token = self.server.account().and_then(|a| self.server.token(&a));
        let expired = token.is_none() && self.server.account().is_some();
        *lock(&self.server.live) = Live { token, expired, ..Live::default() };
        self.server.wake(true);
        self.server.wake_downloads();
        self.server.notify();
    }

    /// Uses another of the accounts signed in to (B12.5).
    pub(crate) fn switch_server(&self, body: Value) -> Response {
        let _sync = lock(&self.server.sync_lock);
        let next =
            lock(&self.server.others).accounts.iter().find(|o| o.key().as_deref() == body["key"].as_str()).cloned();
        let Some(next) = next else { return Response::error(404, "You aren't signed in to that server.") };
        if let Err(error) = self.use_account(next, true) {
            return Response::error(507, &error);
        }
        self.go_live();
        self.server_status()
    }

    /// Signs out of the server in use, and goes on with the one used before it, if any.
    pub(crate) fn sign_out(&self) -> Response {
        let _sync = lock(&self.server.sync_lock);
        let previous = self.server.account();
        let client = self.server.client();
        self.discard_queue();
        let next = lock(&self.server.others).accounts.first().cloned().unwrap_or_default();
        if let Err(error) = self.use_account(next, false) {
            return Response::error(507, &error);
        }
        if let Some(a) = previous {
            self.server.forget_secret(&a);
        }
        self.go_live();
        if let Some(c) = client {
            // Revoke the token on the server when it's reachable (best effort).
            let _ = c.json("POST", "/api/auth/logout", None);
        }
        self.server_status()
    }

    /// A request to the account's own endpoints. A refused token marks the sign-in expired.
    pub(crate) fn account_call(&self, method: &str, path: &str, body: Option<&Value>) -> Result<Value, Response> {
        let Some(client) = self.server.client() else { return Err(Response::error(409, "Sign in to a server first.")) };
        client.json(method, path, body).map_err(|e| {
            if e.signed_out() {
                self.server.record(&Err(e));
                self.forget_token();
                self.server.notify();
                return Response::error(401, "The server signed this computer out. Sign in again.");
            }
            match e {
                Error::Status(s, m) => Response::error(s, &m),
                e => Response::error(502, &e.message()),
            }
        })
    }

    /// Passes a request on to the signed-in server, and its answer back.
    pub(crate) fn server_call(&self, method: &str, path: &str, body: Option<&Value>) -> Response {
        match self.account_call(method, path, body) {
            Ok(reply) => Response::json(&reply).no_store(),
            Err(refused) => refused,
        }
    }

    /// Changes the account's password. The server signs out every device, and gives this one
    /// a new token. An older server doesn't, so it signs back in with the new password.
    pub(crate) fn change_password(&self, body: Value) -> Response {
        let current = body["current"].as_str().unwrap_or("");
        let new = body["new"].as_str().unwrap_or("");
        if current.is_empty() || new.is_empty() {
            return Response::error(400, "Enter your current and new passwords.");
        }
        let Some(account) = self.server.account() else { return Response::error(409, "Sign in to a server first.") };
        let used = lock(&self.server.live).active.clone().unwrap_or_else(|| account.url.clone());
        let reply = {
            // No sync with the old token while it's being revoked.
            let _sync = lock(&self.server.sync_lock);
            let change = json!({"current": current, "new": new});
            match self.account_call("POST", "/api/me/password?stay", Some(&change)) {
                Ok(reply) => {
                    self.forget_token();
                    reply
                }
                Err(r) if r.status == 403 => return Response::error(403, "The current password isn't right."),
                Err(r) => return r,
            }
        };
        if reply["token"].is_string() {
            let device = account.device_name.clone();
            return self.signed_in(&reply, &json!({"name": account.name}), account.url, account.away_url, used, device);
        }
        let again = self.sign_in(json!({
            "address": account.url, "away": account.away_url, "name": account.name,
            "username": account.username, "password": new, "deviceName": account.device_name,
        }));
        if again.status != 200 {
            lock(&self.server.live).expired = true;
            self.server.notify();
            return Response::error(401, "Your password was changed. Sign in again with the new password.");
        }
        again
    }

    /// Sets or clears the away address, then picks the address to use.
    pub(crate) fn set_addresses(&self, body: Value) -> Response {
        let Some(account) = self.server.account() else { return Response::error(409, "Sign in to a server first.") };
        let away = match body["away"].as_str().map(str::trim).filter(|a| !a.is_empty()) {
            Some(a) => match server_address(a) {
                Ok(a) if a == account.url => return Response::error(400, "The away address is the same as home."),
                Ok(a) => Some(a),
                Err(e) => return Response::error(400, &e),
            },
            None => None,
        };
        if let Err(error) = self.server.update(|f| {
            if let Some(a) = f.account.as_mut() {
                a.away_url = away;
            }
        }) {
            return Response::error(507, &error);
        }
        self.server.choose_address(true);
        self.server.wake(false);
        self.server_status()
    }

    /// The account's devices and browsers, as the server lists them.
    pub(crate) fn devices(&self) -> Response {
        match self.account_call("GET", "/api/me/devices", None) {
            Ok(list) => Response::json(&list).no_store(),
            Err(r) => r.no_store(),
        }
    }

    /// Renames one of the account's devices, this computer included.
    pub(crate) fn rename_device(&self, id: &str, body: Value) -> Response {
        let Ok(id) = id.parse::<i64>() else { return Response::error(400, "bad device id") };
        let name = body["name"].as_str().unwrap_or("").trim().to_string();
        if name.is_empty() || name.len() > 64 {
            return Response::error(400, "Enter a name of up to 64 characters.");
        }
        if let Err(r) = self.account_call("PATCH", &format!("/api/me/devices/{id}"), Some(&json!({"name": name}))) {
            return r;
        }
        if let Err(error) = self.server.update(|f| {
            if let Some(a) = f.account.as_mut().filter(|a| a.device_id == id) {
                a.device_name = name;
            }
        }) {
            return Response::error(507, &error);
        }
        self.devices()
    }

    /// Signs one of the account's other devices out. This computer signs out with Sign out.
    pub(crate) fn revoke_device(&self, id: &str) -> Response {
        let Ok(id) = id.parse::<i64>() else { return Response::error(400, "bad device id") };
        if self.server.account().is_some_and(|a| a.device_id == id) {
            return Response::error(409, "Use Sign out to sign this computer out.");
        }
        match self.account_call("DELETE", &format!("/api/me/devices/{id}"), None) {
            Ok(_) => self.devices(),
            Err(r) => r,
        }
    }

    pub(crate) fn sync_request(&self) -> Response {
        if self.server.client().is_none() {
            return Response::error(409, "Sign in to a server first.");
        }
        {
            let mut file = lock(&self.server.file);
            (file.library_at, file.personal_at) = (0, 0);
        }
        let _ = self.sync_now(true);
        self.server_status()
    }

    /// Why a server book can't be downloaded, or its file extension.
    fn downloadable(&self, id: &str) -> Result<(RemoteBook, &'static str), Response> {
        let Some(rb) = self.server.remote_book(id) else { return Err(Response::error(404, "book not found")) };
        let ext = match rb.summary["format"].as_str() {
            Some("epub") => "epub",
            Some("cbz") => "cbz",
            Some("cbr") => "cbr",
            Some("pdf") => "pdf",
            _ => {
                return Err(Response::error(422, "This server book format can’t be downloaded by Monterrey Desktop.")
                    .no_store());
            }
        };
        if let Some(message) = remote_as_book(id, &rb).reading_unavailable() {
            return Err(Response::error(422, message).no_store());
        }
        Ok((rb, ext))
    }

    /// Queues a server book to download for offline reading (PAR-3). The queue is
    /// kept with the account, so it carries on after a restart; [`Core::run_downloads`]
    /// works through it.
    pub(crate) fn download(&self, body: Value) -> Response {
        // Several at once, from a series, a list or a selection: what's here already or
        // can't be downloaded is left out.
        if let Ok(ids) = serde_json::from_value::<Vec<String>>(body["ids"].clone()) {
            let ids: Vec<String> = ids.into_iter().filter(|id| self.downloadable(id).is_ok()).collect();
            return match self.queue_downloads(&ids) {
                Ok(queued) => Response::json(&json!({"queued": queued})).no_store(),
                Err(r) => r,
            };
        }
        let Some(id) = body["id"].as_str().filter(|id| crate::cache::component(id)) else {
            return Response::error(400, "id is required");
        };
        match self.queue_downloads(&[id.to_string()]) {
            Ok(_) => {
                let mut r = Response::json(&self.download_state(id)).no_store();
                r.status = 202;
                r
            }
            Err(r) => r,
        }
    }

    /// Adds books to the download queue (a paused or failed one is queued again);
    /// the ones already downloaded are left out. Returns the ids queued.
    fn queue_downloads(&self, ids: &[String]) -> Result<Vec<String>, Response> {
        let mut queued = Vec::new();
        for id in ids {
            if self.store.book(id).is_some() {
                continue;
            }
            self.downloadable(id)?;
            queued.push(id.clone());
        }
        if self.server.client().is_none() {
            return Err(Response::error(409, "Sign in to the server first."));
        }
        self.server
            .update(|f| {
                for id in &queued {
                    match f.queue.iter_mut().find(|q| &q.id == id) {
                        Some(q) => {
                            q.paused = false;
                            q.error.clear();
                        }
                        None => f.queue.push(Queued {
                            id: id.clone(),
                            paused: false,
                            error: String::new(),
                            added_at: now_ms(),
                        }),
                    }
                }
            })
            .map_err(|e| Response::error(507, &e))?;
        self.server.wake_downloads();
        Ok(queued)
    }

    /// Downloads what's queued, one book at a time, until nothing is ready: the
    /// queue is empty, paused, failed, or the server can't be reached. The download
    /// thread runs this; tests call it directly.
    pub fn run_downloads(&self) {
        loop {
            let next =
                lock(&self.server.file).queue.iter().find(|q| !q.paused && q.error.is_empty()).map(|q| q.id.clone());
            let Some(id) = next else { return };
            let part = self.part_path(&id);
            let outcome = self.fetch(&id, &part);
            if matches!(outcome, Err(Fail::Cancelled | Fail::Error(_))) {
                let _ = fs::remove_file(&part);
            }
            let _ = self.server.update(|f| match &outcome {
                Ok(()) | Err(Fail::Cancelled) => f.queue.retain(|q| q.id != id),
                Err(Fail::Paused) => f.queue.iter_mut().filter(|q| q.id == id).for_each(|q| q.paused = true),
                Err(Fail::Error(e)) => f.queue.iter_mut().filter(|q| q.id == id).for_each(|q| q.error = e.clone()),
                Err(Fail::Offline(_)) => {}
            });
            lock(&self.server.transfers).remove(&id);
            self.server.notify();
            match outcome {
                Ok(()) => {
                    let _ = self.keep_under_limit();
                }
                Err(Fail::Offline(e)) => {
                    lock(&self.server.live).download_error = e;
                    return;
                }
                _ => {}
            }
            lock(&self.server.live).download_error.clear();
        }
    }

    /// Stops the download queue and deletes its partial files (signing out).
    fn discard_queue(&self) {
        for t in lock(&self.server.transfers).values() {
            lock(t).cancelled = true;
        }
        for q in lock(&self.server.file).queue.clone() {
            let _ = fs::remove_file(self.part_path(&q.id));
        }
    }

    fn part_path(&self, id: &str) -> PathBuf {
        self.server.downloads_dir().join(format!(".monterrey-{id}.part"))
    }

    /// Downloads one book into `part`, resuming what's there, then adds it to the
    /// library linked to the server's id, so its reading state keeps syncing.
    fn fetch(&self, id: &str, part: &Path) -> Result<(), Fail> {
        if self.store.book(id).is_some() {
            return Ok(());
        }
        let (rb, ext) = self.downloadable(id).map_err(|r| Fail::Error(response_message(&r)))?;
        let Some(client) = self.server.client() else {
            return Err(Fail::Offline("Sign in to the server first.".into()));
        };
        let account = self.server.account().map(|account| (account.key(), account.device_id));
        let transfer = {
            let mut active = lock(&self.server.transfers);
            let transfer = Arc::new(Mutex::new(Transfer { active: true, ..Default::default() }));
            active.insert(id.to_owned(), transfer.clone());
            TransferGuard(transfer)
        };
        let dir = self.server.downloads_dir().to_path_buf();
        fs::create_dir_all(&dir).map_err(|e| Fail::Error(e.to_string()))?;
        let stopped = || {
            let state = lock(&transfer.0);
            if state.cancelled {
                Some(Fail::Cancelled)
            } else if state.pausing {
                Some(Fail::Paused)
            } else {
                None
            }
        };
        let downloaded = match client.download(&format!("/api/books/{id}/file"), part, |received, total| {
            let mut state = lock(&transfer.0);
            state.received = received;
            state.total = total.or((rb.summary["fileSize"].as_u64()).filter(|size| *size > 0));
            !state.cancelled && !state.pausing
        }) {
            Ok(n) => n,
            Err(e) => {
                if let Some(stop) = stopped() {
                    return Err(stop);
                }
                if e.signed_out() {
                    self.server.record(&Err(e));
                    self.forget_token();
                    return Err(Fail::Offline("The server signed this computer out. Sign in again.".into()));
                }
                if matches!(e, Error::Network(_)) || matches!(e, Error::Status(s, _) if s >= 500) {
                    self.server.record(&Err(e.clone()));
                    return Err(Fail::Offline(e.message()));
                }
                return Err(Fail::Error(e.message()));
            }
        };
        let fingerprint = fingerprint(part).map_err(|e| Fail::Error(e.to_string()))?;
        let _sync = lock(&self.server.sync_lock);
        {
            let mut state = lock(&transfer.0);
            if state.cancelled || self.server.account().map(|account| (account.key(), account.device_id)) != account {
                return Err(Fail::Cancelled);
            }
            state.publishing = true;
        }
        // The server's ETag is its fingerprint of the file: a mismatch is a broken download.
        if downloaded.etag.as_ref().is_some_and(|t| t.len() == 32 && *t != fingerprint) {
            return Err(Fail::Error("The download didn't arrive complete. Try again.".into()));
        }
        let local_id = &fingerprint[..20];
        // The same file is already in a library folder: link that copy instead.
        if self.store.book(local_id).is_some_and(|book| {
            book.fingerprint == fingerprint
                && book.server_id.as_deref().is_none_or(|target| target == id)
                && book.source_available()
        }) {
            let _ = fs::remove_file(part);
            return self.store.link_server_id(local_id, id).map_err(Fail::Error);
        }
        let title = rb.summary["title"].as_str().unwrap_or(id);
        let ext = download_extension(ext, downloaded.mime.as_deref());
        let mut name = downloaded.name.unwrap_or_else(|| format!("{}.{ext}", safe_name(title)));
        if !name.to_lowercase().ends_with(&format!(".{ext}")) {
            name.push('.');
            name.push_str(ext);
        }
        let dest = unique_path(&dir.join(name));
        fs::rename(part, &dest).map_err(|e| Fail::Error(e.to_string()))?;
        match self.store.add_file(&dest, Some(&dir)) {
            Ok(new_id) => self.store.link_server_id(&new_id, id).map_err(Fail::Error),
            Err(e) => {
                let _ = fs::remove_file(&dest);
                Err(Fail::Error(format!("The downloaded file couldn't be read: {e}")))
            }
        }
    }

    /// Where a book is in the queue: "downloading", "queued", "paused", "failed", or
    /// "none" (not queued: downloaded, or never asked for).
    fn download_state(&self, id: &str) -> Value {
        let transfer = lock(&self.server.transfers).get(id).cloned();
        let queued = lock(&self.server.file).queue.iter().find(|q| q.id == id).cloned();
        let part = fs::metadata(self.part_path(id)).map(|m| m.len()).ok();
        let total = self.server.remote_book(id).and_then(|rb| rb.summary["fileSize"].as_u64()).filter(|n| *n > 0);
        if let Some(t) = transfer.filter(|t| lock(t).active) {
            let t = lock(&t);
            return json!({"id": id, "state": "downloading", "active": true, "cancelling": t.cancelled,
                "pausing": t.pausing, "finishing": t.publishing, "received": t.received, "total": t.total.or(total)});
        }
        let state = match &queued {
            None => "none",
            Some(q) if !q.error.is_empty() => "failed",
            Some(q) if q.paused => "paused",
            Some(_) => "queued",
        };
        json!({"id": id, "state": state, "active": false, "received": part, "total": total,
            "error": queued.map(|q| q.error).unwrap_or_default()})
    }

    /// A download's state; `action` cancels, pauses or resumes it.
    pub(crate) fn download_progress(&self, id: &str, action: &str) -> Response {
        let transfer = lock(&self.server.transfers).get(id).cloned().filter(|t| lock(t).active);
        match action {
            "cancel" => {
                if let Some(t) = &transfer {
                    let mut t = lock(t);
                    if !t.publishing {
                        t.cancelled = true;
                    }
                } else {
                    let _ = fs::remove_file(self.part_path(id));
                    if let Err(e) = self.server.update(|f| f.queue.retain(|q| q.id != id)) {
                        return Response::error(507, &e);
                    }
                }
            }
            "pause" => {
                if let Some(t) = &transfer {
                    lock(t).pausing = true;
                }
                if let Err(e) =
                    self.server.update(|f| f.queue.iter_mut().filter(|q| q.id == id).for_each(|q| q.paused = true))
                {
                    return Response::error(507, &e);
                }
            }
            "resume" => {
                if let Err(e) = self.server.update(|f| {
                    f.queue.iter_mut().filter(|q| q.id == id).for_each(|q| {
                        q.paused = false;
                        q.error.clear();
                    })
                }) {
                    return Response::error(507, &e);
                }
                self.server.wake_downloads();
            }
            _ => {}
        }
        self.server.notify();
        Response::json(&self.download_state(id)).no_store()
    }

    /// The queue and the space downloads take, for the Server page.
    pub(crate) fn downloads(&self) -> Response {
        let queue = lock(&self.server.file).queue.clone();
        let hidden = self.server.locked_away();
        let items: Vec<Value> = queue
            .iter()
            .map(|q| {
                let mut v = self.download_state(&q.id);
                v["title"] =
                    self.server.remote_book(&q.id).map(|rb| rb.summary["title"].clone()).unwrap_or(Value::Null);
                if self.server.remote_book(&q.id).is_some_and(|rb| hidden.holds(&remote_as_book(&q.id, &rb))) {
                    v["title"] = json!(PRIVATE);
                }
                v
            })
            .collect();
        Response::json(&json!({
            "items": items,
            "used": self.downloaded_books().iter().map(|b| b.size).sum::<u64>(),
            "limit": lock(&self.server.file).storage_limit,
            "error": lock(&self.server.live).download_error,
        }))
        .no_store()
    }

    /// Books downloaded from the server in use, in the managed downloads folder. Those of
    /// other accounts are left to them.
    fn downloaded_books(&self) -> Vec<Book> {
        let canonical = self.server.downloads_canonical();
        let mut books = self.store.books();
        books.retain(|b| {
            self.server.is_download(b, &canonical) && !self.server.on_another(b.server_id.as_deref().unwrap_or(&b.id))
        });
        books
    }

    /// Deletes a downloaded copy; the book stays listed from the server, with its state.
    fn delete_download(&self, b: &Book) -> Result<(), String> {
        self.store.remove_book(&b.id)?;
        match fs::remove_file(&b.path) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
                Err(format!("Removed from the library, but the downloaded file remains. {e}"))
            }
            _ => Ok(()),
        }
    }

    /// Finished books, oldest finished first.
    fn finished_downloads(&self) -> Vec<Book> {
        let mut done: Vec<(i64, Book)> = self
            .downloaded_books()
            .into_iter()
            .filter_map(|b| {
                // A downloaded copy keeps its reading state under the server's id.
                let st = self.store.state(b.server_id.as_deref().unwrap_or(&b.id));
                (st.status == "finished").then_some((st.status_updated_at, b))
            })
            .collect();
        done.sort_by_key(|(at, _)| *at);
        done.into_iter().map(|(_, b)| b).collect()
    }

    /// "Remove finished books": deletes the downloaded copies of finished books.
    pub(crate) fn remove_finished(&self) -> Response {
        let mut removed = 0;
        for b in self.finished_downloads() {
            if let Err(e) = self.delete_download(&b) {
                return Response::error(500, &e);
            }
            removed += 1;
        }
        self.server.notify();
        Response::json(&json!({"removed": removed}))
    }

    /// Keeps downloads under the storage limit by deleting finished books, oldest
    /// finished first. Unfinished books are never removed. Returns how many went.
    fn keep_under_limit(&self) -> Result<usize, String> {
        let limit = lock(&self.server.file).storage_limit;
        if limit == 0 {
            return Ok(0);
        }
        let mut used: u64 = self.downloaded_books().iter().map(|b| b.size).sum();
        let mut removed = 0;
        for b in self.finished_downloads() {
            if used <= limit {
                break;
            }
            self.delete_download(&b)?;
            used = used.saturating_sub(b.size);
            removed += 1;
        }
        if removed > 0 {
            self.server.notify();
        }
        Ok(removed)
    }

    /// Sets the storage limit for downloads, in bytes (0: none), and applies it.
    pub(crate) fn set_storage_limit(&self, body: Value) -> Response {
        let Some(limit) = body["limit"].as_u64() else { return Response::error(400, "limit is a number of bytes") };
        if let Err(e) = self.server.update(|f| f.storage_limit = limit) {
            return Response::error(507, &e);
        }
        match self.keep_under_limit() {
            Ok(_) => self.downloads(),
            Err(e) => Response::error(500, &e),
        }
    }

    /// "Download next 3 in series": queues the next `count` books in a server book's
    /// series, after it by series number, leaving out finished ones.
    pub(crate) fn download_next(&self, body: Value) -> Response {
        let Some(id) = body["id"].as_str() else { return Response::error(400, "id is required") };
        let count = body["count"].as_u64().unwrap_or(3).clamp(1, 20) as usize;
        let Some(rb) = self.server.remote_book(id) else { return Response::error(404, "book not found") };
        let this = remote_as_book(id, &rb);
        let (Some(index), false) = (this.series_index, this.series.is_empty()) else {
            return Response::error(422, "This book isn't numbered in a series.");
        };
        let mut next: Vec<(f64, String)> = self
            .server
            .remote_books()
            .iter()
            .map(|(other, rb)| (other, remote_as_book(other, rb)))
            .filter(|(other, b)| {
                b.series.eq_ignore_ascii_case(&this.series)
                    && b.series_index.is_some_and(|i| i > index)
                    && self.store.state(other).status != "finished"
                    && self.downloadable(other).is_ok()
            })
            .map(|(other, b)| (b.series_index.unwrap_or(0.0), other.clone()))
            .collect();
        next.sort_by(|a, b| a.0.total_cmp(&b.0));
        let ids: Vec<String> = next.into_iter().take(count).map(|(_, id)| id).collect();
        match self.queue_downloads(&ids) {
            Ok(queued) => Response::json(&json!({"queued": queued})),
            Err(r) => r,
        }
    }

    /// Deletes a downloaded copy (the book stays on the server, with its state).
    pub(crate) fn remove_download(&self, id: &str, body: Value) -> Response {
        let Some(b) = self.store.book(id) else { return Response::error(404, "book not found") };
        if !self.server.is_download(&b, &self.server.downloads_canonical()) {
            return Response::error(400, "Only downloaded books can be removed here.");
        }
        if !b.path.to_str().is_some_and(|path| body["confirmPath"].as_str() == Some(path)) {
            return Response::error(409, "Confirm the path of the downloaded copy first.").no_store();
        }
        if let Err(error) = self.delete_download(&b) {
            return Response::error(500, &error);
        }
        self.server.notify();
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
                headers: Vec::new(),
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
        if let Some(body) = self.store.cache.remote_cover(&b.id, size, b.updated_at) {
            return Response::bytes("image/jpeg", body).cached("max-age=31536000, immutable");
        }
        let r = self.proxy(&format!("/api/books/{}/cover", b.id), &format!("size={size}"));
        if r.status == 200 {
            self.store.cache.put_remote_cover(&b.id, size, b.updated_at, &r.body);
        }
        r
    }

    /// Book detail for a server-only book: the server's (cached for offline), with
    /// this computer's reading state laid over it.
    pub(crate) fn remote_detail(&self, b: &Book) -> Response {
        let fresh = self.server.client().map(|c| c.json("GET", &format!("/api/books/{}", b.id), None));
        let mut d = match fresh {
            Some(Ok(d)) => {
                let _ = self.server.update(|f| {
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
        d["wordsPerMinute"] = json!(self.store.reading_speed());
        d["highlights"] =
            json!(st.highlights.values().filter(|h| !h.value["deleted"].as_bool().unwrap_or(false)).count());
        let server = self.server.account().map(|a| a.name).unwrap_or_default();
        d["file"]["library"] = json!(server);
        if b.reading_unavailable().is_some() {
            d["links"] = json!({});
        } else if let Some(links) = d["links"].as_object_mut() {
            links.remove("file");
        }
        d["desktop"] = json!({"local": false, "server": true, "downloaded": false, "serverName": server});
        Response::json(&d).no_store()
    }
}

fn download_extension(indexed: &'static str, mime: Option<&str>) -> &'static str {
    // A virtual issue of a multi-issue RAR is delivered as its own CBZ.
    match (indexed, mime) {
        ("cbz" | "cbr", Some("application/vnd.comicbook+zip")) => "cbz",
        ("cbz" | "cbr", Some("application/vnd.comicbook-rar")) => "cbr",
        _ => indexed,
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
        let s = Server::open(Arc::new(Profile::new(dir.clone())), Arc::new(MemorySecrets::default()));
        // Not signed in: nothing is queued.
        s.enqueue(Change::new("status", "b1", "", 1, json!({"status": "reading"}))).unwrap();
        assert!(lock(&s.file).outbox.is_empty());
        s.update(|f| {
            f.account = Some(Account {
                url: "http://127.0.0.1:1".into(),
                name: "Test".into(),
                username: "u".into(),
                user_id: 1,
                device_id: 2,
                device_name: "d".into(),
                away_url: None,
            });
            f.books.insert("b1".into(), RemoteBook { summary: json!({"id": "b1"}), added_at: 0, detail: None });
        })
        .unwrap();
        s.enqueue(Change::new("status", "b1", "", 2, json!({"status": "reading"}))).unwrap();
        s.enqueue(Change::new("status", "b1", "", 1, json!({"status": "want"}))).unwrap();
        s.enqueue(Change::new("status", "local-only", "", 3, json!({"status": "want"}))).unwrap();
        s.enqueue(Change::new("status", "b1", "", 4, json!({"status": "finished"}))).unwrap();
        let outbox = lock(&s.file).outbox.clone();
        assert_eq!(outbox.len(), 1);
        assert_eq!(outbox[0].value["status"], "finished");
        // The queue survives a restart.
        let again = Server::open(Arc::new(Profile::new(dir.clone())), Arc::new(MemorySecrets::default()));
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
        assert_eq!(download_extension("cbr", Some("application/vnd.comicbook+zip")), "cbz");
        assert_eq!(download_extension("cbr", Some("application/vnd.comicbook-rar")), "cbr");
        assert_eq!(download_extension("epub", None), "epub");
        assert_eq!(safe_name("A/B: C?"), "A_B_ C_");
        assert_eq!(safe_name("..."), "book");
    }
}
