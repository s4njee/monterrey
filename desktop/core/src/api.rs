//! The local API: the subset of the server's `/api` (server/api/openapi.yaml)
//! that the web app uses for reading, answered from the local library. The
//! response shapes follow server/internal/httpapi so `web/` runs unchanged.
//!
//! Desktop additions live under `/api/local/` (folders, adding files).

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use base64::Engine;
use serde_json::{Value, json};

use crate::comic::{Comic, ExtractionAction, PageState};
use crate::epub::Epub;
use crate::gutenberg::Gutenberg;
use crate::gutenberg_cover;
use crate::images::{PAGE_WIDTH_STEP, resize_jpeg};
use crate::manga::Manga;
use crate::model::{Book, Kind, TocEntry};
use crate::opds::Opds;
use crate::open::folder_id;
use crate::pdf::{self, Queue};
use crate::profile::{BLOCKED, ProfileFile};
use crate::server::{Change, MemorySecrets, Secrets, Server, remote_as_book};
use crate::store::{BookState, ComicView, Progress, Store, author_sort};
use crate::upscale::Upscale;
use crate::util::{mime_for, now_ms, percent_decode, query_pairs, strip_markup};

/// The one local user the web app signs in as.
const USER_ID: i64 = 1;

pub struct Request<'a> {
    pub method: &'a str,
    /// Path without the query, still percent-encoded.
    pub path: &'a str,
    pub query: &'a str,
    pub body: &'a [u8],
}

pub struct Response {
    pub status: u16,
    pub mime: String,
    pub body: Vec<u8>,
    pub cache: Option<&'static str>,
    pub headers: Vec<(&'static str, String)>,
}

impl Response {
    pub fn bytes(mime: &str, body: Vec<u8>) -> Self {
        Self { status: 200, mime: mime.into(), body, cache: None, headers: Vec::new() }
    }
    pub fn json(value: &Value) -> Self {
        Self::bytes("application/json", serde_json::to_vec(value).unwrap_or_default())
    }
    pub fn error(status: u16, message: &str) -> Self {
        Self { status, ..Self::json(&json!({"error": message})) }
    }
    pub fn no_content() -> Self {
        Self { status: 204, ..Self::bytes("text/plain", Vec::new()) }
    }
    pub(crate) fn with_header(mut self, name: &'static str, value: impl ToString) -> Self {
        self.headers.push((name, value.to_string()));
        self
    }
    pub(crate) fn cached(mut self, policy: &'static str) -> Self {
        self.cache = Some(policy);
        self
    }
    pub(crate) fn no_store(self) -> Self {
        self.cached("no-store")
    }
}

/// The library and everything opened from it.
pub struct Core {
    pub store: Store,
    pub server: Server,
    pub upscale: Upscale,
    gutenberg: Gutenberg,
    manga: Manga,
    pub(crate) opds: Opds,
    epubs: Mutex<HashMap<String, Arc<Epub>>>,
    comics: Mutex<HashMap<String, Arc<Comic>>>,
    pub(crate) pdf_queue: Mutex<Queue>,
}

impl Core {
    /// A core that keeps a server sign-in in memory only (tests and tools).
    pub fn new(store: Store) -> Self {
        Self::with_secrets(store, Box::new(MemorySecrets::default()))
    }

    /// `secrets` holds the server's device token (the OS keychain in the app).
    pub fn with_secrets(store: Store, secrets: Box<dyn Secrets>) -> Self {
        let secrets: Arc<dyn Secrets> = Arc::from(secrets);
        let server = Server::open(store.profile().clone(), secrets.clone());
        if !store.profile().blocked() {
            store.cache.keep_remote(server.remote_ids());
        }
        Self {
            store,
            server,
            gutenberg: Gutenberg::default(),
            manga: Manga::default(),
            opds: Opds::new(secrets),
            epubs: Mutex::default(),
            comics: Mutex::default(),
            pdf_queue: Mutex::default(),
            upscale: Upscale::default(),
        }
    }

    pub fn restore_profile(&self, file: ProfileFile) -> Result<(), String> {
        match file {
            ProfileFile::Server => self.server.restore_profile(),
            _ => self.store.restore_profile(file),
        }
    }

    /// A book on this computer (under its server id when linked), else one on
    /// the signed-in server.
    pub fn book(&self, id: &str) -> Option<Book> {
        match self.store.book(id) {
            Some(book) => self.store.display_book(book).map(Book::presented),
            None => self.server.remote_book(id).map(|rb| remote_as_book(id, &rb)),
        }
    }

    /// Local books, then the server's books that aren't on this computer.
    pub fn all_books(&self) -> Vec<Book> {
        let mut books: Vec<Book> = self.store.display_books().into_iter().map(Book::presented).collect();
        let local: std::collections::HashSet<String> =
            self.store.books().into_iter().map(|b| b.presented().id).collect();
        for (id, rb) in self.server.remote_books() {
            if !local.contains(&id) {
                books.push(remote_as_book(&id, &rb));
            }
        }
        books
    }

    fn epub(&self, book: &Book) -> Result<Arc<Epub>, String> {
        let mut open = self.epubs.lock().map_err(|e| e.to_string())?;
        if let Some(e) = open.get(&book.id) {
            return Ok(e.clone());
        }
        let epub = Arc::new(Epub::open(&book.path)?);
        if open.len() > 8 {
            open.clear();
        }
        open.insert(book.id.clone(), epub.clone());
        Ok(epub)
    }

    fn comic(&self, book: &Book) -> Result<Arc<Comic>, String> {
        let mut open = self.comics.lock().map_err(|e| e.to_string())?;
        // Link changes the public ID but must never give the cache a second
        // writer for the same local archive.
        if let Some(c) = open.get(&book.local_id).filter(|c| c.names.iter().eq(book.pages.iter().map(|p| &p.name))) {
            return Ok(c.clone());
        }
        let names = book.pages.iter().map(|p| p.name.clone()).collect();
        let comic = Arc::new(Comic::open(&book.path, book.kind, names, &book.local_id, self.store.cache.clone())?);
        if open.len() >= 8
            && let Some(id) =
                open.iter().find(|(_, c)| Arc::strong_count(c) == 1 && !c.extracting()).map(|(id, _)| id.clone())
        {
            open.remove(&id);
        }
        open.insert(book.local_id.clone(), comic.clone());
        Ok(comic)
    }

    /// Answers one request.
    pub fn handle(&self, req: &Request) -> Response {
        self.handle_with_range(req, None)
    }

    /// The desktop scheme forwards the Range header for local PDF reads.
    pub fn handle_with_range(&self, req: &Request, range: Option<&str>) -> Response {
        if (req.method, req.path) == ("GET", "/api/local/profile") {
            return Response::json(&self.store.profile().status()).no_store();
        }
        if self.store.profile().blocked() {
            return Response::error(423, BLOCKED).no_store();
        }
        let segments: Vec<String> = req.path.trim_start_matches('/').split('/').map(percent_decode).collect();
        let s: Vec<&str> = segments.iter().map(String::as_str).collect();
        let q = query_pairs(req.query);
        let body = || serde_json::from_slice::<Value>(req.body).unwrap_or(Value::Null);
        match (req.method, s.as_slice()) {
            ("GET", ["api", "setup"]) => Response::json(&json!({"needsSetup": false})),
            ("GET", ["api", "info"]) => Response::json(&json!({"name": "Monterrey Desktop", "desktop": true})),
            ("GET", ["api", "me"]) => Response::json(&json!({"user": local_user()})),
            ("GET", ["api", "me", "settings"]) => self.get_settings(),
            ("PUT", ["api", "me", "settings"]) => self.put_settings(body()),
            ("POST", ["api", "me", "reading-speed"]) => self.reading_speed(body()),
            ("GET", ["api", "collections"]) => self.collections(&q),
            ("GET", ["api", "home"]) => self.home(&q),
            ("GET", ["api", "books"]) => self.list_books(&q),
            ("GET", ["api", "books", "decades"]) => self.decades(&q),
            ("GET", ["api", "books", id]) => self.with_book(id, |b| self.detail(b)),
            ("PUT", ["api", "books", id, "state"]) => self.with_book(id, |b| self.set_state(b, body())),
            ("GET", ["api", "books", id, "progress"]) => self.with_book(id, |b| self.get_progress(b)),
            ("PUT", ["api", "books", id, "progress"]) => self.with_book(id, |b| self.set_progress(b, body())),
            // Saved places are only on this computer until the server supports bookmarks.
            ("GET", ["api", "local", "books", id, "bookmarks"]) => {
                self.with_book(id, |b| Response::json(&json!(self.store.bookmarks(&b.id))).no_store())
            }
            ("POST", ["api", "local", "books", id, "bookmarks"]) => self.with_book(id, |b| {
                if req.body.len() > 16 * 1024 {
                    return Response::error(400, "This bookmark is too large").no_store();
                }
                self.add_bookmark(b, body())
            }),
            ("DELETE", ["api", "local", "books", id, "bookmarks", bookmark]) => {
                self.with_book(id, |b| match self.store.remove_bookmark(&b.id, bookmark) {
                    Ok(()) => Response::no_content().no_store(),
                    Err(error) => Response::error(507, &error).no_store(),
                })
            }
            ("GET", ["api", "local", "books", id, "quotes"]) => {
                self.with_book(id, |b| match self.store.quotes.list(b, &self.store.highlights(&b.id)) {
                    Ok(quotes) => Response::json(&json!(quotes)).no_store(),
                    Err(error) => Response::error(507, &error).no_store(),
                })
            }
            ("POST", ["api", "local", "books", id, "quotes"]) => self.with_book(id, |b| {
                if req.body.len() > 64 * 1024 {
                    return Response::error(413, "Select a shorter passage to quote.").no_store();
                }
                let mut input = body();
                let Some(text) = input["text"].as_str().map(str::to_owned) else {
                    return Response::error(400, "Select some book text to quote.").no_store();
                };
                let Ok(anchor) = serde_json::from_value::<crate::quotes::Anchor>(input["anchor"].take()) else {
                    return Response::error(400, "The quote does not have a valid reading location.").no_store();
                };
                if !anchor.valid(&text, b.kind, b.page_count) {
                    return Response::error(400, "Select a valid passage in this book to quote.").no_store();
                }
                match self.store.quotes.add(b, text, anchor) {
                    Ok(quote) => Response::json(&json!(quote)).no_store(),
                    Err(error) => Response::error(507, &error).no_store(),
                }
            }),
            ("DELETE", ["api", "local", "books", id, "quotes", quote]) => {
                self.with_book(id, |b| match self.store.quotes.remove(b, quote) {
                    Ok(()) => Response::no_content().no_store(),
                    Err(error) => Response::error(507, &error).no_store(),
                })
            }
            ("GET", ["api", "local", "books", id, "notes"]) => {
                self.with_book(id, |b| match self.store.quotes.list_notes(b) {
                    Ok(notes) => Response::json(&json!(notes)).no_store(),
                    Err(error) => Response::error(507, &error).no_store(),
                })
            }
            ("POST", ["api", "local", "books", id, "notes"]) => self.with_book(id, |b| {
                if req.body.len() > 96 * 1024 {
                    return Response::error(413, "Use a shorter note or passage.").no_store();
                }
                let mut input = body();
                let Ok(target) = serde_json::from_value::<crate::notes::Target>(input["target"].take()) else {
                    return Response::error(400, "Choose the text or page this note is about.").no_store();
                };
                if !target.valid(b.kind, b.page_count) {
                    return Response::error(400, "The passage or page does not belong to this book.").no_store();
                }
                let Some(text) = input["body"].as_str().map(str::trim).filter(|text| crate::notes::valid_body(text))
                else {
                    return Response::error(400, "Write a non-empty note of up to 16,000 bytes.").no_store();
                };
                match self.store.quotes.add_note(b, text, target) {
                    Ok(note) => Response::json(&json!(note)).no_store(),
                    Err(error) => Response::error(507, &error).no_store(),
                }
            }),
            ("PUT", ["api", "local", "books", id, "notes", note]) => self.with_book(id, |b| {
                if req.body.len() > 96 * 1024 {
                    return Response::error(413, "Use a shorter note.").no_store();
                }
                let input = body();
                let Some(text) = input["body"].as_str().map(str::trim).filter(|text| crate::notes::valid_body(text))
                else {
                    return Response::error(400, "Write a non-empty note of up to 16,000 bytes.").no_store();
                };
                match self.store.quotes.edit_note(b, note, text) {
                    Ok(Some(note)) => Response::json(&json!(note)).no_store(),
                    Ok(None) => Response::error(404, "This note is no longer available.").no_store(),
                    Err(error) => Response::error(507, &error).no_store(),
                }
            }),
            ("DELETE", ["api", "local", "books", id, "notes", note]) => {
                self.with_book(id, |b| match self.store.quotes.delete_note(b, note) {
                    Ok(()) => Response::no_content().no_store(),
                    Err(error) => Response::error(507, &error).no_store(),
                })
            }
            ("GET", ["api", "books", id, "highlights"]) => self.with_book(id, |b| {
                Response::json(&serde_json::to_value(self.store.highlights(&b.id)).unwrap_or_default())
                    .cached("no-store")
            }),
            ("PUT", ["api", "books", id, "highlights", hid]) => {
                self.with_book(id, |b| self.put_highlight(b, hid, body()))
            }
            ("PUT", ["api", "books", id, "collection"]) => self.with_book(id, |b| self.set_collection(b, body())),
            ("GET", ["api", "books", id, "cover"]) => self.with_book(id, |b| {
                let size = q.get("size").map_or("sm", String::as_str);
                if b.remote && (size == "sm" || size == "md") {
                    self.remote_cover(b, size)
                } else {
                    self.cover(b, size)
                }
            }),
            // A book only on the server is read through the server.
            ("GET", ["api", "books", id, "pages" | "search" | "pub", ..]) if self.is_remote(id) => {
                self.with_book(id, |b| {
                    if b.kind == Kind::Pdf && s.len() == 4 && s.last() == Some(&"pages") {
                        return self.remote_pdf_pages(b);
                    }
                    if let Some(message) = b.reading_unavailable() {
                        return Response::error(422, message).no_store();
                    }
                    self.proxy(req.path, req.query)
                })
            }
            ("GET", ["api", "books", id, "pages"]) => self.with_book(id, |b| self.pages(b)),
            ("GET", ["api", "books", id, "file"]) => self.pdf_file(id, range, q.get("revision").map(String::as_str)),
            ("GET", ["api", "books", id, "file", "status"]) => {
                self.pdf_file_status(id, q.get("revision").map(String::as_str))
            }
            ("GET", ["api", "books", id, "pages", n]) => {
                self.with_book(id, |b| self.page(b, n, q.get("w"), q.contains_key("refresh")))
            }
            ("GET", ["api", "books", id, "search"]) => self.with_book(id, |b| self.search(b, &q)),
            ("GET", ["api", "books", id, "pub", rest @ ..]) => {
                self.with_book(id, |b| self.publication(b, &rest.join("/")))
            }
            ("GET", ["api", "local"]) => self.local_info(),
            ("GET", ["api", "local", "gutenberg"]) => self.gutenberg.listing(
                &self.store,
                q.get("q").map_or("", String::as_str),
                q.get("offset").and_then(|n| n.parse().ok()).unwrap_or_default(),
            ),
            ("GET", ["api", "local", "gutenberg", "cover", id]) => match id.parse::<u32>() {
                Ok(id) if id != 0 => {
                    self.gutenberg.covers.get(&self.store.cache, id.into(), || gutenberg_cover::gutenberg(id))
                }
                _ => Response::error(404, "Cover not found.").no_store(),
            },
            ("POST", ["api", "local", "gutenberg", "read"]) => self.gutenberg.read(&self.store, body()),
            ("GET", ["api", "local", "catalogs"]) => self.opds.listing(&self.store),
            ("POST", ["api", "local", "catalogs"]) => self.opds.add(&self.store, body()),
            ("DELETE", ["api", "local", "catalogs", id]) => self.opds.remove(&self.store, id),
            ("POST", ["api", "local", "catalogs", id, "sign-in"]) => self.opds.sign_in(&self.store, id, body()),
            ("GET", ["api", "local", "catalogs", id, "page"]) => {
                self.opds.page(&self.store, id, q.get("url").map(String::as_str))
            }
            ("GET", ["api", "local", "catalogs", id, "search"]) => self.opds.search(
                &self.store,
                id,
                q.get("q").map(String::as_str).unwrap_or_default(),
                q.get("link").map(String::as_str),
            ),
            ("GET", ["api", "local", "catalogs", id, "cover"]) => {
                self.opds.cover(&self.store, id, q.get("url").map(String::as_str).unwrap_or_default())
            }
            ("POST", ["api", "local", "catalogs", id, "read"]) => self.opds.read(&self.store, id, body()),
            ("GET", ["api", "local", "manga"]) => self.manga.listing(&self.store),
            ("GET", ["api", "local", "manga", "cover", id]) => match id.parse::<u32>() {
                Ok(id) if id != 0 => self.manga.cover(&self.store.cache, id),
                _ => Response::error(404, "Cover not found.").no_store(),
            },
            ("POST", ["api", "local", "manga", "country"]) => self.manga.set_country(&self.store, body()),
            ("POST", ["api", "local", "manga", "follow"]) => self.manga.follow(&self.store, body()),
            ("POST", ["api", "local", "files"]) => self.add_files(body()),
            ("POST", ["api", "local", "pdf", "claim"]) => self.claim_pdf(body()),
            ("POST", ["api", "local", "pdf", action @ ("complete" | "renew" | "release")]) => {
                self.update_pdf_job(action, body())
            }
            ("POST", ["api", "local", "pdf", id, "retry"]) => self.retry_pdf(id),
            (method @ ("GET" | "POST"), ["api", "local", "cbr", id, n]) => {
                self.with_book(id, |b| self.cbr_status(b, n, (method == "POST").then(body)))
            }
            ("GET", ["api", "local", "comics", id, "geometry"]) => self.with_book(id, |b| self.comic_geometry(b)),
            ("GET", ["api", "local", "comics", id, "siblings"]) => self.with_book(id, |b| self.comic_siblings(b, None)),
            ("POST", ["api", "local", "comics", id, "siblings"]) => {
                self.with_book(id, |b| self.comic_siblings(b, Some(body())))
            }
            ("GET", ["api", "local", "comics", id, "view"]) => self.with_book(id, |b| self.comic_view(b, None)),
            ("PUT", ["api", "local", "comics", id, "view"]) => {
                self.with_book(id, |b| self.comic_view(b, Some(req.body)))
            }
            ("POST", ["api", "local", "folders"]) => self.add_folder(body()),
            ("DELETE", ["api", "local", "folders"]) => self.delete_folder(&q),
            ("GET", ["api", "local", "server"]) => self.server_status(),
            ("GET", ["api", "local", "server", "discover"]) => self.discover(),
            ("POST", ["api", "local", "server", "sign-in"]) => self.sign_in(body()),
            ("POST", ["api", "local", "server", "sign-out"]) => self.sign_out(),
            ("POST", ["api", "local", "server", "sync"]) => self.sync_request(),
            ("POST", ["api", "local", "server", "password"]) => self.change_password(body()),
            ("PUT", ["api", "local", "server", "addresses"]) => self.set_addresses(body()),
            ("GET", ["api", "local", "server", "devices"]) => self.devices(),
            ("DELETE", ["api", "local", "server", "devices", id]) => self.revoke_device(id),
            ("GET", ["api", "local", "server", "downloads"]) => self.downloads(),
            ("POST", ["api", "local", "server", "downloads"]) => self.download(body()),
            ("POST", ["api", "local", "server", "downloads", "next"]) => self.download_next(body()),
            ("POST", ["api", "local", "server", "downloads", "remove-finished"]) => self.remove_finished(),
            ("PUT", ["api", "local", "server", "downloads", "limit"]) => self.set_storage_limit(body()),
            ("DELETE", ["api", "local", "server", "downloads", id]) => self.remove_download(id, body()),
            ("GET", ["api", "local", "server", "downloads", id, "progress"]) => self.download_progress(id, ""),
            ("POST", ["api", "local", "server", "downloads", id, action @ ("cancel" | "pause" | "resume")]) => {
                self.download_progress(id, action)
            }
            ("POST", ["api", "local", "rescan"]) => self.rescan_folders(&q),
            (method @ ("PUT" | "DELETE"), ["api", "local", "books", id, "metadata"]) => {
                self.metadata_overlay(id, (method == "PUT").then_some(req.body))
            }
            ("POST", ["api", "local", "books", id, "hide"]) => self.hide_book(id),
            ("GET", ["api", "local", "catalog", "facets"]) => self.catalog_facets(),
            ("GET", ["api", "local", "catalog", "searches"]) => {
                Response::json(&json!(self.store.saved_searches())).no_store()
            }
            ("PUT", ["api", "local", "catalog", "searches"]) => self.save_catalog_search(body()),
            (_, ["api", ..]) => Response::error(404, "not available in Monterrey Desktop"),
            _ => Response::error(404, "not found"),
        }
    }

    fn is_remote(&self, id: &str) -> bool {
        self.store.book(id).is_none() && self.server.on_server(id)
    }

    fn with_book(&self, id: &str, f: impl FnOnce(&Book) -> Response) -> Response {
        match self.book(id) {
            Some(b) => f(&b),
            None => Response::error(404, "book not found"),
        }
    }

    // --- settings -------------------------------------------------------------

    fn get_settings(&self) -> Response {
        let s = self.store.settings().unwrap_or_default();
        let settings = if s.settings.is_object() { s.settings } else { json!({}) };
        Response::json(&json!({"settings": settings, "version": 2, "updatedAt": s.updated_at})).cached("no-store")
    }

    fn put_settings(&self, body: Value) -> Response {
        let Some(settings) = body.get("settings").filter(|s| s.is_object()) else {
            return Response::error(400, "settings must be an object");
        };
        let updated_at = body["updatedAt"].as_i64().unwrap_or_else(now_ms);
        if let Err(error) = self.store.put_settings(settings.clone(), updated_at) {
            return Response::error(507, &error);
        }
        self.server.wake(false);
        self.get_settings()
    }

    fn reading_speed(&self, body: Value) -> Response {
        let samples: Vec<f64> = body["samples"]
            .as_array()
            .map(|a| {
                a.iter()
                    .filter_map(|s| {
                        let (words, seconds) = (s["words"].as_f64()?, s["seconds"].as_f64()?);
                        let wpm = words / (seconds / 60.0);
                        ((3.0..=300.0).contains(&seconds) && words > 0.0 && (60.0..=1200.0).contains(&wpm))
                            .then_some(wpm)
                    })
                    .collect()
            })
            .unwrap_or_default();
        let (speed, n) = match self.store.add_speed_samples(&samples) {
            Ok(result) => result,
            Err(error) => return Response::error(507, &error),
        };
        if !samples.is_empty() {
            self.server.add_speed_samples(json!({"samples": body["samples"]}));
        }
        Response::json(&json!({"accepted": samples.len(), "wordsPerMinute": speed.round(), "samples": n}))
    }

    // --- library ----------------------------------------------------------------

    pub(crate) fn summarize(&self, b: &Book, st: &BookState) -> Value {
        let progress = st.progress.as_ref();
        let mut state = json!({"totalProgression": progress.map_or(0.0, |p| p.total_progression)});
        if !st.status.is_empty() {
            state["status"] = json!(st.status);
        }
        if let Some(at) = st.last_opened_at {
            state["lastOpenedAt"] = json!(at / 1000);
        }
        if let Some(p) = progress.filter(|p| !p.locator.is_null()) {
            state["locator"] = p.locator.clone();
        }
        let v = radix36(b.updated_at);
        let mut out = json!({
            "id": b.id, "format": b.kind.format(), "title": b.title, "authors": b.authors,
            "pageCount": b.page_count, "readingDirection": b.reading_direction, "libraryId": 0,
            "cover": if b.has_cover { json!({
                "small": format!("/api/books/{}/cover?size=sm&v={v}", b.id),
                "medium": format!("/api/books/{}/cover?size=md&v={v}", b.id),
            }) } else { Value::Null },
            "state": state,
        });
        if b.kind == Kind::Epub && b.fixed_layout {
            out["layout"] = json!("fixed");
        }
        if let Some(message) = b.reading_unavailable() {
            out["readingUnavailable"] = json!(message);
        }
        if !b.subtitle.is_empty() {
            out["subtitle"] = json!(b.subtitle);
        }
        if !b.series.is_empty() {
            out["series"] = json!(b.series);
        }
        if let Some(i) = b.series_index {
            out["seriesIndex"] = json!(i);
        }
        if let Some(y) = b.year {
            out["year"] = json!(y);
            if let Some(m) = b.month {
                out["month"] = json!(m);
            }
        }
        if b.kind == Kind::Pdf && !b.remote {
            if b.pdf_locked() {
                out["pdfLocked"] = json!(true);
            } else if let Some(error) = &b.pdf_error {
                out["pdfImport"] = json!({"state": "failed", "message": error});
            } else if b.pdf_pending() {
                out["pdfImport"] = json!({"state": "pending"});
            }
        }
        if !b.remote
            && let Some(overlay) = self.store.overlay(&b.local_id)
        {
            out["tags"] = json!(overlay.tags);
            out["metadataEdited"] = json!(true);
        }
        out
    }

    fn list_books(&self, q: &HashMap<String, String>) -> Response {
        let sort = q.get("sort").map(String::as_str).unwrap_or("");
        if !["", "recent", "added", "title", "author", "progress", "published", "grouped"].contains(&sort) {
            return Response::error(400, "sort must be recent, added, title, author, progress, published or grouped");
        }
        let limit = q.get("limit").and_then(|l| l.parse::<usize>().ok()).unwrap_or(50).clamp(1, 500);
        let offset = q.get("cursor").and_then(|c| c.parse::<usize>().ok()).unwrap_or(0);
        // Comics from one decade or year, or undated ones (backlog-comics C3.1).
        let decade = match q.get("decade").map(String::as_str).unwrap_or("") {
            "" => None,
            "undated" => Some(None),
            value => match value.parse::<i64>() {
                Ok(d) if (1000..=2990).contains(&d) && d % 10 == 0 => Some(Some(d)),
                _ => return Response::error(400, "decade must be a year ending in 0, such as 1960, or undated"),
            },
        };
        let year = match q.get("year").filter(|y| !y.is_empty()) {
            None => None,
            Some(value) => match value.parse::<i64>() {
                Ok(y) if (1000..=2999).contains(&y) => Some(y),
                _ => return Response::error(400, "year must be a year, such as 1964"),
            },
        };
        let mut rows = match self.listing(q) {
            Ok(rows) => rows,
            Err(error) => return error,
        };
        if let Some(decade) = decade {
            rows.retain(|(b, _)| {
                b.kind.is_comic()
                    && match decade {
                        None => b.year.is_none(),
                        Some(d) => b.year.is_some_and(|y| (d..d + 10).contains(&y)),
                    }
            });
        }
        if let Some(year) = year {
            rows.retain(|(b, _)| b.kind.is_comic() && b.year == Some(year));
        }
        let title_key =
            |b: &Book| if b.sort_title.is_empty() { b.title.to_lowercase() } else { b.sort_title.to_lowercase() };
        let index = |b: &Book| b.series_index.unwrap_or(f64::INFINITY);
        match sort {
            "published" => rows.sort_by(|(a, _), (b, _)| {
                (a.year.is_none(), a.year, a.month.unwrap_or(0))
                    .cmp(&(b.year.is_none(), b.year, b.month.unwrap_or(0)))
                    .then_with(|| a.series.to_lowercase().cmp(&b.series.to_lowercase()))
                    .then_with(|| index(a).total_cmp(&index(b)))
                    .then_with(|| title_key(a).cmp(&title_key(b)))
            }),
            "grouped" => rows.sort_by(|(a, _), (b, _)| {
                (a.series.is_empty(), a.series.to_lowercase())
                    .cmp(&(b.series.is_empty(), b.series.to_lowercase()))
                    .then_with(|| index(a).total_cmp(&index(b)))
                    .then_with(|| (a.year, a.month).cmp(&(b.year, b.month)))
                    .then_with(|| title_key(a).cmp(&title_key(b)))
            }),
            "added" => {
                rows.sort_by(|(a, _), (b, _)| b.added_at.cmp(&a.added_at).then_with(|| title_key(a).cmp(&title_key(b))))
            }
            "title" => rows.sort_by_key(|(b, _)| title_key(b)),
            "author" => rows.sort_by(|(a, _), (b, _)| {
                author_sort(a)
                    .to_lowercase()
                    .cmp(&author_sort(b).to_lowercase())
                    .then_with(|| a.series.to_lowercase().cmp(&b.series.to_lowercase()))
                    .then_with(|| a.series_index.unwrap_or(0.0).total_cmp(&b.series_index.unwrap_or(0.0)))
                    .then_with(|| title_key(a).cmp(&title_key(b)))
            }),
            "progress" => rows.sort_by(|(a, sa), (b, sb)| {
                let p = |s: &BookState| s.progress.as_ref().map_or(0.0, |p| p.total_progression);
                p(sb).total_cmp(&p(sa)).then_with(|| title_key(a).cmp(&title_key(b)))
            }),
            _ => rows.sort_by(|(a, sa), (b, sb)| {
                sb.last_opened_at
                    .unwrap_or(0)
                    .cmp(&sa.last_opened_at.unwrap_or(0))
                    .then_with(|| b.added_at.cmp(&a.added_at))
                    .then_with(|| title_key(a).cmp(&title_key(b)))
            }),
        }
        let total = rows.len();
        let items: Vec<Value> = rows.iter().skip(offset).take(limit).map(|(b, st)| self.summarize(b, st)).collect();
        let next = if offset + limit < total { (offset + limit).to_string() } else { String::new() };
        Response::json(&json!({"items": items, "total": total, "nextCursor": next})).cached("no-store")
    }

    /// How many comics a listing holds in each decade, and how many are undated (C3.1).
    fn decades(&self, q: &HashMap<String, String>) -> Response {
        let rows = match self.listing(q) {
            Ok(rows) => rows,
            Err(error) => return error,
        };
        let mut decades: std::collections::BTreeMap<i64, usize> = std::collections::BTreeMap::new();
        let mut undated = 0;
        for (book, _) in rows.iter().filter(|(b, _)| b.kind.is_comic()) {
            match book.year {
                Some(year) => *decades.entry(year.div_euclid(10) * 10).or_default() += 1,
                None => undated += 1,
            }
        }
        let decades: Vec<Value> =
            decades.into_iter().map(|(decade, count)| json!({"decade": decade, "count": count})).collect();
        Response::json(&json!({"decades": decades, "undated": undated})).cached("no-store")
    }

    /// The books a listing's filters keep: shelf, collection, search, folder, source,
    /// format, series and tag, each with its reading state.
    fn listing(&self, q: &HashMap<String, String>) -> Result<Vec<(Book, BookState)>, Response> {
        let status = q.get("status").map(String::as_str).unwrap_or("");
        if !["", "reading", "want", "finished"].contains(&status) {
            return Err(Response::error(400, "status must be reading, want or finished"));
        }
        let collection = q.get("collection").filter(|c| !c.is_empty());
        let in_collection = collection.and_then(|c| self.store.collections().get(c.as_str()).cloned());
        let words: Vec<String> =
            q.get("q").map(|t| t.to_lowercase().split_whitespace().map(String::from).collect()).unwrap_or_default();
        // Desktop: "computer" (files here, downloads included) or "server".
        let source = q.get("source").map(String::as_str).unwrap_or("");
        if !["", "computer", "server"].contains(&source) {
            return Err(Response::error(400, "source must be computer or server"));
        }
        let format = q.get("format").map(String::as_str).unwrap_or("");
        if !["", "epub", "pdf", "cbz", "cbr", "cb7", "cbt", "images", "comics"].contains(&format) {
            return Err(Response::error(400, "Choose a supported book format."));
        }
        let series = q.get("series").map(|s| s.trim().to_lowercase()).filter(|s| !s.is_empty());
        let tag = q.get("tag").map(|s| s.trim().to_lowercase()).filter(|s| !s.is_empty());
        let overlays = tag.as_ref().map(|_| self.store.overlays());

        let books = self.books_in_view(self.folder_scope(q)?.as_deref());
        let rows: Vec<(Book, BookState)> = books
            .into_iter()
            .filter(|b| match source {
                "computer" => !b.remote,
                "server" => b.remote || self.server.on_server(&b.id),
                _ => true,
            })
            .filter(|b| match format {
                "" => true,
                "comics" => b.kind.is_comic(),
                "cbz" => b.kind == Kind::Cbz,
                "cbr" => b.kind == Kind::Cbr,
                "cb7" => b.kind == Kind::Cb7,
                "cbt" => b.kind == Kind::Cbt,
                "images" => b.kind == Kind::ImageFolder,
                _ => b.kind.format() == format,
            })
            .filter(|b| series.as_ref().is_none_or(|s| b.series.to_lowercase() == *s))
            .filter(|b| {
                tag.as_ref().is_none_or(|tag| {
                    overlays
                        .as_ref()
                        .and_then(|map| map.get(&b.local_id))
                        .and_then(|o| o.value.as_ref())
                        .is_some_and(|o| o.tags.iter().any(|name| name.to_lowercase() == *tag))
                })
            })
            .map(|b| {
                let st = self.store.state(&b.id);
                (b, st)
            })
            .filter(|(_, st)| status.is_empty() || st.status == status)
            .filter(|(b, _)| collection.is_none() || in_collection.as_ref().is_some_and(|c| c.contains_key(&b.id)))
            .filter(|(b, _)| {
                if words.is_empty() {
                    return true;
                }
                let hay = format!("{} {} {} {}", b.title, b.subtitle, b.authors.join(" "), b.series).to_lowercase();
                words.iter().all(|w| hay.contains(w.as_str()))
            })
            .collect();
        Ok(rows)
    }

    fn folder_scope(&self, q: &HashMap<String, String>) -> Result<Option<PathBuf>, Response> {
        let Some(id) = q.get("folder").filter(|id| !id.is_empty()) else { return Ok(None) };
        self.store
            .folders()
            .into_iter()
            .find(|path| folder_id(path) == *id)
            .map(Some)
            .ok_or_else(|| Response::error(404, "This folder is no longer in the library.").no_store())
    }

    fn books_in_view(&self, folder: Option<&Path>) -> Vec<Book> {
        match folder {
            Some(path) => self
                .store
                .display_books()
                .into_iter()
                .filter(|book| book.path.starts_with(path))
                .map(Book::presented)
                .collect(),
            None => self.all_books(),
        }
    }

    fn home(&self, q: &HashMap<String, String>) -> Response {
        let folder = match self.folder_scope(q) {
            Ok(folder) => folder,
            Err(error) => return error,
        };
        let books = self.books_in_view(folder.as_deref());
        let mut counts = json!({"reading": 0, "want": 0, "finished": 0});
        let mut current: Option<(&Book, BookState, i64)> = None;
        for b in &books {
            let st = self.store.state(&b.id);
            if let Some(n) = counts.get_mut(&st.status).and_then(|n| n.as_i64()) {
                counts[&st.status] = json!(n + 1);
            }
            let opened = st.last_opened_at.unwrap_or(0);
            let at = if folder.is_some() {
                opened.max(st.progress.as_ref().map_or(0, |progress| progress.progress_updated_at))
            } else {
                opened
            };
            if at > 0
                && st.status != "finished"
                && b.reading_unavailable().is_none()
                && current.as_ref().is_none_or(|(_, _, old)| at > *old)
                && (folder.is_none()
                    || (!b.pdf_pending() && (b.pdf_error.is_none() || b.pdf_locked()) && b.source_available()))
            {
                current = Some((b, st, at));
            }
        }
        let mut shelf_query = HashMap::from([("sort".into(), "recent".into()), ("limit".into(), "24".into())]);
        if let Some(id) = q.get("folder") {
            shelf_query.insert("folder".into(), id.clone());
        }
        let shelf = self.list_books(&shelf_query);
        let shelf: Value = serde_json::from_slice(&shelf.body).unwrap_or_default();
        let continue_reading = match current {
            Some((b, st, _)) => {
                let (chapter, minutes) = chapter_progress(b, &st, self.store.reading_speed());
                json!({"book": self.summarize(b, &st), "chapter": chapter, "minutesLeftInChapter": minutes})
            }
            None => Value::Null,
        };
        Response::json(&json!({
            "continueReading": continue_reading, "shelf": shelf["items"], "counts": counts, "total": books.len(),
        }))
        .cached("no-store")
    }

    fn collections(&self, q: &HashMap<String, String>) -> Response {
        let folder = match self.folder_scope(q) {
            Ok(folder) => folder,
            Err(error) => return error,
        };
        let ids = folder.map(|path| {
            self.books_in_view(Some(&path)).into_iter().map(|book| book.id).collect::<std::collections::HashSet<_>>()
        });
        let list: Vec<Value> = self
            .store
            .collections()
            .iter()
            .filter_map(|(name, books)| {
                let count = ids.as_ref().map_or(books.len(), |ids| books.keys().filter(|id| ids.contains(*id)).count());
                (count > 0).then(|| json!({"name": name, "books": count}))
            })
            .collect();
        Response::json(&Value::Array(list)).cached("no-store")
    }

    fn detail(&self, b: &Book) -> Response {
        if b.remote {
            let _ = self.store.quotes.register([b]);
        }
        if b.remote {
            return self.remote_detail(b);
        }
        if !b.source_available() {
            return Response::error(
                404,
                "Monterrey can no longer access this file. Reconnect its drive, or open the book from its new location.",
            )
            .no_store();
        }
        let mut updated;
        let b = if b.kind == Kind::Epub && b.extract_version < Kind::Epub.extract_version() {
            let epub = match self.epub(b) {
                Ok(epub) => epub,
                Err(error) => return Response::error(422, &format!("Cannot open EPUB: {error}")).no_store(),
            };
            updated = b.clone();
            self.store.upgrade_epub_layout(&mut updated, &epub.meta);
            &updated
        } else {
            b
        };
        let mut st = self.store.state(&b.id);
        if b.fixed_layout
            && let Some(p) = &mut st.progress
        {
            // Older builds counted positions by compressed size. Prefer the
            // saved page's href, so an old ordinal can't move the reader.
            let (old_page, href, _) = locator_position(&p.locator);
            let href = strip_fragment(&href);
            let matches = |s: &crate::model::SpineItem| strip_fragment(&s.href) == href;
            if !b.spine.get(old_page.wrapping_sub(1)).is_some_and(matches)
                && let Some(index) = b.spine.iter().position(matches)
            {
                let total = index as f64 / b.page_count.max(1) as f64;
                p.locator["locations"] = json!({"position": index + 1, "progression": 0, "totalProgression": total});
                p.total_progression = total;
            }
        }
        let mut d = self.summarize(b, &st);
        let highlights = st.highlights.values().filter(|h| !h.value["deleted"].as_bool().unwrap_or(false)).count();
        let server = self.server.account().map(|a| a.name).unwrap_or_default();
        let on_server = self.server.on_server(&b.id);
        let downloaded = b.folder.as_deref() == Some(self.server.downloads_dir());
        let library = if downloaded {
            format!("Downloaded from {}", if server.is_empty() { "a server" } else { &server })
        } else {
            b.folder
                .as_ref()
                .and_then(|f| f.file_name())
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_else(|| "Opened files".into())
        };
        let extra = json!({
            "description": b.description, "language": b.language, "publisher": b.publisher,
            "identifiers": b.identifiers, "wordCount": b.word_count,
            "contents": contents(b, &st),
            "minutesLeft": minutes_left(b, &st, self.store.reading_speed()),
            "highlights": highlights,
            "file": {
                "name": b.path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
                "size": b.size, "library": library, "path": b.path,
            },
            "links": match b.kind {
                Kind::Epub => json!({"manifest": format!("/api/books/{}/pub/manifest.json", b.id)}),
                Kind::Pdf => json!({
                    "pages": format!("/api/books/{}/pages", b.id),
                    "file": format!("/api/books/{}/file", b.id),
                }),
                _ => json!({"pages": format!("/api/books/{}/pages", b.id)}),
            },
            "desktop": {"local": true, "server": on_server, "downloaded": downloaded, "serverName": server},
        });
        if let (Some(d), Some(extra)) = (d.as_object_mut(), extra.as_object()) {
            for (k, v) in extra {
                if !(v.is_string() && v.as_str() == Some("")) {
                    d.insert(k.clone(), v.clone());
                }
            }
        }
        Response::json(&d).cached("no-store")
    }

    fn set_state(&self, b: &Book, body: Value) -> Response {
        let status = match body.get("status") {
            None | Some(Value::Null) => None,
            Some(Value::String(s)) if ["", "reading", "want", "finished"].contains(&s.as_str()) => Some(s.as_str()),
            _ => return Response::error(400, "status must be reading, want, finished or empty"),
        };
        let opened = body["opened"].as_bool().unwrap_or(false);
        let at = body["updatedAt"].as_i64().filter(|t| *t > 0).unwrap_or_else(now_ms);
        let st = match self.store.set_status(&b.id, status, opened, at) {
            Ok(st) => st,
            Err(error) => return Response::error(507, &error),
        };
        if let Some(status) = status.filter(|_| st.status_updated_at == at)
            && let Err(error) = self.server.enqueue(Change::new("status", &b.id, "", at, json!({"status": status})))
        {
            return Response::error(507, &error);
        }
        if opened
            && st.last_opened_at == Some(at)
            && let Err(error) = self.server.enqueue(Change::new("opened", &b.id, "", at, json!({"opened": true})))
        {
            return Response::error(507, &error);
        }
        Response::json(&json!({
            "status": st.status, "statusUpdatedAt": st.status_updated_at,
            "lastOpenedAt": st.last_opened_at.map(|t| t / 1000), "openedUpdatedAt": st.last_opened_at.unwrap_or(0),
        }))
    }

    fn get_progress(&self, b: &Book) -> Response {
        let p = self.store.state(&b.id).progress;
        Response::json(&progress_json(p.as_ref())).cached("no-store")
    }

    fn set_progress(&self, b: &Book, body: Value) -> Response {
        let total = body["totalProgression"].as_f64();
        if !body["locator"].is_object()
            || body["locator"]["href"].as_str().is_none_or(str::is_empty)
            || total.is_none_or(|t| !(0.0..=1.0).contains(&t))
        {
            return Response::error(400, "a valid Locator and totalProgression between 0 and 1 are required");
        }
        let at = body["updatedAt"].as_i64().filter(|t| *t > 0).unwrap_or_else(now_ms);
        let saved = match self.store.set_progress(
            &b.id,
            Progress {
                locator: body["locator"].clone(),
                total_progression: total.unwrap_or(0.0),
                progress_updated_at: at,
                device_name: String::new(),
            },
        ) {
            Ok(saved) => saved,
            Err(error) => return Response::error(507, &error),
        };
        // Queued only when this write won (an older position from the page loses).
        if saved.device_name.is_empty()
            && saved.progress_updated_at == at
            && let Err(error) = self.server.enqueue(Change::new(
                "progress",
                &b.id,
                "",
                saved.progress_updated_at,
                json!({"locator": saved.locator, "totalProgression": saved.total_progression}),
            ))
        {
            return Response::error(507, &error);
        }
        Response::json(&progress_json(Some(&saved)))
    }

    fn add_bookmark(&self, b: &Book, mut body: Value) -> Response {
        let locator = body["locator"].take();
        let valid_href = locator["href"].as_str().is_some_and(|href| !href.trim().is_empty());
        let valid_type = locator["type"].as_str().is_some_and(|kind| !kind.trim().is_empty());
        let locations = &locator["locations"];
        let valid_position = b.kind == Kind::Epub
            || locations["position"].as_u64().is_some_and(|page| {
                (1..=b.page_count as u64).contains(&page)
                    || (b.pdf_locked() && (1..=u64::from(u32::MAX)).contains(&page))
            });
        if !valid_href || !valid_type || !locations.is_object() || !valid_position {
            return Response::error(400, "A bookmark needs a valid reading position").no_store();
        }
        match self.store.add_bookmark(&b.id, locator) {
            Ok(bookmark) => Response::json(&json!(bookmark)).no_store(),
            Err(error) => Response::error(507, &error).no_store(),
        }
    }

    fn put_highlight(&self, b: &Book, id: &str, body: Value) -> Response {
        let valid_id =
            !id.is_empty() && id.len() <= 80 && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-');
        if b.kind != Kind::Epub || !valid_id {
            return Response::error(400, "a valid EPUB highlight id is required");
        }
        let deleted = body["deleted"].as_bool().unwrap_or(false);
        let mut value = json!({"deleted": deleted});
        if !deleted {
            let color = body["color"].as_str().filter(|c| !c.is_empty()).unwrap_or("paper");
            if !["paper", "rose", "sage", "lavender"].contains(&color) {
                return Response::error(400, "unknown highlight color");
            }
            let note = body["note"].as_str().unwrap_or("");
            if body["locator"]["text"]["highlight"].as_str().is_none_or(str::is_empty) || note.len() > 16000 {
                return Response::error(
                    400,
                    "a highlight needs a Locator with selected text and a note of at most 16000 bytes",
                );
            }
            value["locator"] = body["locator"].clone();
            value["color"] = json!(color);
            value["note"] = json!(note);
        }
        let at = body["updatedAt"].as_i64().unwrap_or_else(now_ms);
        let item = match self.store.put_highlight(&b.id, id, at, value) {
            Ok(item) => item,
            Err(error) => return Response::error(507, &error),
        };
        if item.updated_at == at
            && let Err(error) = self.server.enqueue(Change::new("highlight", &b.id, id, at, item.value.clone()))
        {
            return Response::error(507, &error);
        }
        Response::json(&serde_json::to_value(item).unwrap_or_default())
    }

    fn set_collection(&self, b: &Book, body: Value) -> Response {
        let name = body["name"].as_str().unwrap_or("").trim().to_string();
        if name.is_empty() || name.chars().count() > 80 || name.chars().any(char::is_control) {
            return Response::error(400, "collection name must be 1 to 80 characters with no control characters");
        }
        let deleted = body["deleted"].as_bool().unwrap_or(false);
        let at = body["updatedAt"].as_i64().unwrap_or_else(now_ms);
        if let Err(error) = self.store.set_collection(&b.id, &name, deleted, at) {
            return Response::error(507, &error);
        }
        if let Err(error) =
            self.server.enqueue(Change::new("collection", &b.id, &name, at, json!({"deleted": deleted})))
        {
            return Response::error(507, &error);
        }
        let st = self.store.state(&b.id);
        Response::json(&json!({
            "bookId": b.id, "kind": "collection", "id": name, "updatedAt": at,
            "value": if deleted { json!({"deleted": true}) } else { json!({"deleted": false, "book": self.summarize(b, &st)}) },
        }))
    }

    // --- files ------------------------------------------------------------------

    fn cover(&self, b: &Book, size: &str) -> Response {
        if size != "sm" && size != "md" {
            return Response::error(400, "size must be sm or md");
        }
        let cover = self
            .store
            .overlay(&b.local_id)
            .and_then(|overlay| overlay.cover)
            .filter(|id| crate::catalog::valid_cover_id(id))
            .unwrap_or_else(|| b.local_id.clone());
        match std::fs::read(self.store.cover_path(&cover, size)) {
            Ok(body) => Response::bytes("image/jpeg", body).cached("max-age=31536000, immutable"),
            Err(_) => Response::error(404, "no cover"),
        }
    }

    fn metadata_overlay(&self, id: &str, body: Option<&[u8]>) -> Response {
        let Some(book) = self.store.book(id) else {
            return Response::error(404, "No local book.");
        };
        let overlay = if let Some(body) = body {
            if body.len() > 17 << 20 {
                return Response::error(413, "Choose a cover image under 12 MiB.");
            }
            let Ok(mut input) = serde_json::from_slice::<Value>(body) else {
                return Response::error(400, "Invalid metadata.");
            };
            let Ok(mut overlay) = serde_json::from_value::<crate::catalog::Overlay>(input["metadata"].take()) else {
                return Response::error(400, "Invalid metadata.");
            };
            overlay.cover = None;
            if !overlay.normalize() {
                return Response::error(400, "Check the title, metadata fields and series number.");
            }
            if let Some(data) = input["cover"].as_str() {
                let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(data) else {
                    return Response::error(400, "Invalid cover image.");
                };
                if bytes.len() > 12 << 20 {
                    return Response::error(413, "Choose a cover image under 12 MiB.");
                }
                match self.store.save_overlay_cover(&bytes) {
                    Ok(id) => overlay.cover = Some(id),
                    Err(error) => return Response::error(422, &error),
                }
            } else if input["defaultCover"] != true {
                overlay.cover = self.store.overlay(&book.id).and_then(|o| o.cover);
            }
            Some(overlay)
        } else {
            None
        };
        match self.store.set_overlay(&book.id, overlay) {
            Ok(()) => Response::no_content(),
            Err(error) => Response::error(507, &error).no_store(),
        }
    }

    fn hide_book(&self, id: &str) -> Response {
        let Some(book) = self.store.book(id) else {
            return Response::error(404, "No local book.");
        };
        match self.store.set_hidden(&book.id, true) {
            Ok(()) => Response::no_content(),
            Err(error) => Response::error(507, &error).no_store(),
        }
    }

    fn catalog_facets(&self) -> Response {
        let overlays = self.store.overlays();
        let mut tags = std::collections::BTreeSet::new();
        let mut series = std::collections::BTreeSet::new();
        for book in self.all_books() {
            if !book.series.is_empty() {
                series.insert(book.series);
            }
            if let Some(overlay) = overlays.get(&book.local_id).and_then(|record| record.value.as_ref()) {
                tags.extend(overlay.tags.iter().cloned());
            }
        }
        Response::json(&json!({"tags": tags.into_iter().take(1000).collect::<Vec<_>>(),
            "series": series.into_iter().take(1000).collect::<Vec<_>>()}))
        .no_store()
    }

    fn save_catalog_search(&self, body: Value) -> Response {
        let name = body["name"].as_str().map(str::trim).unwrap_or("");
        let query = body["query"].as_str();
        if name.is_empty()
            || name.len() > 240
            || name.chars().any(char::is_control)
            || (query.is_none() && !body["query"].is_null())
            || query.is_some_and(|query| !crate::catalog::valid_shelf(query))
        {
            return Response::error(400, "Choose a name and valid search filters.");
        }
        match self.store.set_saved_search(name.into(), query.map(String::from)) {
            Ok(()) => Response::no_content(),
            Err(error) => Response::error(507, &error).no_store(),
        }
    }

    fn pages(&self, b: &Book) -> Response {
        if b.kind == Kind::Epub {
            return Response::error(400, "Pages are only available for comics and PDFs.");
        }
        if b.kind == Kind::Pdf {
            if let Some(error) = b.pdf_error.as_ref().filter(|_| !b.pdf_locked()) {
                return Response::error(422, error);
            }
            if b.pdf_pending() {
                return Response::error(409, "This PDF is still being inspected.");
            }
            let pages: Vec<Value> = b
                .pages
                .iter()
                .enumerate()
                .map(|(index, page)| {
                    json!({
                        "index": index, "width": page.width, "height": page.height, "spread": page.spread(),
                    })
                })
                .collect();
            return Response::json(&json!({
                "readingDirection": "ltr", "pages": pages,
                "localPdf": {"size": b.size, "revision": pdf::revision(b), "locked": b.pdf_locked()},
            }))
            .no_store();
        }
        let pages: Vec<Value> = b
            .pages
            .iter()
            .enumerate()
            .map(|(i, p)| {
                json!({
                    "index": i, "href": p.name, "width": p.width, "height": p.height, "spread": p.spread(),
                    "url": format!("/api/books/{}/pages/{i}", b.id),
                })
            })
            .collect();
        Response::json(&json!({
            "readingDirection": b.reading_direction, "pages": pages,
            "localCbr": b.kind.extracts_pages(), "comicSource": b.kind.comic_label(),
        }))
    }

    fn comic_geometry(&self, book: &Book) -> Response {
        if book.remote || !book.kind.extracts_pages() {
            return Response::error(404, "No local comic extraction.").no_store();
        }
        match self.comic(book) {
            Ok(comic) => Response::json(&json!(comic.geometry().unwrap_or_default())).no_store(),
            Err(error) => Response::error(422, &error).no_store(),
        }
    }

    fn comic_siblings(&self, book: &Book, command: Option<Value>) -> Response {
        if book.remote || !book.kind.is_comic() {
            return Response::error(404, "Sibling navigation needs a local comic.").no_store();
        }
        let (previous, next) = match crate::comic_sources::siblings(&book.path) {
            Ok(paths) => paths,
            Err(error) => return Response::error(422, &error).no_store(),
        };
        if let Some(command) = command {
            let path = match command["direction"].as_str() {
                Some("previous") => previous,
                Some("next") => next,
                _ => return Response::error(400, "Choose the previous or next comic.").no_store(),
            };
            let Some(path) = path else {
                return Response::error(404, "There is no comic in that direction.").no_store();
            };
            return match self.store.add_file(&path, book.folder.as_deref()) {
                Ok(id) => Response::json(&json!({"id": id})).no_store(),
                Err(error) => Response::error(422, &error).no_store(),
            };
        }
        let name =
            |path: Option<PathBuf>| path.and_then(|p| p.file_name().map(|name| name.to_string_lossy().into_owned()));
        Response::json(&json!({"previous": name(previous), "next": name(next)})).no_store()
    }

    fn comic_view(&self, book: &Book, body: Option<&[u8]>) -> Response {
        if !book.kind.is_comic() {
            return Response::error(404, "No comic view settings for this title.").no_store();
        }
        if let Some(body) = body {
            let Some(view) = (body.len() <= 2048)
                .then(|| serde_json::from_slice::<ComicView>(body).ok())
                .flatten()
                .filter(ComicView::valid)
            else {
                return Response::error(400, "Choose valid comic view settings.").no_store();
            };
            return match self.store.save_comic_view(&book.id, view) {
                Ok(()) => Response::no_content(),
                Err(error) => Response::error(507, &error).no_store(),
            };
        }
        Response::json(&json!(self.store.state(&book.id).comic_view)).no_store()
    }

    fn cbr_status(&self, book: &Book, n: &str, command: Option<Value>) -> Response {
        let Some(n) =
            n.parse::<usize>().ok().filter(|n| !book.remote && book.kind.extracts_pages() && *n < book.pages.len())
        else {
            return Response::error(404, "No such local CBR page.").no_store();
        };
        let command = match command {
            None => None,
            Some(body) => {
                let Some(attempt) = body["attempt"].as_u64() else {
                    return Response::error(400, "An extraction attempt is required.").no_store();
                };
                let action = match body["action"].as_str() {
                    Some("cancel") => ExtractionAction::Cancel,
                    Some("retry") => ExtractionAction::Retry,
                    _ => return Response::error(400, "Expected cancel or retry.").no_store(),
                };
                Some((action, attempt))
            }
        };
        let comic = match self.comic(book) {
            Ok(c) => c,
            Err(e) => return Response::error(422, &e).no_store(),
        };
        match comic.extraction(n, &book.path, command) {
            Some(status) => Response::json(&json!(status)).no_store(),
            None => Response::error(404, "No such local CBR page.").no_store(),
        }
    }

    /// Enhances only the page requested by this reader window, from its local
    /// edition. The renderer never supplies filesystem paths or image bytes.
    pub fn upscale_page(&self, owner: &str, method: &str, body: &[u8]) -> Response {
        #[derive(serde::Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Page {
            token: String,
            book_id: Option<String>,
            page: Option<usize>,
        }
        let Ok(request) = serde_json::from_slice::<Page>(body) else {
            return Response::error(400, "Choose a local comic page.").no_store();
        };
        if !Upscale::valid_token(&request.token) {
            return Response::error(400, "Invalid page request.").no_store();
        }
        if method == "DELETE" {
            self.upscale.cancel(owner, &request.token);
            return Response::no_content().no_store();
        }
        let Some((b, n)) = request.book_id.zip(request.page).and_then(|(id, n)| {
            self.book(&id).filter(|b| !b.remote && b.kind.is_comic() && n < b.pages.len()).map(|b| (b, n))
        }) else {
            return Response::error(404, "Upscaling requires a local comic page.").no_store();
        };
        let variant = format!("{}-{}-{n}.png", Upscale::cache_version(), b.fingerprint);
        let cached = self.store.cache.page(&b.local_id, &variant);
        if let Some(body) = cached {
            return Response::bytes("image/png", body).no_store();
        }
        let result =
            self.upscale.render(owner, &request.token, self.store.data_dir(), self.store.cache_dir(), |stop| {
                use std::time::{Duration, Instant};
                let comic = self.comic(&b)?;
                let start = Instant::now();
                while let Some(status) = comic.extraction(n, &b.path, None) {
                    crate::upscale::check_cancel(stop)?;
                    match status.state {
                        PageState::Ready => break,
                        PageState::Extracting if start.elapsed() < Duration::from_secs(45) => {
                            std::thread::sleep(Duration::from_millis(125))
                        }
                        _ => {
                            return Err(status.message.unwrap_or_else(|| {
                                "This page is not ready yet. Retry from Aa once the original is visible.".into()
                            }));
                        }
                    }
                }
                crate::upscale::check_cancel(stop)?;
                comic.page(n)?.map(|(_, bytes)| bytes).ok_or_else(|| "The original page is not available.".into())
            });
        match result {
            Ok(body) => {
                self.store.cache.put_page(&b.local_id, &variant, &body);
                Response::bytes("image/png", body).no_store()
            }
            Err(error) => Response::error(422, &error).no_store(),
        }
    }

    /// One comic page, scaled down to ?w= when it's wider (JPEG, cached on disk).
    fn page(&self, b: &Book, n: &str, w: Option<&String>, refresh: bool) -> Response {
        let Some(n) = n.parse::<usize>().ok().filter(|n| *n < b.pages.len() && b.kind.is_comic()) else {
            return Response::error(404, "no such page");
        };
        let width = match w.map(|w| w.parse::<u32>()) {
            None => 0,
            Some(Ok(w)) if w > 0 => (w.min(4096).div_ceil(PAGE_WIDTH_STEP) * PAGE_WIDTH_STEP).min(4096),
            Some(_) => return Response::error(400, "w must be a positive integer"),
        };
        let page = &b.pages[n];
        if let Some(error) = crate::comic::unsupported_image(&page.name) {
            return Response::error(422, &error).no_store();
        }
        let small_enough =
            width == 0 || (!page.name.to_ascii_lowercase().ends_with(".bmp") && page.width > 0 && width >= page.width);
        let variant = format!("{}-{n}-{width}.jpg", &b.fingerprint[..12]);
        if !small_enough
            && !refresh
            && let Some(body) = self.store.cache.page(&b.local_id, &variant)
        {
            return Response::bytes("image/jpeg", body).cached("max-age=86400");
        }
        let comic = match self.comic(b) {
            Ok(c) => c,
            Err(e) => return Response::error(422, &e),
        };
        if let Some(status) = comic.extraction(n, &b.path, None) {
            match status.state {
                PageState::Ready => {}
                PageState::Failed => {
                    return Response::error(422, status.message.as_deref().unwrap_or("Could not extract this page."))
                        .no_store();
                }
                PageState::Cancelled | PageState::Cancelling => {
                    return Response::error(409, "CBR extraction was cancelled. Retry to continue.").no_store();
                }
                PageState::Extracting => {
                    return Response::error(409, "Monterrey is still extracting this CBR page.").no_store();
                }
            }
        }
        let (name, data) = match comic.page(n) {
            Ok(Some(page)) => page,
            Ok(None) => return Response::error(404, "page is not available"),
            Err(error) => return Response::error(422, &error),
        };
        if !small_enough {
            match resize_jpeg(&data, width) {
                Ok(Some(jpeg)) => {
                    self.store.cache.put_page(&b.local_id, &variant, &jpeg);
                    return Response::bytes("image/jpeg", jpeg).cached("max-age=86400");
                }
                Ok(None) => {}
                Err(error) => return Response::error(422, &error),
            }
        }
        Response::bytes(mime_for(&name), data).cached("max-age=86400")
    }

    fn publication(&self, b: &Book, path: &str) -> Response {
        if b.kind != Kind::Epub {
            return Response::error(400, "only EPUBs are served as web publications");
        }
        let epub = match self.epub(b) {
            Ok(e) => e,
            Err(e) => return Response::error(422, &format!("cannot open publication: {e}")),
        };
        match path {
            "manifest.json" => {
                let mut m = epub.manifest.clone();
                if let Some(l) = m["links"].as_array_mut() {
                    l.push(json!({"rel": "self", "href": format!("/api/books/{}/pub/manifest.json", b.id), "type": "application/webpub+json"}))
                }
                Response::json(&m)
            }
            "~readium/positions.json" => Response::json(&epub.positions),
            href => match epub.read(href) {
                Ok(Some(body)) => Response::bytes(mime_for(href), body),
                Ok(None) => Response::error(404, "no such resource"),
                Err(error) => Response::error(422, &error),
            },
        }
    }

    /// Finds text in an EPUB, as the server's search: case-insensitive, with
    /// Locators carrying text context so the reader can jump to and mark hits.
    fn search(&self, b: &Book, q: &HashMap<String, String>) -> Response {
        let query = q.get("q").map(|s| s.split_whitespace().collect::<Vec<_>>().join(" ")).unwrap_or_default();
        if query.chars().count() < 2 || query.len() > 200 {
            return Response::error(400, "q must be 2–200 characters");
        }
        let limit = q.get("limit").and_then(|l| l.parse::<usize>().ok()).unwrap_or(100).clamp(1, 500);
        let epub = match self.epub(b) {
            Ok(e) => e,
            Err(e) => return Response::error(422, &e),
        };
        let st = self.store.state(&b.id);
        let chapters = contents(b, &st);
        let needle: Vec<char> = query.to_lowercase().chars().collect();
        let mut results = Vec::new();
        let mut total = 0;
        let mut start = 1usize;
        let documents = match epub.documents() {
            Ok(documents) => documents,
            Err(error) => return Response::error(422, &error),
        };
        for (i, document) in documents.enumerate() {
            let (href, markup) = match document {
                Ok(document) => document,
                Err(error) => return Response::error(422, &error),
            };
            let positions = b.spine.get(i).map_or(1, |s| s.positions);
            let text = strip_markup(&markup).split_whitespace().collect::<Vec<_>>().join(" ");
            let chars: Vec<(usize, char)> = text.char_indices().collect();
            let lower: Vec<char> = chars.iter().map(|(_, c)| c.to_lowercase().next().unwrap_or(*c)).collect();
            let mut k = 0;
            while k + needle.len() <= lower.len() {
                if lower[k..k + needle.len()] != needle[..] {
                    k += 1;
                    continue;
                }
                total += 1;
                if results.len() < limit {
                    let from = chars[k].0;
                    let to = chars.get(k + needle.len()).map_or(text.len(), |(o, _)| *o);
                    let progression = from as f64 / text.len().max(1) as f64;
                    let position = start + ((progression * positions as f64) as usize).min(positions.saturating_sub(1));
                    let total_progression =
                        ((start - 1) as f64 + progression * positions as f64) / b.page_count.max(1) as f64;
                    let chapter = chapters
                        .iter()
                        .rfind(|c| c["startPosition"].as_u64().unwrap_or(0) as usize <= position)
                        .and_then(|c| c["title"].as_str())
                        .unwrap_or("");
                    let mut result = json!({"locator": {
                        "href": href, "type": "application/xhtml+xml",
                        "locations": {"progression": progression, "position": position, "totalProgression": total_progression},
                        "text": {"before": tail(&text[..from], 60), "highlight": &text[from..to], "after": head(&text[to..], 60)},
                    }});
                    if !chapter.is_empty() {
                        result["chapter"] = json!(chapter);
                    }
                    results.push(result);
                }
                k += needle.len();
            }
            start += positions;
        }
        Response::json(&json!({"query": query, "results": results, "total": total, "truncated": total > results.len()}))
    }

    // --- desktop ----------------------------------------------------------------

    fn local_info(&self) -> Response {
        let (folders, books, opened) = self.store.folder_inventory();
        let folders: Vec<Value> = folders
            .into_iter()
            .map(|folder| {
                let path = &folder.path;
                let name = path.file_name().unwrap_or(path.as_os_str()).to_string_lossy();
                json!({
                    "id": folder_id(path), "path": path, "name": name, "books": folder.books,
                    "available": folder.unavailable.is_none(), "unavailableReason": folder.unavailable,
                })
            })
            .collect();
        Response::json(&json!({"folders": folders, "openedFiles": opened, "books": books})).no_store()
    }

    fn delete_folder(&self, q: &HashMap<String, String>) -> Response {
        let folder = match self.folder_scope(q) {
            Ok(Some(folder)) => folder,
            Err(error) => return error,
            Ok(None) => {
                let Some(path) = q.get("path") else { return Response::error(400, "A library folder is required.") };
                let Some(folder) = self.store.folders().into_iter().find(|folder| folder.as_path() == Path::new(path))
                else {
                    return Response::error(404, "This folder is no longer in the library.");
                };
                folder
            }
        };
        match self.store.remove_folder(&folder) {
            Ok(()) => self.local_info(),
            Err(error) => Response::error(507, &error),
        }
    }

    fn rescan_folders(&self, q: &HashMap<String, String>) -> Response {
        let folders = match self.folder_scope(q) {
            Ok(Some(folder)) => vec![folder],
            Ok(None) => self.store.folders(),
            Err(error) => return error,
        };
        let reports: Vec<Value> = folders.iter().map(|folder| report_json(&self.store.scan_folder(folder))).collect();
        Response::json(&json!({"folders": reports})).no_store()
    }

    /// Adds files by path and returns their ordered results as well as ids and failures.
    pub fn add_files(&self, body: Value) -> Response {
        let paths: Vec<PathBuf> = body["paths"]
            .as_array()
            .map(|a| a.iter().filter_map(|p| p.as_str().map(PathBuf::from)).collect())
            .unwrap_or_default();
        Response::json(&self.add_paths(&paths).json()).no_store()
    }

    pub fn add_folder(&self, body: Value) -> Response {
        let Some(path) = body["path"].as_str() else { return Response::error(400, "path is required") };
        match self.store.add_folder(Path::new(path)) {
            Ok(report) => Response::json(&report_json(&report)),
            Err(e) => Response::error(400, &e),
        }
    }
}

fn report_json(r: &crate::store::ScanReport) -> Value {
    let failed: Vec<Value> = r.failed.iter().map(|(p, e)| json!({"path": p.to_string_lossy(), "error": e})).collect();
    json!({
        "id": folder_id(&r.folder), "path": r.folder, "added": r.added, "updated": r.updated, "removed": r.removed,
        "available": r.unavailable.is_none(), "unavailableReason": r.unavailable, "failed": failed,
    })
}

fn local_user() -> Value {
    json!({"id": USER_ID, "username": "You", "isAdmin": false, "disabled": false, "createdAt": 0, "libraryIds": []})
}

fn progress_json(p: Option<&Progress>) -> Value {
    match p {
        Some(p) if !p.locator.is_null() => json!({
            "locator": p.locator, "totalProgression": p.total_progression, "progressUpdatedAt": p.progress_updated_at,
            "deviceName": if p.device_name.is_empty() { "This computer" } else { &p.device_name },
        }),
        _ => json!({"totalProgression": 0, "progressUpdatedAt": 0}),
    }
}

fn radix36(mut n: i64) -> String {
    const DIGITS: &[u8] = b"0123456789abcdefghijklmnopqrstuvwxyz";
    if n <= 0 {
        return "0".into();
    }
    let mut out = Vec::new();
    while n > 0 {
        out.push(DIGITS[(n % 36) as usize]);
        n /= 36;
    }
    out.reverse();
    String::from_utf8(out).unwrap_or_default()
}

fn tail(s: &str, n: usize) -> &str {
    let count = s.chars().count();
    if count <= n { s } else { &s[s.char_indices().nth(count - n).map_or(0, |(i, _)| i)..] }
}

fn head(s: &str, n: usize) -> &str {
    s.char_indices().nth(n).map_or(s, |(i, _)| &s[..i])
}

// --- contents, as server/internal/httpapi/books.go ------------------------------------

fn strip_fragment(href: &str) -> String {
    percent_decode(href.split('#').next().unwrap_or("").trim_start_matches('/'))
}

fn locator_position(locator: &Value) -> (usize, String, f64) {
    (
        locator["locations"]["position"].as_u64().unwrap_or(0) as usize,
        locator["href"].as_str().unwrap_or("").to_string(),
        locator["locations"]["progression"].as_f64().unwrap_or(0.0),
    )
}

/// Maps the TOC onto reading positions: where each entry starts, how many
/// positions it spans, and whether the reader has passed it.
fn contents(b: &Book, st: &BookState) -> Vec<Value> {
    if b.kind != Kind::Epub || b.spine.is_empty() {
        return Vec::new();
    }
    let mut start: HashMap<String, usize> = HashMap::new();
    let mut count: HashMap<String, usize> = HashMap::new();
    let mut pos = 1;
    for s in &b.spine {
        start.insert(strip_fragment(&s.href), pos);
        count.insert(strip_fragment(&s.href), s.positions);
        pos += s.positions;
    }
    let end = pos;
    let start_of = |e: &TocEntry| -> Option<usize> {
        let file = strip_fragment(&e.href);
        let mut p = *start.get(&file)?;
        let n = count.get(&file).copied().unwrap_or(0);
        if n > 0 && e.progression > 0.0 {
            p += ((e.progression * n as f64) as usize).min(n - 1);
        }
        Some(p)
    };

    // Unwrap an entry that holds several children and most of the book.
    let mut toc = b.toc.clone();
    for i in 0..toc.len() {
        let Some(p) = start_of(&toc[i]) else { continue };
        if toc[i].children.len() < 2 {
            continue;
        }
        let next = toc[i + 1..].iter().filter_map(&start_of).find(|q| *q > p).unwrap_or(end);
        if (next - p) as f64 > 0.5 * (end - 1) as f64 {
            let children = toc[i].children.clone();
            toc.splice(i..=i, children);
            break;
        }
    }

    let mut flat: Vec<(String, String, usize, usize)> = Vec::new(); // title, href, level, start
    fn walk(
        entries: &[TocEntry],
        level: usize,
        flat: &mut Vec<(String, String, usize, usize)>,
        start_of: &dyn Fn(&TocEntry) -> Option<usize>,
    ) {
        for e in entries {
            let Some(p) = start_of(e) else { continue };
            flat.push((e.title.clone(), e.href.clone(), level, p));
            if level < 1 {
                walk(&e.children, level + 1, flat, start_of);
            }
        }
    }
    walk(&toc, 0, &mut flat, &start_of);

    let progress = st.progress.as_ref();
    let mut current = progress.map(|p| locator_position(&p.locator).0).unwrap_or(0);
    if current == 0
        && let Some(p) = progress.filter(|p| p.total_progression > 0.0)
    {
        current = (p.total_progression * b.page_count as f64).ceil() as usize;
    }
    let mut out = Vec::with_capacity(flat.len());
    for i in 0..flat.len() {
        let (title, href, level, begin) = &flat[i];
        let next = flat[i + 1..].iter().find(|f| f.2 <= *level && f.3 > *begin).map_or(end, |f| f.3);
        let state = if current == 0 || current < *begin {
            "unread"
        } else if current >= next {
            "read"
        } else {
            "current"
        };
        out.push(json!({
            "title": title, "href": href, "level": level, "startPosition": begin,
            "pages": next.saturating_sub(*begin), "state": state,
        }));
    }
    out
}

fn minutes_left(b: &Book, st: &BookState, wpm: f64) -> i64 {
    if b.kind != Kind::Epub || b.fixed_layout {
        return 0;
    }
    let done = st.progress.as_ref().map_or(0.0, |p| p.total_progression);
    (b.word_count as f64 * (1.0 - done) / wpm).ceil() as i64
}

fn chapter_progress(b: &Book, st: &BookState, wpm: f64) -> (String, i64) {
    let Some(p) = st.progress.as_ref() else { return (String::new(), 0) };
    let (_, href, progression) = locator_position(&p.locator);
    if href.is_empty() {
        return (String::new(), 0);
    }
    let mut minutes = 0;
    for s in &b.spine {
        if !b.fixed_layout && strip_fragment(&s.href) == strip_fragment(&href) {
            minutes = (s.words as f64 * (1.0 - progression) / wpm).ceil() as i64;
        }
    }
    let titles: Vec<String> = contents(b, st)
        .iter()
        .filter(|c| c["state"] == "current")
        .filter_map(|c| c["title"].as_str().map(String::from))
        .collect();
    (titles.join(" · "), minutes)
}

// The protocol handler serves requests from several threads.
const _: () = {
    const fn check<T: Send + Sync>() {}
    check::<Core>();
};
