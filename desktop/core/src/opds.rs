//! OPDS catalogs (SA-1): add a catalog by its address, browse and search it,
//! and download a book into the library.
//!
//! - Reads OPDS 1.x (Atom) and OPDS 2.0 (JSON) feeds, and finds search through
//!   an OpenSearch description or a URI template.
//! - A user name is kept with the catalog; its password goes to the OS keychain
//!   (through [`Secrets`]) and is sent only to the catalog's own origin, never
//!   to another host a feed links or redirects to.
//! - Nothing is fetched until the reader opens a catalog. The last copy of each
//!   page is kept, so a catalog opened offline shows what was last loaded.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use base64::Engine;
use quick_xml::Reader;
use quick_xml::events::{BytesStart, Event};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use ureq::Agent;
use url::Url;

use crate::api::Response;
use crate::epub::Epub;
use crate::gutenberg_cover::{Covers, Lookup};
use crate::images;
use crate::remote::{disposition_filename, local_host};
use crate::server::Secrets;
use crate::store::Store;
use crate::util::{attrs, entity, now_ms, plain_text};

const FEED_LIMIT: u64 = 8 << 20;
const IMAGE_LIMIT: u64 = 4 << 20;
/// Comic archives can be large; one issue rarely passes a few hundred MiB.
const BOOK_LIMIT: u64 = 1 << 30;
const MAX_REDIRECTS: usize = 5;
const MAX_CATALOGS: usize = 50;
/// Saved pages for offline browsing; the oldest go first.
const MAX_SAVED_PAGES: usize = 400;

const ACCEPT_FEED: &str = "application/atom+xml;profile=opds-catalog, application/atom+xml;q=0.9, \
     application/opds+json;q=0.8, application/json;q=0.7, application/xml;q=0.6, */*;q=0.1";

/// A catalog the reader added. The password is not here: it's in the keychain.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SavedCatalog {
    pub id: String,
    pub name: String,
    pub url: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub user: String,
    /// A search template to use when the feed doesn't offer a working one.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub search: String,
    #[serde(default)]
    pub added_at: i64,
}

struct Suggestion {
    name: &'static str,
    url: &'static str,
    search: &'static str,
    about: &'static str,
    /// What to type as the user name, when the catalog needs one.
    user: &'static str,
}

const SUGGESTIONS: &[Suggestion] = &[
    Suggestion {
        name: "Project Gutenberg",
        url: "https://www.gutenberg.org/ebooks.opds/",
        // Its OpenSearch description link is broken, so search uses this template.
        search: "https://www.gutenberg.org/ebooks/search.opds/?query={searchTerms}",
        about: "More than 75,000 free ebooks, most of them classics in the public domain.",
        user: "",
    },
    Suggestion {
        name: "Standard Ebooks",
        url: "https://standardebooks.org/feeds/opds",
        search: "",
        about: "Carefully produced public-domain ebooks. The catalog is for members of their Patrons \
                Circle: sign in with your Patrons Circle email address and leave the password empty.",
        user: "Patrons Circle email address",
    },
];

// ---- What the page gets -------------------------------------------------------------------------

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Feed {
    pub title: String,
    pub url: String,
    /// Pages of the catalog to go to: shelves, libraries, series lists.
    #[serde(default)]
    pub navigation: Vec<Link>,
    /// Books, and series or issues that open to a page of their own.
    #[serde(default)]
    pub entries: Vec<Entry>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub previous: Option<String>,
    /// The feed's search link: a URI template or an OpenSearch description.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub search: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub total: Option<u64>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Link {
    pub title: String,
    pub href: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub about: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub count: Option<u64>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Entry {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub authors: Vec<String>,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub summary: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cover: Option<String>,
    /// A catalog page about this entry (a series' issues, a book's formats).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub open: Option<String>,
    /// Files Monterrey reads, best first.
    #[serde(default)]
    pub formats: Vec<Format>,
    /// Labels of the files it doesn't read (Kindle, MOBI, audio).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub other_formats: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub related: Vec<Link>,
    /// OPDS page streaming (OPDS-PSE), for reading a comic without downloading it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pages: Option<Pages>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Format {
    /// epub, pdf, cbz, cbr, cb7 or cbt.
    pub kind: String,
    pub href: String,
    pub label: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<u64>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Pages {
    pub href: String,
    pub count: u64,
}

// ---- Catalogs -----------------------------------------------------------------------------------

pub(crate) struct Opds {
    secrets: Arc<dyn Secrets>,
    /// Passwords for this run only, when the keychain can't keep them.
    session: Mutex<HashMap<String, String>>,
    covers: Covers,
    /// Search templates read from OpenSearch descriptions, by description URL.
    templates: Mutex<HashMap<String, String>>,
    downloading: Mutex<HashSet<String>>,
}

#[derive(Debug, PartialEq)]
enum Failure {
    /// The catalog couldn't be reached.
    Offline,
    /// It wants a user name and password (or different ones).
    SignIn,
    Status(u16),
    TooLarge,
    Invalid(String),
}

impl Failure {
    fn response(&self, what: &str) -> Response {
        match self {
            Failure::Offline => {
                Response::error(503, &format!("Couldn't reach {what}. Check your connection and try again."))
            }
            // 403, not 401: a 401 from the app's own API means its session ended (web/src/api.ts).
            Failure::SignIn => Response::error(403, &format!("{what} needs a user name and password.")),
            Failure::Status(404 | 410) => Response::error(404, &format!("{what} doesn't have this page any more.")),
            Failure::Status(status) => {
                Response::error(502, &format!("{what} answered with an error ({status}). Try again later."))
            }
            Failure::TooLarge => Response::error(413, "This is larger than Monterrey downloads from a catalog."),
            Failure::Invalid(message) => Response::error(502, message),
        }
    }
}

/// Basic authentication for one origin.
struct Auth {
    origin: url::Origin,
    header: String,
}

impl Opds {
    pub(crate) fn new(secrets: Arc<dyn Secrets>) -> Self {
        Self {
            secrets,
            session: Mutex::default(),
            covers: Covers::new("opds-covers"),
            templates: Mutex::default(),
            downloading: Mutex::default(),
        }
    }

    fn key(id: &str) -> String {
        format!("opds:{id}")
    }

    fn password(&self, id: &str) -> Option<String> {
        if let Some(p) = self.session.lock().ok().and_then(|s| s.get(id).cloned()) {
            return Some(p);
        }
        self.secrets.get(&Self::key(id))
    }

    /// Keeps the password in the keychain, or for this run when it can't.
    /// Returns a warning when it couldn't be kept for later.
    fn keep_password(&self, id: &str, password: Option<&str>) -> Option<String> {
        let mut session = self.session.lock().unwrap_or_else(|e| e.into_inner());
        session.remove(id);
        let Some(password) = password else {
            self.secrets.delete(&Self::key(id));
            return None;
        };
        match self.secrets.set(&Self::key(id), password) {
            Ok(()) => None,
            Err(error) => {
                session.insert(id.to_string(), password.to_string());
                Some(format!("The password couldn't be saved in the keychain, so it lasts until you quit. {error}"))
            }
        }
    }

    fn auth(&self, catalog: &SavedCatalog) -> Option<Auth> {
        if catalog.user.is_empty() {
            return None;
        }
        let url = Url::parse(&catalog.url).ok()?;
        let password = self.password(&catalog.id).unwrap_or_default();
        let token = base64::engine::general_purpose::STANDARD.encode(format!("{}:{password}", catalog.user));
        Some(Auth { origin: url.origin(), header: format!("Basic {token}") })
    }

    fn catalog(store: &Store, id: &str) -> Option<SavedCatalog> {
        store.catalogs().into_iter().find(|c| c.id == id)
    }

    pub(crate) fn listing(&self, store: &Store) -> Response {
        let catalogs = store.catalogs();
        let added: HashSet<&str> = catalogs.iter().map(|c| c.url.as_str()).collect();
        let held: HashSet<String> = self.session.lock().map(|s| s.keys().cloned().collect()).unwrap_or_default();
        Response::json(&json!({
            "catalogs": catalogs.iter().map(|c| json!({
                "id": c.id,
                "name": c.name,
                "url": c.url,
                "user": c.user,
                "address": label(&c.url),
                // The keychain couldn't keep the password: it's asked for again after a restart.
                "passwordUntilQuit": held.contains(&c.id),
            })).collect::<Vec<_>>(),
            "suggestions": SUGGESTIONS.iter().filter(|s| !added.contains(s.url)).map(|s| json!({
                "name": s.name,
                "url": s.url,
                "about": s.about,
                "user": s.user,
            })).collect::<Vec<_>>(),
        }))
        .no_store()
    }

    /// Adds a catalog: `{url, name?, user?, password?}`. Its first page is
    /// loaded to check the address, and becomes the offline copy.
    pub(crate) fn add(&self, store: &Store, body: Value) -> Response {
        let text = |key: &str| body.get(key).and_then(Value::as_str).unwrap_or_default().trim().to_string();
        let url = match catalog_address(&text("url")) {
            Ok(url) => url,
            Err(message) => return Response::error(400, &message).no_store(),
        };
        let user = text("user");
        if user.chars().count() > 200 || text("name").chars().count() > 120 {
            return Response::error(400, "Use a shorter name or user name.").no_store();
        }
        let existing = store.catalogs();
        if let Some(c) = existing.iter().find(|c| c.url == url.as_str()) {
            return Response::error(409, &format!("{} is already in your catalogs.", c.name)).no_store();
        }
        if existing.len() >= MAX_CATALOGS {
            return Response::error(400, "Remove a catalog before adding another.").no_store();
        }
        // catalog_address allows plain http only on the local network.
        let password = body.get("password").and_then(Value::as_str).map(str::to_string);
        let suggestion = SUGGESTIONS.iter().find(|s| s.url == url.as_str());
        let mut catalog = SavedCatalog {
            id: new_id(url.as_str()),
            name: text("name"),
            url: url.to_string(),
            user,
            search: suggestion.map(|s| s.search.to_string()).unwrap_or_default(),
            added_at: now_ms(),
        };
        let auth = (!catalog.user.is_empty()).then(|| {
            let token = base64::engine::general_purpose::STANDARD.encode(format!(
                "{}:{}",
                catalog.user,
                password.as_deref().unwrap_or_default()
            ));
            Auth { origin: url.origin(), header: format!("Basic {token}") }
        });
        let what = if catalog.name.is_empty() { "The catalog".to_string() } else { catalog.name.clone() };
        let feed = match load_feed(&url, auth.as_ref()) {
            Ok(feed) => feed,
            Err(failure) => return failure.response(&what).no_store(),
        };
        if catalog.name.is_empty() {
            catalog.name = if feed.title.is_empty() { label(&catalog.url) } else { feed.title.clone() };
            catalog.name = catalog.name.chars().take(120).collect();
        }
        let warning = if catalog.user.is_empty() { None } else { self.keep_password(&catalog.id, password.as_deref()) };
        if let Err(error) = store.update_catalogs(|list| list.push(catalog.clone())) {
            self.keep_password(&catalog.id, None);
            return Response::error(500, &error).no_store();
        }
        save_page(store, &catalog.id, &feed);
        Response::json(&json!({ "id": catalog.id, "name": catalog.name, "warning": warning })).no_store()
    }

    pub(crate) fn remove(&self, store: &Store, id: &str) -> Response {
        let Some(catalog) = Self::catalog(store, id) else {
            return Response::error(404, "That catalog isn't in your list.").no_store();
        };
        if let Err(error) = store.update_catalogs(|list| list.retain(|c| c.id != id)) {
            return Response::error(500, &error).no_store();
        }
        self.keep_password(&catalog.id, None);
        let _ = fs::remove_dir_all(pages_dir(store).join(&catalog.id));
        self.listing(store)
    }

    /// Changes the user name and password: `{user, password}`.
    pub(crate) fn sign_in(&self, store: &Store, id: &str, body: Value) -> Response {
        let Some(mut catalog) = Self::catalog(store, id) else {
            return Response::error(404, "That catalog isn't in your list.").no_store();
        };
        let user = body.get("user").and_then(Value::as_str).unwrap_or_default().trim().to_string();
        if user.chars().count() > 200 {
            return Response::error(400, "Use a shorter user name.").no_store();
        }
        let password = body.get("password").and_then(Value::as_str).unwrap_or_default().to_string();
        catalog.user = user.clone();
        if let Err(error) = store.update_catalogs(|list| {
            if let Some(c) = list.iter_mut().find(|c| c.id == id) {
                c.user = user.clone();
            }
        }) {
            return Response::error(500, &error).no_store();
        }
        let warning = self.keep_password(id, (!user.is_empty()).then_some(password.as_str()));
        Response::json(&json!({ "id": catalog.id, "warning": warning })).no_store()
    }

    /// One page of a catalog: its first page, or `url` from one of its links.
    pub(crate) fn page(&self, store: &Store, id: &str, url: Option<&str>) -> Response {
        let Some(catalog) = Self::catalog(store, id) else {
            return Response::error(404, "That catalog isn't in your list.").no_store();
        };
        let target = match url.filter(|u| !u.is_empty()) {
            None => Url::parse(&catalog.url).ok(),
            Some(u) => linked(u),
        };
        let Some(target) = target else {
            return Response::error(400, "That link isn't a web address.").no_store();
        };
        self.show(store, &catalog, &target)
    }

    fn show(&self, store: &Store, catalog: &SavedCatalog, target: &Url) -> Response {
        match load_feed(target, self.auth(catalog).as_ref()) {
            Ok(mut feed) => {
                if feed.search.is_none() && !catalog.search.is_empty() {
                    feed.search = Some(catalog.search.clone());
                }
                save_page(store, &catalog.id, &feed);
                page_response(catalog, &feed, None)
            }
            Err(Failure::Offline) => match saved_page(store, &catalog.id, target.as_str()) {
                Some((feed, saved_at)) => page_response(catalog, &feed, Some(saved_at)),
                None => Failure::Offline.response(&catalog.name).no_store(),
            },
            Err(failure) => failure.response(&catalog.name).no_store(),
        }
    }

    /// Searches a catalog for `q`, with the search link of the page it's on.
    pub(crate) fn search(&self, store: &Store, id: &str, q: &str, link: Option<&str>) -> Response {
        let Some(catalog) = Self::catalog(store, id) else {
            return Response::error(404, "That catalog isn't in your list.").no_store();
        };
        let q = q.trim();
        if q.is_empty() || q.chars().count() > 200 {
            return Response::error(400, "Search for something with 200 characters or fewer.").no_store();
        }
        let link = link.filter(|l| !l.is_empty()).map(str::to_string).or_else(|| {
            (!catalog.search.is_empty())
                .then(|| catalog.search.clone())
                .or_else(|| saved_page(store, &catalog.id, &catalog.url).and_then(|(feed, _)| feed.search))
        });
        let Some(link) = link else {
            return Response::error(400, &format!("{} doesn't offer search.", catalog.name)).no_store();
        };
        let auth = self.auth(&catalog);
        let template = if link.contains('{') || link.contains("%7B") {
            Ok(link.clone())
        } else {
            self.description(&link, auth.as_ref())
        };
        let template = match template {
            Ok(t) => t,
            // The catalog's own template, when the description is missing or broken.
            Err(_) if !catalog.search.is_empty() && catalog.search != link => catalog.search.clone(),
            Err(failure) => return failure.response(&catalog.name).no_store(),
        };
        let Some(target) = fill(&template, q).as_deref().and_then(linked) else {
            return Response::error(502, &format!("{} has a search link Monterrey can't use.", catalog.name))
                .no_store();
        };
        self.show(store, &catalog, &target)
    }

    /// The Atom search template in an OpenSearch description.
    fn description(&self, href: &str, auth: Option<&Auth>) -> Result<String, Failure> {
        if let Some(t) = self.templates.lock().ok().and_then(|m| m.get(href).cloned()) {
            return Ok(t);
        }
        let url = linked(href).ok_or(Failure::Invalid("The search link isn't a web address.".into()))?;
        let mut bytes = Vec::new();
        let fetched =
            fetch(&url, auth, "application/opensearchdescription+xml, application/xml;q=0.9", FEED_LIMIT, &mut bytes)?;
        let template = opensearch_template(&String::from_utf8_lossy(&bytes))
            .and_then(|t| resolve(&fetched.url, &t))
            .ok_or(Failure::Invalid("This catalog's search description can't be read.".into()))?;
        if let Ok(mut m) = self.templates.lock() {
            if m.len() > 100 {
                m.clear();
            }
            m.insert(href.to_string(), template.clone());
        }
        Ok(template)
    }

    pub(crate) fn cover(&self, store: &Store, id: &str, url: &str) -> Response {
        let Some(catalog) = Self::catalog(store, id) else {
            return Response::error(404, "Cover not found.").no_store();
        };
        let Some(target) = linked(url) else {
            return Response::error(404, "Cover not found.").no_store();
        };
        let key = u64::from_be_bytes(Sha256::digest(target.as_str())[..8].try_into().unwrap_or_default());
        let auth = self.auth(&catalog);
        self.covers.get(&store.cache, key, || cover(&target, auth.as_ref()))
    }

    /// Downloads a book into the library: `{href, kind, title}`. Returns its id.
    pub(crate) fn read(&self, store: &Store, id: &str, body: Value) -> Response {
        let Some(catalog) = Self::catalog(store, id) else {
            return Response::error(404, "That catalog isn't in your list.").no_store();
        };
        let text = |key: &str| body.get(key).and_then(Value::as_str).unwrap_or_default().trim().to_string();
        let (href, kind, title) = (text("href"), text("kind"), text("title"));
        let Some(url) = linked(&href) else {
            return Response::error(400, "That download link isn't a web address.").no_store();
        };
        if !KINDS.contains(&kind.as_str()) {
            return Response::error(400, "Monterrey reads EPUB, PDF and comic archives (CBZ, CBR, CB7, CBT).")
                .no_store();
        }
        let auth = self.auth(&catalog);
        match self.acquire(store, &catalog, &url, &kind, &title, |file| {
            let mut out = io::BufWriter::new(file);
            let fetched = fetch(&url, auth.as_ref(), "*/*", BOOK_LIMIT, &mut out)?;
            out.flush().map_err(|e| Failure::Invalid(disk_message(&e)))?;
            Ok(fetched.filename)
        }) {
            Ok(book) => Response::json(&json!({ "id": book })).no_store(),
            Err((status, message)) => Response::error(status, &message).no_store(),
        }
    }

    fn acquire(
        &self,
        store: &Store,
        catalog: &SavedCatalog,
        url: &Url,
        kind: &str,
        title: &str,
        download: impl FnOnce(&mut File) -> Result<Option<String>, Failure>,
    ) -> Result<String, (u16, String)> {
        let key = hex(&Sha256::digest(format!("{}\n{url}", catalog.id))[..10]);
        let folder = books_dir(store).join(&key);
        {
            let mut active = self.downloading.lock().unwrap_or_else(|e| e.into_inner());
            if active.contains(&key) {
                return Err((409, "This book is already downloading. Try again in a moment.".into()));
            }
            if active.len() >= 3 {
                return Err((429, "Several books are downloading. Try again when one finishes.".into()));
            }
            active.insert(key.clone());
        }
        let _transfer = Transfer { active: &self.downloading, key: key.clone() };

        // Downloaded before: open that copy.
        if let Some(existing) = book_file(&folder, kind) {
            match register(store, &existing) {
                Ok(id) => return Ok(id),
                Err(_) => {
                    let _ = fs::remove_file(&existing);
                }
            }
        }
        fs::create_dir_all(&folder).map_err(|e| (507, disk_message(&e)))?;
        let mut temp =
            tempfile::Builder::new().prefix(".download-").tempfile_in(&folder).map_err(|e| (507, disk_message(&e)))?;
        let served = match download(temp.as_file_mut()) {
            Ok(name) => name,
            Err(failure) => {
                let response = failure.response(&catalog.name);
                let message = serde_json::from_slice::<Value>(&response.body)
                    .ok()
                    .and_then(|v| v["error"].as_str().map(str::to_string))
                    .unwrap_or_default();
                return Err((response.status, message));
            }
        };
        if !looks_like(temp.path(), kind) {
            return Err((502, format!("{} didn't send a readable {} file.", catalog.name, kind.to_uppercase())));
        }
        temp.as_file().sync_all().map_err(|e| (507, disk_message(&e)))?;
        let name = file_name(served.as_deref(), title, kind);
        let path = folder.join(name);
        temp.persist(&path).map_err(|e| (507, disk_message(&e.error)))?;
        register(store, &path).inspect_err(|_| {
            let _ = fs::remove_file(&path);
        })
    }
}

struct Transfer<'a> {
    active: &'a Mutex<HashSet<String>>,
    key: String,
}

impl Drop for Transfer<'_> {
    fn drop(&mut self) {
        self.active.lock().unwrap_or_else(|e| e.into_inner()).remove(&self.key);
    }
}

fn page_response(catalog: &SavedCatalog, feed: &Feed, saved_at: Option<i64>) -> Response {
    let mut value = serde_json::to_value(feed).unwrap_or_default();
    value["catalog"] = json!({ "id": catalog.id, "name": catalog.name, "user": catalog.user });
    value["home"] = json!(feed.url == catalog.url);
    if let Some(at) = saved_at {
        value["offline"] = json!(true);
        value["savedAt"] = json!(at);
    }
    Response::json(&value).no_store()
}

fn register(store: &Store, path: &Path) -> Result<String, (u16, String)> {
    let id = store.add_file(path, None).map_err(|message| (422, message))?;
    store.set_hidden(&id, false).map_err(|message| (507, message))?;
    store
        .book(&id)
        .map(|book| book.presented().id)
        .ok_or_else(|| (500, "The book was saved, but Monterrey couldn't open its library record.".into()))
}

fn disk_message(error: &io::Error) -> String {
    format!("Couldn't save this book on this computer. {error}")
}

fn books_dir(store: &Store) -> PathBuf {
    // Downloaded books are kept, not derived files the cache may evict.
    store.data_dir().join("catalogs").join("books")
}

fn pages_dir(store: &Store) -> PathBuf {
    store.cache_dir().join("opds-pages")
}

const KINDS: &[&str] = &["epub", "pdf", "cbz", "cbr", "cb7", "cbt"];

/// The book already downloaded into `folder`, if any.
fn book_file(folder: &Path, kind: &str) -> Option<PathBuf> {
    fs::read_dir(folder).ok()?.flatten().map(|e| e.path()).find(|p| {
        p.extension().is_some_and(|e| e.eq_ignore_ascii_case(kind))
            && !p.file_name().is_some_and(|n| n.to_string_lossy().starts_with('.'))
            && p.symlink_metadata().is_ok_and(|m| m.is_file())
    })
}

/// A quick check of the file's signature before it goes into the library.
fn looks_like(path: &Path, kind: &str) -> bool {
    let mut head = [0u8; 8];
    let n = File::open(path).and_then(|mut f| f.read(&mut head)).unwrap_or(0);
    let head = &head[..n];
    match kind {
        "epub" => head.starts_with(b"PK") && Epub::open(path).is_ok(),
        "cbz" => head.starts_with(b"PK"),
        "pdf" => head.starts_with(b"%PDF"),
        "cbr" => head.starts_with(b"Rar!"),
        "cb7" => head.starts_with(b"7z\xbc\xaf\x27\x1c"),
        "cbt" => n > 0,
        _ => false,
    }
}

/// The server's file name when it sent one, else the title; always with the
/// extension Monterrey reads it by. Comic names carry the series and issue.
fn file_name(served: Option<&str>, title: &str, kind: &str) -> String {
    let base = served
        .map(|n| match n.rsplit_once('.') {
            Some((stem, _)) if !stem.is_empty() => stem.to_string(),
            _ => n.to_string(),
        })
        .filter(|n| !n.trim().is_empty())
        .unwrap_or_else(|| title.to_string());
    let mut clean: String = base
        .chars()
        .map(|c| if c.is_control() || "/\\:*?\"<>|".contains(c) { ' ' } else { c })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    clean = clean.trim_start_matches('.').chars().take(120).collect::<String>().trim().to_string();
    if clean.is_empty() {
        clean = "Book".into();
    }
    format!("{clean}.{kind}")
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn new_id(url: &str) -> String {
    hex(&Sha256::digest(format!("{url}\n{}", now_ms()))[..6])
}

/// "books.example.org" or "192.168.1.10:5000", for the list.
fn label(url: &str) -> String {
    Url::parse(url)
        .ok()
        .and_then(|u| u.host_str().map(|h| u.port().map_or(h.to_string(), |p| format!("{h}:{p}"))))
        .unwrap_or_else(|| url.to_string())
}

/// Checks a typed catalog address. Plain HTTP is allowed only on the local
/// network, as for a Monterrey server. Without a scheme, local hosts get http.
pub(crate) fn catalog_address(input: &str) -> Result<Url, String> {
    const HELP: &str = "Enter the catalog's address, such as https://example.org/opds.";
    let value = input.trim();
    if value.is_empty() || value.len() > 2000 || value.contains(char::is_whitespace) {
        return Err(HELP.into());
    }
    let explicit = value.contains("://");
    let parsed = if explicit { Url::parse(value) } else { Url::parse(&format!("https://{value}")) };
    let mut url = parsed.map_err(|_| HELP.to_string())?;
    if !matches!(url.scheme(), "http" | "https") || url.host_str().is_none() {
        return Err(HELP.into());
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err("Enter the user name and password in their own fields, not in the address.".into());
    }
    let local = url.host_str().is_some_and(local_host);
    if url.scheme() == "http" && !local {
        return Err("Use an https address for catalogs outside your local network.".into());
    }
    if !explicit && local {
        let _ = url.set_scheme("http");
    }
    url.set_fragment(None);
    Ok(url)
}

/// A link from a feed, as an http(s) address.
fn linked(href: &str) -> Option<Url> {
    let url = Url::parse(href).ok()?;
    (matches!(url.scheme(), "http" | "https") && url.host_str().is_some()).then_some(url)
}

fn resolve(base: &Url, href: &str) -> Option<String> {
    let href = href.trim();
    if href.is_empty() || href.starts_with("data:") {
        return None;
    }
    let url = base.join(href).ok()?;
    matches!(url.scheme(), "http" | "https").then(|| url.to_string())
}

/// Fills a search template: OpenSearch `{searchTerms}` or an OPDS 2 `{?query}`.
fn fill(template: &str, q: &str) -> Option<String> {
    let encoded: String = url::form_urlencoded::byte_serialize(q.as_bytes()).collect::<String>().replace('+', "%20");
    let mut out = template.replace("%7B", "{").replace("%7D", "}").replace("%7b", "{").replace("%7d", "}");
    let mut filled = false;
    for name in ["searchTerms", "query"] {
        if out.contains(&format!("{{{name}}}")) {
            out = out.replace(&format!("{{{name}}}"), &encoded);
            filled = true;
        }
    }
    // RFC 6570 form-style query expansion: {?query} or {?query,page}.
    while let Some(start) = out.find("{?") {
        let end = start + out[start..].find('}')?;
        let names: Vec<&str> = out[start + 2..end].split(',').map(str::trim).collect();
        let pairs: Vec<String> = names
            .iter()
            .filter(|n| matches!(**n, "query" | "q" | "searchTerms" | "title"))
            .map(|n| format!("{n}={encoded}"))
            .collect();
        filled |= !pairs.is_empty();
        let sep = if out[..start].contains('?') { "&" } else { "?" };
        let expansion = if pairs.is_empty() { String::new() } else { format!("{sep}{}", pairs.join("&")) };
        out.replace_range(start..=end, &expansion);
    }
    // Optional OpenSearch parameters ({startPage?}, {language?}) are left empty;
    // the common required ones get their first values.
    while let Some(start) = out.find('{') {
        let end = start + out[start..].find('}')?;
        let name = out[start + 1..end].trim_end_matches('?').to_string();
        let value = match name.as_str() {
            "startPage" | "startIndex" if !out[start + 1..end].ends_with('?') => "1",
            "count" if !out[start + 1..end].ends_with('?') => "25",
            _ => "",
        };
        out.replace_range(start..=end, value);
    }
    filled.then_some(out)
}

// ---- Fetching -----------------------------------------------------------------------------------

struct Fetched {
    url: Url,
    mime: String,
    filename: Option<String>,
}

fn agent(long: bool) -> &'static Agent {
    static FEEDS: OnceLock<Agent> = OnceLock::new();
    static FILES: OnceLock<Agent> = OnceLock::new();
    let build = |long: bool| -> Agent {
        let config = Agent::config_builder()
            .max_redirects(0)
            .http_status_as_error(false)
            .timeout_connect(Some(Duration::from_secs(10)))
            .user_agent(concat!("MonterreyDesktop/", env!("CARGO_PKG_VERSION")));
        let config = if long {
            config
                .timeout_recv_response(Some(Duration::from_secs(60)))
                .timeout_recv_body(Some(Duration::from_secs(30 * 60)))
        } else {
            config.timeout_global(Some(Duration::from_secs(45)))
        };
        config.build().into()
    };
    if long { FILES.get_or_init(|| build(true)) } else { FEEDS.get_or_init(|| build(false)) }
}

/// GETs `url` into `out`, following up to five redirects. The password goes
/// only to the catalog's own origin, and never over a downgrade to http.
fn fetch(url: &Url, auth: Option<&Auth>, accept: &str, limit: u64, out: &mut dyn Write) -> Result<Fetched, Failure> {
    let mut current = url.clone();
    for _ in 0..=MAX_REDIRECTS {
        let mut request = agent(limit > FEED_LIMIT).get(current.as_str()).header("Accept", accept);
        if let Some(auth) = auth.filter(|a| a.origin == current.origin()) {
            request = request.header("Authorization", &auth.header);
        }
        let mut response = request.call().map_err(|_| Failure::Offline)?;
        let status = response.status().as_u16();
        let header = |name: &str| response.headers().get(name).and_then(|v| v.to_str().ok()).map(str::to_string);
        if matches!(status, 301 | 302 | 303 | 307 | 308) {
            let next = header("location").and_then(|l| current.join(&l).ok()).ok_or(Failure::Status(status))?;
            let downgrade = current.scheme() == "https" && next.scheme() == "http";
            if !matches!(next.scheme(), "http" | "https") || (downgrade && !next.host_str().is_some_and(local_host)) {
                return Err(Failure::Invalid("The catalog sent Monterrey to an address it won't follow.".into()));
            }
            current = next;
            continue;
        }
        if status == 401 || status == 403 {
            return Err(Failure::SignIn);
        }
        if !(200..300).contains(&status) {
            return Err(Failure::Status(status));
        }
        if header("content-length").and_then(|n| n.parse::<u64>().ok()).is_some_and(|n| n > limit) {
            return Err(Failure::TooLarge);
        }
        let mime = header("content-type").unwrap_or_default().to_ascii_lowercase();
        let filename = header("content-disposition").as_deref().and_then(disposition_filename);
        let mut body = response.body_mut().as_reader();
        let mut buf = vec![0; 64 * 1024];
        let mut size = 0u64;
        loop {
            let n = match body.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(_) => return Err(Failure::Offline),
            };
            size += n as u64;
            if size > limit {
                return Err(Failure::TooLarge);
            }
            out.write_all(&buf[..n]).map_err(|e| Failure::Invalid(disk_message(&e)))?;
        }
        return Ok(Fetched { url: current, mime, filename });
    }
    Err(Failure::Invalid("The catalog redirected too many times.".into()))
}

fn load_feed(url: &Url, auth: Option<&Auth>) -> Result<Feed, Failure> {
    let mut bytes = Vec::new();
    let fetched = fetch(url, auth, ACCEPT_FEED, FEED_LIMIT, &mut bytes)?;
    parse(&bytes, &fetched.mime, &fetched.url).map_err(Failure::Invalid)
}

fn cover(url: &Url, auth: Option<&Auth>) -> Lookup {
    let mut bytes = Vec::new();
    match fetch(url, auth, "image/avif;q=0, image/*", IMAGE_LIMIT, &mut bytes) {
        Ok(_) => {}
        Err(Failure::Status(404 | 410)) | Err(Failure::TooLarge) | Err(Failure::Invalid(_)) => return Lookup::Missing,
        Err(_) => return Lookup::Unavailable,
    }
    match images::resize_jpeg(&bytes, images::COVER_SIZES[0].1) {
        Ok(Some(jpeg)) => Lookup::Image(jpeg),
        _ => Lookup::Missing,
    }
}

// ---- Offline copies -----------------------------------------------------------------------------

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SavedPage {
    saved_at: i64,
    feed: Feed,
}

fn page_file(store: &Store, catalog: &str, url: &str) -> PathBuf {
    pages_dir(store).join(catalog).join(format!("{}.json", hex(&Sha256::digest(url)[..12])))
}

fn save_page(store: &Store, catalog: &str, feed: &Feed) {
    let path = page_file(store, catalog, &feed.url);
    let Some(dir) = path.parent() else { return };
    let Ok(bytes) = serde_json::to_vec(&SavedPage { saved_at: now_ms(), feed: feed.clone() }) else { return };
    let write = || -> io::Result<()> {
        fs::create_dir_all(dir)?;
        let mut temp = tempfile::NamedTempFile::new_in(dir)?;
        temp.write_all(&bytes)?;
        temp.persist(&path)?;
        Ok(())
    };
    if write().is_ok() {
        prune_pages(dir);
    }
}

fn prune_pages(dir: &Path) {
    let Ok(entries) = fs::read_dir(dir) else { return };
    let mut files: Vec<(std::time::SystemTime, PathBuf)> = entries
        .flatten()
        .filter_map(|e| Some((e.metadata().ok()?.modified().ok()?, e.path())))
        .filter(|(_, p)| p.extension().is_some_and(|x| x == "json"))
        .collect();
    if files.len() <= MAX_SAVED_PAGES {
        return;
    }
    files.sort();
    for (_, path) in &files[..files.len() - MAX_SAVED_PAGES] {
        let _ = fs::remove_file(path);
    }
}

fn saved_page(store: &Store, catalog: &str, url: &str) -> Option<(Feed, i64)> {
    let bytes = fs::read(page_file(store, catalog, url)).ok()?;
    let page: SavedPage = serde_json::from_slice(&bytes).ok()?;
    Some((page.feed, page.saved_at))
}

// ---- Parsing ------------------------------------------------------------------------------------

pub(crate) fn parse(bytes: &[u8], mime: &str, url: &Url) -> Result<Feed, String> {
    let text = String::from_utf8_lossy(bytes);
    let start = text.trim_start_matches('\u{feff}').trim_start();
    let feed = if start.starts_with('{') || mime.contains("json") {
        parse_json(start, url)
    } else if start.starts_with('<') {
        parse_atom(start, url)
    } else {
        Err(String::new())
    };
    feed.map_err(|_| {
        "This address isn't an OPDS catalog. Check it, or ask whoever runs the catalog for its OPDS address.".into()
    })
}

fn kind_of(mime: &str, href: &str) -> Option<&'static str> {
    let mime = mime.split(';').next().unwrap_or_default().trim().to_ascii_lowercase();
    let by_type = match mime.as_str() {
        "application/epub+zip" => Some("epub"),
        "application/pdf" => Some("pdf"),
        "application/x-cbz" | "application/vnd.comicbook+zip" => Some("cbz"),
        "application/x-cbr"
        | "application/vnd.comicbook-rar"
        | "application/x-rar-compressed"
        | "application/vnd.rar" => Some("cbr"),
        "application/x-cb7" | "application/x-7z-compressed" => Some("cb7"),
        "application/x-cbt" => Some("cbt"),
        _ => None,
    };
    if by_type.is_some() {
        return by_type;
    }
    // Generic types: go by the file name in the link.
    if matches!(mime.as_str(), "application/zip" | "application/octet-stream" | "application/x-zip-compressed" | "") {
        let path = Url::parse(href).map(|u| u.path().to_ascii_lowercase()).unwrap_or_default();
        return KINDS
            .iter()
            .find(|k| path.ends_with(&format!(".{k}")))
            .copied()
            .or_else(|| (mime == "application/zip" || mime == "application/x-zip-compressed").then_some("cbz"));
    }
    None
}

/// A format name for a file Monterrey doesn't read.
fn format_label(mime: &str, title: &str) -> String {
    if !title.trim().is_empty() {
        return title.trim().to_string();
    }
    let mime = mime.split(';').next().unwrap_or_default().trim();
    match mime {
        "application/x-mobipocket-ebook" => "Kindle".into(),
        "application/vnd.amazon.ebook" => "Kindle".into(),
        "application/x-fictionbook+xml" => "FictionBook".into(),
        "text/html" => "Web page".into(),
        "text/plain" => "Plain text".into(),
        m if m.starts_with("audio/") => "Audiobook".into(),
        m => m.rsplit('/').next().unwrap_or(m).trim_start_matches("x-").to_uppercase(),
    }
}

fn acquisition(rel: &str) -> bool {
    rel == "http://opds-spec.org/acquisition"
        || rel == "http://opds-spec.org/acquisition/open-access"
        || rel == "http://opds-spec.org/acquisition/sample"
        || rel == "http://opds-spec.org/acquisition/preview"
}

fn catalog_type(mime: &str) -> bool {
    let mime = mime.to_ascii_lowercase();
    mime.contains("opds-catalog") || mime.starts_with("application/atom+xml") || mime.contains("opds+json")
}

/// One link of an entry, in either format.
struct RawLink {
    rel: Vec<String>,
    href: String,
    mime: String,
    title: String,
    length: Option<u64>,
    count: Option<u64>,
}

#[derive(Default)]
struct Builder {
    entry: Entry,
    cover: Option<String>,
    thumbnail: Option<String>,
    formats: Vec<(usize, Format)>,
}

impl Builder {
    fn link(&mut self, base: &Url, link: RawLink) {
        let Some(href) = resolve(base, &link.href) else { return };
        let rel = |name: &str| link.rel.iter().any(|r| r == name);
        if rel("http://opds-spec.org/image") || rel("http://opds-spec.org/cover") || rel("x-stanza-cover-image") {
            self.cover.get_or_insert(href);
        } else if rel("http://opds-spec.org/image/thumbnail") || rel("x-stanza-cover-image-thumbnail") {
            self.thumbnail.get_or_insert(href);
        } else if rel("http://vaemendis.net/opds-pse/stream") {
            // The address is a template ({pageNumber}, {maxWidth}): keep its braces.
            if let (Some(count), Some(resolved)) = (link.count.filter(|&c| c > 0), resolve(base, &link.href)) {
                self.entry.pages = Some(Pages { href: resolved.replace("%7B", "{").replace("%7D", "}"), count });
            }
        } else if link.rel.iter().any(|r| acquisition(r)) {
            let sample =
                rel("http://opds-spec.org/acquisition/sample") || rel("http://opds-spec.org/acquisition/preview");
            match kind_of(&link.mime, &href) {
                Some(kind) => {
                    let mut label = link.title.trim().to_string();
                    if label.is_empty() {
                        label = kind.to_uppercase();
                    }
                    if sample {
                        label = format!("{label} (sample)");
                    }
                    let order = self.formats.len() + if sample { 1000 } else { 0 };
                    self.formats.push((order, Format { kind: kind.into(), href, label, size: link.length }));
                }
                None => {
                    let label = format_label(&link.mime, &link.title);
                    if !self.entry.other_formats.contains(&label) {
                        self.entry.other_formats.push(label);
                    }
                }
            }
        } else if rel("related") && catalog_type(&link.mime) {
            if self.entry.related.len() < 12 {
                self.entry.related.push(Link { title: link.title.trim().to_string(), href, ..Link::default() });
            }
        } else if catalog_type(&link.mime)
            && (link.rel.is_empty()
                || rel("subsection")
                || rel("alternate")
                || rel("self")
                || rel("http://opds-spec.org/sort/new")
                || rel("http://opds-spec.org/sort/popular")
                || rel("collection"))
        {
            self.entry.open.get_or_insert(href);
        }
    }

    fn finish(mut self) -> Entry {
        self.entry.cover = self.cover.or(self.thumbnail);
        let rank = |f: &Format| {
            let text = format!("{} {}", f.label, f.href).to_ascii_lowercase();
            (
                KINDS.iter().position(|k| *k == f.kind).unwrap_or(KINDS.len()),
                text.contains("noimages") || text.contains("no images"),
                !(text.contains("epub3") || text.contains("epub 3")),
            )
        };
        self.formats.sort_by_key(|(order, f)| (*order >= 1000, rank(f), *order));
        self.entry.formats = self.formats.into_iter().map(|(_, f)| f).collect();
        self.entry.title = self.entry.title.split_whitespace().collect::<Vec<_>>().join(" ");
        self.entry.summary = tidy(&self.entry.summary);
        self.entry
    }
}

fn tidy(text: &str) -> String {
    let lines: Vec<String> =
        text.lines().map(|l| l.split_whitespace().collect::<Vec<_>>().join(" ")).filter(|l| !l.is_empty()).collect();
    let joined = lines.join("\n");
    if joined.chars().count() > 2000 { joined.chars().take(2000).collect::<String>() + "…" } else { joined }
}

/// Entries without a book, a cover or an author are places to go.
fn place(feed: &mut Feed, entry: Entry) {
    let book = !entry.formats.is_empty() || entry.pages.is_some() || entry.cover.is_some() || !entry.authors.is_empty();
    match (&entry.open, book) {
        (Some(open), false) => feed.navigation.push(Link {
            title: entry.title.clone(),
            href: open.clone(),
            about: entry.summary,
            count: None,
        }),
        _ if book || !entry.other_formats.is_empty() => feed.entries.push(entry),
        _ => {}
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Capture {
    FeedTitle,
    Total,
    Title,
    Id,
    Author,
    /// `xhtml`: inline markup, where line breaks in the source are only spaces.
    Summary {
        html: bool,
        xhtml: bool,
    },
}

fn parse_atom(text: &str, url: &Url) -> Result<Feed, String> {
    let mut reader = Reader::from_str(text);
    let mut feed = Feed { url: url.to_string(), ..Feed::default() };
    let base = url.clone();
    let mut path: Vec<String> = Vec::new();
    let mut entry: Option<Builder> = None;
    let mut capture: Option<(Capture, usize, String)> = None;
    let mut root = false;
    let mut summary_from_content = false;
    loop {
        let event = reader.read_event().map_err(|e| e.to_string())?;
        match event {
            Event::Start(e) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).into_owned();
                if path.is_empty() {
                    if name != "feed" {
                        return Err("not a feed".into());
                    }
                    root = true;
                }
                if let Some((Capture::Summary { .. }, _, buffer)) = capture.as_mut()
                    && matches!(name.as_str(), "p" | "div" | "br" | "li" | "tr" | "h1" | "h2" | "h3" | "h4")
                {
                    buffer.push('\n');
                }
                path.push(name.clone());
                if capture.is_none() {
                    capture = start_capture(&path, &e, entry.is_some(), &mut summary_from_content, &entry)
                        .map(|c| (c, path.len(), String::new()));
                }
                if name == "entry" && path.len() == 2 {
                    entry = Some(Builder::default());
                    summary_from_content = false;
                }
                if name == "link" {
                    atom_link(&e, &path, &mut feed, &mut entry, &base);
                }
            }
            Event::Empty(e) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).into_owned();
                if let Some((Capture::Summary { .. }, _, buffer)) = capture.as_mut()
                    && matches!(name.as_str(), "br" | "p" | "div")
                {
                    buffer.push('\n');
                }
                if name == "link" {
                    path.push(name);
                    atom_link(&e, &path, &mut feed, &mut entry, &base);
                    path.pop();
                }
            }
            Event::Text(t) => {
                if let Some((kind, _, buffer)) = capture.as_mut() {
                    let text = t.decode().unwrap_or_default();
                    if matches!(kind, Capture::Summary { xhtml: true, .. }) {
                        buffer.push_str(&text.replace(['\n', '\r'], " "));
                    } else {
                        buffer.push_str(&text);
                    }
                }
            }
            Event::CData(t) => {
                if let Some((_, _, buffer)) = capture.as_mut() {
                    buffer.push_str(&String::from_utf8_lossy(&t));
                }
            }
            Event::GeneralRef(r) => {
                if let Some((_, _, buffer)) = capture.as_mut() {
                    buffer.push_str(&entity(&r));
                }
            }
            Event::End(_) => {
                if let Some((kind, depth, _)) = &capture
                    && *depth == path.len()
                {
                    let kind = *kind;
                    let (_, _, value) = capture.take().unwrap_or((kind, 0, String::new()));
                    finish_capture(kind, value, &mut feed, &mut entry);
                }
                if path.len() == 2
                    && path.last().is_some_and(|n| n == "entry")
                    && let Some(builder) = entry.take()
                {
                    place(&mut feed, builder.finish());
                }
                path.pop();
            }
            Event::Eof => break,
            _ => {}
        }
    }
    if !root {
        return Err("empty".into());
    }
    feed.title = feed.title.split_whitespace().collect::<Vec<_>>().join(" ");
    Ok(feed)
}

fn start_capture(
    path: &[String],
    e: &BytesStart,
    in_entry: bool,
    summary_from_content: &mut bool,
    entry: &Option<Builder>,
) -> Option<Capture> {
    let names: Vec<&str> = path.iter().map(String::as_str).collect();
    match names.as_slice() {
        ["feed", "title"] => Some(Capture::FeedTitle),
        ["feed", "totalResults"] => Some(Capture::Total),
        ["feed", "entry", "title"] if in_entry => Some(Capture::Title),
        ["feed", "entry", "id"] if in_entry => Some(Capture::Id),
        ["feed", "entry", "author", "name"] if in_entry => Some(Capture::Author),
        ["feed", "entry", field @ ("summary" | "content")] if in_entry => {
            // Prefer <summary>; use <content> when there's no summary.
            let has_summary = entry.as_ref().is_some_and(|b| !b.entry.summary.is_empty());
            if *field == "content" && has_summary && !*summary_from_content {
                return None;
            }
            *summary_from_content = *field == "content";
            let kind = attrs(e).get("type").cloned().unwrap_or_default();
            Some(Capture::Summary { html: kind == "html" || kind == "text/html", xhtml: kind == "xhtml" })
        }
        _ => None,
    }
}

fn finish_capture(kind: Capture, value: String, feed: &mut Feed, entry: &mut Option<Builder>) {
    let value_trimmed = value.trim().to_string();
    match (kind, entry.as_mut()) {
        (Capture::FeedTitle, _) => feed.title = value_trimmed,
        (Capture::Total, _) => feed.total = value_trimmed.parse().ok(),
        (Capture::Title, Some(b)) => b.entry.title = value_trimmed,
        (Capture::Id, Some(b)) => b.entry.id = value_trimmed,
        (Capture::Author, Some(b)) => {
            if !value_trimmed.is_empty() && b.entry.authors.len() < 10 {
                b.entry.authors.push(display_name(&value_trimmed));
            }
        }
        (Capture::Summary { html, .. }, Some(b)) => {
            let text = if html { plain_text(&value) } else { value };
            if !text.trim().is_empty() {
                b.entry.summary = text;
            }
        }
        _ => {}
    }
}

/// "Austen, Jane" reads as "Jane Austen"; dates after the name are dropped.
fn display_name(name: &str) -> String {
    let mut parts = name.split(", ");
    let last = parts.next().unwrap_or_default();
    match parts.next().filter(|p| !p.starts_with(|c: char| c.is_ascii_digit())) {
        Some(first) if !last.contains(' ') => format!("{first} {last}"),
        _ => name.to_string(),
    }
}

fn atom_link(e: &BytesStart, path: &[String], feed: &mut Feed, entry: &mut Option<Builder>, base: &Url) {
    let a = attrs(e);
    let link = RawLink {
        rel: a.get("rel").map(|r| vec![r.trim().to_string()]).unwrap_or_default(),
        href: a.get("href").cloned().unwrap_or_default(),
        mime: a.get("type").cloned().unwrap_or_default(),
        title: a.get("title").cloned().unwrap_or_default(),
        length: a.get("length").and_then(|n| n.parse().ok()),
        count: a.get("count").and_then(|n| n.parse().ok()),
    };
    match (path.len(), entry.as_mut()) {
        (3, Some(builder)) => builder.link(base, link),
        (2, None) => feed_link(feed, base, link),
        _ => {}
    }
}

fn feed_link(feed: &mut Feed, base: &Url, link: RawLink) {
    let rel = link.rel.first().map(String::as_str).unwrap_or_default();
    match rel {
        "next" => feed.next = feed.next.take().or_else(|| resolve(base, &link.href)),
        "previous" | "prev" => feed.previous = feed.previous.take().or_else(|| resolve(base, &link.href)),
        "search" => {
            let atom = link.mime.contains("atom") || link.mime.contains("opds");
            let description = link.mime.contains("opensearchdescription");
            let templated = link.href.contains('{');
            // An Atom template beats a description; either beats an unknown type.
            if (atom && templated) || (feed.search.is_none() && (description || templated)) {
                feed.search = resolve(base, &link.href).map(|u| u.replace("%7B", "{").replace("%7D", "}"));
            }
        }
        _ => {}
    }
}

/// The Atom (or, failing that, any) URL template in an OpenSearch description.
fn opensearch_template(text: &str) -> Option<String> {
    let mut reader = Reader::from_str(text);
    let mut best: Option<(u8, String)> = None;
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) | Ok(Event::Empty(e)) if e.local_name().as_ref() == b"Url" => {
                let a = attrs(&e);
                let Some(template) = a.get("template").cloned() else { continue };
                let mime = a.get("type").cloned().unwrap_or_default();
                let score = if mime.contains("opds-catalog") {
                    3
                } else if mime.contains("atom") {
                    2
                } else if mime.contains("html") {
                    0
                } else {
                    1
                };
                if score > 0 && best.as_ref().is_none_or(|(s, _)| score > *s) {
                    best = Some((score, template));
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    best.map(|(_, t)| t)
}

fn parse_json(text: &str, url: &Url) -> Result<Feed, String> {
    let value: Value = serde_json::from_str(text).map_err(|e| e.to_string())?;
    if !value.is_object() || (value.get("metadata").is_none() && value.get("publications").is_none()) {
        return Err("not a feed".into());
    }
    let base = json_links(&value).find(|l| l.rel.iter().any(|r| r == "self")).and_then(|l| url.join(&l.href).ok());
    let base = base.unwrap_or_else(|| url.clone());
    let mut feed = Feed { url: url.to_string(), ..Feed::default() };
    feed.title = localized(&value["metadata"]["title"]);
    feed.total = value["metadata"]["numberOfItems"].as_u64();
    for link in json_links(&value) {
        let rel = |name: &str| link.rel.iter().any(|r| r == name);
        if rel("next") {
            feed.next = feed.next.take().or_else(|| resolve(&base, &link.href));
        } else if rel("previous") || rel("prev") {
            feed.previous = feed.previous.take().or_else(|| resolve(&base, &link.href));
        } else if rel("search") && feed.search.is_none() {
            feed.search = resolve(&base, &link.href).map(|u| u.replace("%7B", "{").replace("%7D", "}"));
        }
    }
    json_section(&value, &base, &mut feed);
    for group in value["groups"].as_array().into_iter().flatten() {
        let title = localized(&group["metadata"]["title"]);
        let more = json_links(group).find(|l| l.rel.iter().any(|r| r == "self")).and_then(|l| resolve(&base, &l.href));
        if let (Some(href), false) = (more, title.is_empty())
            && group["publications"].as_array().is_some_and(|p| !p.is_empty())
        {
            feed.navigation.push(Link { title: title.clone(), href, about: String::new(), count: None });
        }
        json_section(group, &base, &mut feed);
    }
    Ok(feed)
}

fn json_section(value: &Value, base: &Url, feed: &mut Feed) {
    for nav in value["navigation"].as_array().into_iter().flatten() {
        if let Some(href) = nav["href"].as_str().and_then(|h| resolve(base, h)) {
            let title = localized(&nav["title"]);
            if !title.is_empty() && !feed.navigation.iter().any(|l| l.href == href) {
                let count = nav["properties"]["numberOfItems"].as_u64();
                feed.navigation.push(Link { title, href, about: String::new(), count });
            }
        }
    }
    for publication in value["publications"].as_array().into_iter().flatten() {
        let metadata = &publication["metadata"];
        let mut builder = Builder::default();
        builder.entry.id = metadata["identifier"].as_str().unwrap_or_default().to_string();
        builder.entry.title = localized(&metadata["title"]);
        builder.entry.authors = contributors(&metadata["author"]);
        builder.entry.summary = metadata["description"].as_str().map(plain_text).unwrap_or_default();
        for link in json_links(publication) {
            if link.rel.is_empty() && link.mime.contains("opds-publication") {
                builder.entry.open.get_or_insert_with(|| resolve(base, &link.href).unwrap_or_default());
                continue;
            }
            builder.link(base, link);
        }
        let image = publication["images"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|i| Some((i["width"].as_u64().unwrap_or(0), i["href"].as_str()?)))
            .filter(|(w, _)| *w == 0 || *w >= 120)
            .min_by_key(|(w, _)| if *w == 0 { 10_000 } else { *w })
            .and_then(|(_, href)| resolve(base, href));
        if image.is_some() {
            builder.cover = image;
        }
        if feed.entries.iter().any(|e| !builder.entry.id.is_empty() && e.id == builder.entry.id) {
            continue;
        }
        place(feed, builder.finish());
    }
}

fn json_links(value: &Value) -> impl Iterator<Item = RawLink> + '_ {
    value["links"].as_array().into_iter().flatten().filter_map(|l| {
        let rel = match &l["rel"] {
            Value::String(s) => vec![s.clone()],
            Value::Array(a) => a.iter().filter_map(|r| r.as_str().map(str::to_string)).collect(),
            _ => Vec::new(),
        };
        Some(RawLink {
            rel,
            href: l["href"].as_str()?.to_string(),
            mime: l["type"].as_str().unwrap_or_default().to_string(),
            title: l["title"].as_str().unwrap_or_default().to_string(),
            length: l["properties"]["size"].as_u64(),
            count: l["properties"]["numberOfItems"].as_u64(),
        })
    })
}

/// A title in OPDS 2 is a string or a map of languages to strings.
fn localized(value: &Value) -> String {
    match value {
        Value::String(s) => s.trim().to_string(),
        Value::Object(map) => map.get("en").or_else(|| map.values().next()).map(localized).unwrap_or_default(),
        _ => String::new(),
    }
}

fn contributors(value: &Value) -> Vec<String> {
    match value {
        Value::String(s) => vec![s.trim().to_string()],
        Value::Object(_) => vec![localized(&value["name"])],
        Value::Array(list) => list.iter().flat_map(contributors).collect(),
        _ => Vec::new(),
    }
    .into_iter()
    .filter(|s| !s.is_empty())
    .take(10)
    .collect()
}

#[cfg(test)]
mod tests;
