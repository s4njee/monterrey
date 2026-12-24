//! The local API: the subset of the server's `/api` (server/api/openapi.yaml)
//! that the web app uses for reading, answered from the local library. The
//! response shapes follow server/internal/httpapi so `web/` runs unchanged.
//!
//! Desktop additions live under `/api/local/` (folders, adding files).

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use base64::Engine;
use serde_json::{Value, json};

use crate::archive::Part;
use crate::book_text::BookText;
use crate::browse::Scope;
use crate::comic::{Comic, ExtractionAction, PageState};
use crate::comic_dates;
use crate::copies::Copies;
use crate::dictionary::Dictionaries;
use crate::epub::Epub;
use crate::free_comics::FreeComics;
use crate::gutenberg::Gutenberg;
use crate::gutenberg_cover;
use crate::images::{PAGE_WIDTH_STEP, resize_jpeg};
use crate::koreader::Koreader;
use crate::manga::Manga;
use crate::model::{Book, Kind, TocEntry};
use crate::news::News;
use crate::opds::{Opds, is_stream};
use crate::open::folder_id;
use crate::pdf::{self, Queue};
use crate::profile::{BLOCKED, ProfileFile};
use crate::server::{Change, MemorySecrets, Secrets, Server, remote_as_book};
use crate::speech::Speech;
use crate::store::{BookState, ComicView, Progress, Store, SyncItem};
use crate::updates::Updates;
use crate::upscale::Upscale;
use crate::util::{mime_for, now_ms, percent_decode, query_pairs, strip_markup};
use crate::words::Word;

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
    pub dictionaries: Dictionaries,
    gutenberg: Gutenberg,
    manga: Manga,
    free_comics: FreeComics,
    pub(crate) opds: Opds,
    koreader: Koreader,
    speech: Speech,
    pub(crate) text: BookText,
    pub(crate) copies: Copies,
    pub(crate) news: News,
    pub(crate) updates: Updates,
    /// Catalog addresses with keys in them just moved to the keychain (B13.1), so the
    /// app forgets pages it saved with them.
    pub addresses_moved: bool,
    epubs: Mutex<HashMap<String, Arc<Epub>>>,
    comics: Mutex<HashMap<String, Arc<Comic>>>,
    pub(crate) pdf_queue: Mutex<Queue>,
}

pub(crate) const HIGHLIGHT_COLORS: [&str; 4] = ["paper", "rose", "sage", "lavender"];

/// A highlight's or a page note's tags (B7.3), as the server checks them; the old ones when `body` has none.
fn tags(body: &Value, old: &Value) -> Result<Value, &'static str> {
    if body["tags"].is_null() {
        return Ok(if old["tags"].is_array() { old["tags"].clone() } else { json!([]) });
    }
    let list = body["tags"].as_array().ok_or("tags are a list")?;
    let mut seen = HashSet::new();
    let fine = |tag: &Value| {
        tag.as_str().is_some_and(|tag| {
            (1..=40).contains(&tag.chars().count())
                && tag == tag.trim()
                && !tag.contains(|c: char| c == ',' || c.is_control())
                && seen.insert(tag.to_lowercase())
        })
    };
    if !list.iter().all(fine) {
        return Err("a tag is 1 to 40 characters without commas, and is given once");
    }
    if list.len() > 20 {
        return Err("a note has at most 20 tags");
    }
    Ok(body["tags"].clone())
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
        let opds = Opds::new(secrets.clone());
        let addresses_moved = !store.profile().blocked() && opds.hide_addresses(&store);
        Self {
            addresses_moved,
            dictionaries: Dictionaries::new(store.data_dir()),
            text: BookText::new(store.data_dir()),
            copies: Copies::default(),
            news: News::new(store.data_dir()),
            updates: Updates::new(store.data_dir()),
            store,
            server,
            gutenberg: Gutenberg::default(),
            manga: Manga::default(),
            free_comics: FreeComics::default(),
            opds,
            koreader: Koreader::new(secrets),
            speech: Speech::default(),
            epubs: Mutex::default(),
            comics: Mutex::default(),
            pdf_queue: Mutex::default(),
            upscale: Upscale::default(),
        }
    }

    pub fn restore_profile(&self, file: ProfileFile) -> Result<(), String> {
        match file {
            ProfileFile::Server | ProfileFile::Servers => self.server.restore_profile(file),
            _ => self.store.restore_profile(file),
        }
    }

    /// A book on this computer (under its server id when linked), else one on
    /// the signed-in server.
    pub fn book(&self, id: &str) -> Option<Book> {
        match self.store.book(id) {
            Some(book) => self.store.display_book(book).map(Book::presented).map(|mut book| {
                // The server says which way its series read.
                self.server.with_catalog(|remote, _| {
                    let summary = remote.get(&book.id).map(|rb| &rb.summary);
                    if let Some(direction) = summary.and_then(|s| s["readingDirection"].as_str()) {
                        book.reading_direction = direction.into();
                    }
                });
                book
            }),
            None => self.server.remote_book(id).map(|rb| remote_as_book(id, &rb)),
        }
    }

    /// The books there are to list: every one but those kept private, while that's locked.
    pub fn all_books(&self) -> Vec<Book> {
        let hidden = self.server.locked_away();
        let mut books = self.every_book();
        books.retain(|book| !hidden.holds(book));
        books
    }

    /// The ids of the books kept private, while that's locked.
    pub(crate) fn hidden_ids(&self) -> std::collections::HashSet<String> {
        let hidden = self.server.locked_away();
        if hidden.is_empty() {
            return Default::default();
        }
        self.every_book().into_iter().filter(|book| hidden.holds(book)).map(|book| book.id).collect()
    }

    /// Local books, then the server's books that aren't on this computer.
    pub(crate) fn every_book(&self) -> Vec<Book> {
        let mut books: Vec<Book> = self.store.display_books().into_iter().map(Book::presented).collect();
        let local: std::collections::HashSet<String> =
            self.store.books().into_iter().map(|b| b.presented().id).collect();
        for (id, rb) in self.server.remote_books() {
            if !local.contains(&id) {
                books.push(remote_as_book(&id, &rb));
            }
        }
        self.join_series(&mut books);
        books
    }

    fn epub(&self, book: &Book) -> Result<Arc<Epub>, String> {
        let mut open = self.epubs.lock().map_err(|e| e.to_string())?;
        if let Some(e) = open.get(&book.id) {
            return Ok(e.clone());
        }
        let epub = Arc::new(Epub::open(&self.store.readable(book)?)?);
        if open.len() > 8 {
            open.clear();
        }
        open.insert(book.id.clone(), epub.clone());
        Ok(epub)
    }

    /// Forgets what was read of a book, whose file changed while it stays the same book.
    pub(crate) fn close_book(&self, book: &Book) {
        for id in [Some(&book.id), book.server_id.as_ref()].into_iter().flatten() {
            self.epubs.lock().unwrap_or_else(|e| e.into_inner()).remove(id);
            self.comics.lock().unwrap_or_else(|e| e.into_inner()).remove(id);
        }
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
        if (req.method, req.path) != ("GET", "/api/me/private") {
            self.server.keep_unlocked();
        }
        match (req.method, s.as_slice()) {
            // A catalog's comic read without downloading it isn't a book of the library (B13.4).
            (_, ["api", "books", id, rest @ ..]) if is_stream(id) => {
                let width = q.get("w").and_then(|w| w.parse().ok()).unwrap_or_default();
                self.opds.read_stream(&self.store, req, id, rest, width)
            }
            ("GET", ["api", "local", "comics", id, "geometry"]) if is_stream(id) => {
                self.opds.read_stream(&self.store, req, id, &["geometry"], 0)
            }
            ("GET", ["api", "local", "comics", id, "view"]) if is_stream(id) => self.comic_view(id, None),
            ("PUT", ["api", "local", "comics", id, "view"]) if is_stream(id) => self.comic_view(id, Some(req.body)),
            ("POST", ["api", "local", "streams", id, "keep"]) => self.opds.keep_stream(&self.store, id),
            ("GET", ["api", "setup"]) => Response::json(&json!({"needsSetup": false})),
            ("GET", ["api", "info"]) => Response::json(&json!({"name": "Monterrey Desktop", "desktop": true})),
            ("GET", ["api", "me"]) => Response::json(&json!({"user": local_user()})),
            ("GET", ["api", "me", "private"]) => self.private_state(),
            ("PUT" | "PATCH", ["api", "me", "private"]) => self.change_private(req.method, "", &body()),
            ("POST", ["api", "me", "private", "lock"]) => self.lock_private(),
            ("POST", ["api", "me", "private", what @ ("unlock" | "off")]) => {
                self.change_private("POST", &format!("/{what}"), &body())
            }
            ("GET", ["api", "me", "settings"]) => self.get_settings(),
            ("PUT", ["api", "me", "settings"]) => self.put_settings(body()),
            ("POST", ["api", "me", "reading-speed"]) => self.reading_speed(body()),
            ("GET", ["api", "me", "items"]) => self.user_items(q.get("kind").map_or("", String::as_str)),
            ("PUT", ["api", "me", "items", kind, id]) => self.put_user_item(kind, id, &body()),
            ("GET", ["api", "me", "history"]) => self.history(q.get("of").is_some_and(|of| of == "all")),
            ("GET", ["api", "me", "stats"]) => self.stats(q.get("year").map_or("", String::as_str)),
            ("GET", ["api", "collections"]) => self.collections(q.get("folder").map_or("", String::as_str)),
            ("PATCH", ["api", "collections", name]) => match body()["name"].as_str() {
                Some(to) => self.change_collection(name, Some(to)),
                None => Response::error(400, "a collection needs a name"),
            },
            ("DELETE", ["api", "collections", name]) => self.change_collection(name, None),
            ("GET", ["api", "home"]) => self.home(&q),
            ("GET", ["api", "home", "shelves"]) => self.home_shelves(),
            ("GET", ["api", "browse", role]) => self.browse(role, req.query),
            ("GET", ["api", "series"]) => self.list_series(req.query),
            ("GET", ["api", "series", id]) => self.series_detail(id),
            ("PUT", ["api", "series", id, "state"]) => self.set_series_state(id, &body()),
            ("GET", ["api", "lists"]) => self.reading_lists(),
            ("POST", ["api", "lists"]) => self.create_list(&body()),
            ("POST", ["api", "lists", "import"]) => {
                self.import_list(q.get("filename").map_or("", String::as_str), req.body)
            }
            ("GET", ["api", "lists", id]) => self.show_list(id),
            ("PATCH", ["api", "lists", id]) => self.update_list(id, &body()),
            ("DELETE", ["api", "lists", id]) => self.delete_list(id),
            ("GET", ["api", "books"]) => self.list_books(req.query),
            ("GET", ["api", "books", "decades"]) => self.decades(req.query),
            ("GET", ["api", "books", id]) => self.with_book(id, |b| self.detail(b)),
            ("GET", ["api", "local", "kavita-place", id]) => {
                self.with_book(id, |b| self.opds.kavita_place(&self.store, b))
            }
            ("POST", ["api", "local", "kavita-place", id]) if is_stream(id) => {
                self.opds.send_kavita_place(&self.store, id, None)
            }
            ("POST", ["api", "local", "kavita-place", id]) => {
                self.with_book(id, |b| self.opds.send_kavita_place(&self.store, &b.id, Some(b)))
            }
            ("GET", ["api", "books", id, "next"]) => self.next_book(id, req.query),
            ("GET", ["api", "books", id, "diary"]) => self.with_book(id, |b| self.diary(b)),
            ("PUT", ["api", "books", id, "review"]) => self.with_book(id, |b| self.put_review(b, &body())),
            ("PUT", ["api", "books", id, "readings", reading]) => {
                self.with_book(id, |b| self.put_reading(b, reading, &body()))
            }
            ("PUT", ["api", "books", id, "sessions", session]) => {
                self.with_book(id, |b| self.put_session(b, session, &body()))
            }
            ("PUT", ["api", "books", id, "state"]) => self.with_book(id, |b| self.set_state(b, body())),
            ("GET", ["api", "books", id, "progress"]) => self.with_book(id, |b| self.get_progress(b)),
            ("PUT", ["api", "books", id, "progress"]) => self.with_book(id, |b| self.set_progress(b, body())),
            // The server matches its own books; a KOReader sync server chosen here, the rest.
            ("GET", ["api", "books", id, "koreader"]) if self.server.on_server(id) => self.proxy(req.path, req.query),
            (method @ ("GET" | "POST"), ["api", "books", id, "koreader"]) => self.with_book(id, |b| {
                let epub = if b.kind == Kind::Epub { self.epub(b).ok() } else { None };
                if b.kind == Kind::Epub && epub.is_none() {
                    return Response::error(422, "This book can't be read.").no_store();
                }
                if method == "POST" {
                    self.koreader.send_place(&self.store, b, epub.as_deref())
                } else {
                    self.koreader.place(&self.store, b, epub.as_deref())
                }
            }),
            // Sent by the server, from its own copy (B12.3).
            (method @ ("GET" | "PUT"), ["api", "me", "kindle"]) => {
                let sent = (method == "PUT").then(&body);
                self.server_call(method, req.path, sent.as_ref())
            }
            ("POST", ["api", "books", id, "kindle"]) if self.server.on_server(id) => {
                self.server_call("POST", req.path, None)
            }
            // Finished volumes go to AniList from the server, once they've synced there (B12.8).
            ("GET", ["api", "me", "tracker"]) => self.server_call("GET", req.path, None),
            ("GET", ["api", "me", "tracker", "search"]) => {
                self.server_call("GET", &format!("{}?{}", req.path, req.query), None)
            }
            (method @ ("PUT" | "DELETE"), ["api", "series", _, "tracker"]) => {
                let sent = (method == "PUT").then(&body);
                self.server_call(method, req.path, sent.as_ref())
            }
            ("GET", ["api", "local", "speech"]) => self.speech.voices(),
            ("POST", ["api", "local", "speech"]) => self.speech.speak(&body()),
            ("DELETE", ["api", "local", "speech"]) => {
                self.speech.stop();
                Response::no_content()
            }
            ("GET", ["api", "local", "koreader"]) => self.koreader.account(&self.store),
            ("PUT", ["api", "local", "koreader"]) => self.koreader.sign_in(&self.store, &body()),
            ("DELETE", ["api", "local", "koreader"]) => self.koreader.sign_out(&self.store),
            ("GET", ["api", "books", id, "marks"]) => {
                self.with_book(id, |b| self.kept_notes(b, |store| store.marks(&b.id)))
            }
            ("PUT", ["api", "books", id, "marks", mark]) => self.with_book(id, |b| {
                if req.body.len() > 96 * 1024 {
                    return Response::error(413, "This mark is too large");
                }
                self.put_mark(b, mark, &body())
            }),
            ("GET", ["api", "books", id, "highlights"]) => {
                self.with_book(id, |b| self.kept_notes(b, |store| store.highlights(&b.id)))
            }
            ("GET", ["api", "notes"]) => self.all_notes(),
            ("PUT", ["api", "books", id, "highlights", hid]) => {
                self.with_book(id, |b| self.put_highlight(b, hid, &body()))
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
                self.with_book(id, |b| self.publication(b, &rest.join("/"), range))
            }
            ("GET", ["api", "dictionaries"]) => {
                Response::json(&json!({"dictionaries": self.dictionaries.list()})).no_store()
            }
            ("GET", ["api", "dictionaries", "lookup"]) => match q.get("term").map(|term| term.trim()) {
                Some(term) if !term.is_empty() && term.chars().count() <= 60 => {
                    Response::json(&json!({"results": self.dictionaries.lookup(term)})).no_store()
                }
                _ => Response::error(400, "Choose a word or short phrase to look up."),
            },
            ("DELETE", ["api", "local", "dictionaries", id]) => match self.dictionaries.remove(id) {
                Ok(true) => Response::no_content(),
                Ok(false) => Response::error(404, "That dictionary is gone already."),
                Err(_) => Response::error(507, "Could not remove that dictionary."),
            },
            ("GET", ["api", "words"]) => match self.store.quotes.list_words(&self.all_books()) {
                Ok(words) => Response::json(&json!({"words": words})).no_store(),
                Err(error) => Response::error(507, &error).no_store(),
            },
            ("PUT", ["api", "books", id, "words", word]) => self.with_book(id, |b| {
                let Some((value, updated_at)) = Word::from_request(word, &body()) else {
                    return Response::error(400, "A kept word needs its text, of at most 60 characters.");
                };
                match self.store.quotes.save_word(b, word, &value, updated_at) {
                    Ok(()) => {
                        Response::json(&json!({"bookId": b.id, "id": word, "updatedAt": updated_at, "value": value}))
                    }
                    Err(error) => Response::error(507, &error),
                }
            }),
            ("GET", ["api", "local"]) => self.local_info(),
            ("GET", ["api", "local", "storage"]) => self.storage(),
            ("DELETE", ["api", "local", "storage", id]) => self.clear_storage(id),
            ("GET", ["api", "local", "news"]) => self.news(),
            ("POST", ["api", "local", "news"]) => self.subscribe(&body()),
            ("PUT", ["api", "local", "news", id]) => self.change_subscription(id, &body()),
            ("DELETE", ["api", "local", "news", id]) => self.unsubscribe(id),
            ("POST", ["api", "local", "news", id, "now"]) => self.news_now(id),
            ("GET", ["api", "local", "updates"]) => self.updates(),
            ("PUT", ["api", "local", "updates"]) => self.change_updates(&body()),
            ("POST", ["api", "local", "updates", "now"]) => self.updates_now(),
            ("GET", ["api", "local", "copies"]) => self.copies_state(),
            ("POST", ["api", "local", "copies"]) => self.start_copies(&body()),
            ("POST", ["api", "local", "copies", "preview"]) => self.preview_copies(&body()),
            ("POST", ["api", "local", "copies", "stop"]) => self.stop_copies(),
            ("GET", ["api", "local", "text"]) => self.text_state(),
            ("POST", ["api", "local", "text"]) => self.start_text(),
            ("GET", ["api", "local", "text", "search"]) => self.search_text(req.query),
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
            ("GET", ["api", "local", "catalogs"]) => self.opds.listing(&self.store, self.server.account().as_ref()),
            ("POST", ["api", "local", "catalogs"]) => self.opds.add(&self.store, body()),
            ("DELETE", ["api", "local", "catalogs", id]) => {
                self.opds.remove(&self.store, id, self.server.account().as_ref())
            }
            ("POST", ["api", "local", "catalogs", id, "sign-in"]) => self.opds.sign_in(&self.store, id, body()),
            ("POST", ["api", "local", "catalogs", id, "address"]) => self.opds.move_to(&self.store, id, body()),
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
            ("POST", ["api", "local", "catalogs", id, "stream"]) => self.opds.stream(&self.store, id, body()),
            ("GET", ["api", "local", "manga"]) => self.manga.listing(&self.store),
            ("GET", ["api", "local", "manga", "cover", id]) => match id.parse::<u32>() {
                Ok(id) if id != 0 => self.manga.cover(&self.store.cache, id),
                _ => Response::error(404, "Cover not found.").no_store(),
            },
            ("POST", ["api", "local", "manga", "country"]) => self.manga.set_country(&self.store, body()),
            ("POST", ["api", "local", "manga", "follow"]) => self.manga.follow(&self.store, body()),
            ("GET", ["api", "local", "comics"]) => self.free_comics.listing(&self.store),
            ("GET", ["api", "local", "comics", "cover", id]) => self.free_comics.cover(&self.store, id),
            ("POST", ["api", "local", "comics", "follow"]) => self.free_comics.follow(&self.store, &body()),
            ("POST", ["api", "local", "comics", "download"]) => self.free_comics.download(&self.store, &body()),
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
            ("GET", ["api", "local", "comics", id, "view"]) => self.with_book(id, |b| self.book_view(b, None)),
            ("PUT", ["api", "local", "comics", id, "view"]) => {
                self.with_book(id, |b| self.book_view(b, Some(req.body)))
            }
            ("POST", ["api", "local", "folders"]) => self.add_folder(body()),
            ("PUT", ["api", "local", "folders", "kind"]) => self.set_folder_kind(&body()),
            ("DELETE", ["api", "local", "folders"]) => self.delete_folder(&q),
            ("GET", ["api", "local", "server"]) => self.server_status(),
            ("GET", ["api", "local", "server", "discover"]) => self.discover(),
            ("POST", ["api", "local", "server", "sign-in"]) => self.sign_in(body()),
            ("POST", ["api", "local", "server", "sign-in-options"]) => self.sign_in_options(body()),
            ("DELETE", ["api", "local", "server", "browser-sign-in"]) => self.stop_browser_sign_in(),
            ("POST", ["api", "local", "server", "join"]) => self.join(body()),
            ("POST", ["api", "local", "server", "sign-out"]) => self.sign_out(),
            ("POST", ["api", "local", "server", "switch"]) => self.switch_server(body()),
            ("POST", ["api", "local", "server", "sync"]) => self.sync_request(),
            ("POST", ["api", "local", "server", "password"]) => self.change_password(body()),
            ("PUT", ["api", "local", "server", "addresses"]) => self.set_addresses(body()),
            ("GET", ["api", "local", "server", "devices"]) => self.devices(),
            ("PATCH", ["api", "local", "server", "devices", id]) => self.rename_device(id, body()),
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
            ("GET", ["api", "local", "books", id, "file"]) => self.file_details(id),
            (method @ ("POST" | "DELETE"), ["api", "local", "books", id, "file"]) => {
                self.change_file(id, method == "POST")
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
            "pageCount": b.page_count, "readingDirection": b.reading_direction, "libraryId": b.library_id,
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
        if !b.series_id.is_empty() {
            out["seriesId"] = json!(b.series_id);
        }
        for (key, number) in [("volume", b.volume), ("chapter", b.chapter)] {
            if let Some(number) = number {
                out[key] = json!(number);
            }
        }
        if b.special {
            out["special"] = json!(true);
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

    /// The library folder with this id, or none for "".
    pub(crate) fn folder_scope(&self, id: &str) -> Result<Option<PathBuf>, Response> {
        if id.is_empty() {
            return Ok(None);
        }
        self.store
            .folders()
            .into_iter()
            .find(|path| folder_id(path) == id)
            .map(Some)
            .ok_or_else(|| Response::error(404, "This folder is no longer in the library.").no_store())
    }

    /// The books a view of the library lists: another copy of an issue isn't one (B9.4).
    pub(crate) fn books_listed(&self, scope: Option<&Scope>) -> Vec<Book> {
        let mut books = self.books_in_view(scope);
        let downloads = self.server.downloads_canonical();
        comic_dates::hide_copies(
            &mut books,
            |b| !b.remote && b.folder.is_some() && !self.server.is_download(b, &downloads),
            |b| {
                let state = self.store.state(&b.id);
                state.last_opened_at.is_some() || state.progress.is_some()
            },
        );
        books
    }

    fn books_in_view(&self, scope: Option<&Scope>) -> Vec<Book> {
        match scope {
            Some(Scope::Filter { filters, within }) => {
                let books = self.books_in_view(within.as_deref());
                self.filtered(filters, &books).into_iter().map(|(book, _)| book).collect()
            }
            Some(Scope::Folder(path)) => {
                self.all_books().into_iter().filter(|book| !book.remote && book.path.starts_with(path)).collect()
            }
            None => self.all_books(),
        }
    }

    fn home(&self, q: &HashMap<String, String>) -> Response {
        let folder_id = q.get("folder").map_or("", String::as_str);
        let folder = match self.view_scope(folder_id) {
            Ok(folder) => folder,
            Err(error) => return error,
        };
        let books = self.books_listed(folder.as_ref());
        let mut counts = json!({"reading": 0, "want": 0, "finished": 0, "stopped": 0});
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
                && !matches!(st.status.as_str(), "finished" | "stopped")
                && b.reading_unavailable().is_none()
                && current.as_ref().is_none_or(|(_, _, old)| at > *old)
                && (folder.is_none()
                    || (!b.pdf_pending() && (b.pdf_error.is_none() || b.pdf_locked()) && b.source_available()))
            {
                current = Some((b, st, at));
            }
        }
        let folder_id = crate::util::encode_query(folder_id);
        let shelf = self.list_books(&format!("sort=recent&limit=24&folder={folder_id}"));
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

    /// The collections with books in a folder or saved filter, or in the whole library for "".
    pub(crate) fn collections(&self, folder: &str) -> Response {
        let scope = match self.view_scope(folder) {
            Ok(scope) => scope,
            Err(error) => return error,
        };
        let ids = scope.map(|scope| {
            self.books_in_view(Some(&scope)).into_iter().map(|book| book.id).collect::<std::collections::HashSet<_>>()
        });
        let hidden = self.hidden_ids();
        let list: Vec<Value> = self
            .store
            .collections()
            .iter()
            .filter_map(|(name, books)| {
                let shown = |id: &&String| !hidden.contains(*id) && ids.as_ref().is_none_or(|ids| ids.contains(*id));
                let count = books.keys().filter(shown).count();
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
        let mut placed = b.clone();
        if let Some(listed) = self.listed(&b.id) {
            (placed.series_id, placed.library_id) = (listed.series_id, listed.library_id);
            (placed.series, placed.series_index) = (listed.series, listed.series_index);
            (placed.volume, placed.chapter, placed.special) = (listed.volume, listed.chapter, listed.special);
        }
        let mut d = self.summarize(&placed, &st);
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
            "identifiers": b.identifiers, "wordCount": b.word_count, "credits": b.credits,
            "contents": contents(b, &st),
            "minutesLeft": minutes_left(b, &st, self.store.reading_speed()),
            "wordsPerMinute": self.store.reading_speed(),
            "highlights": highlights,
            "file": {
                "name": b.path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
                "size": b.size, "library": library, "path": b.path,
                "source": (!b.remote && crate::convert::group(&b.path).is_some())
                    .then(|| b.path.file_name().map(|n| n.to_string_lossy().into_owned())),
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
            "kavita": self.opds.kavita_of(&self.store, &b.id),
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

    pub(crate) fn set_state(&self, b: &Book, body: Value) -> Response {
        let status = match body.get("status") {
            None | Some(Value::Null) => None,
            Some(Value::String(s)) if ["", "reading", "want", "finished", "stopped"].contains(&s.as_str()) => {
                Some(s.as_str())
            }
            _ => return Response::error(400, "status must be reading, want, finished, stopped or empty"),
        };
        let opened = body["opened"].as_bool().unwrap_or(false);
        let at = body["updatedAt"].as_i64().filter(|t| *t > 0).unwrap_or_else(now_ms);
        let st = match self.store.set_status(&b.id, status, opened, at, !self.server.syncs(&b.id)) {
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
            // The server dates its own books' readings, and they come with its changes.
            !self.server.syncs(&b.id),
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

    /// A book's highlights or marks (B4.2), as the server lists them.
    fn kept_notes(&self, b: &Book, list: impl Fn(&Store) -> Vec<SyncItem>) -> Response {
        match self.adopt_notes(std::slice::from_ref(b)) {
            Ok(()) => Response::json(&json!(list(&self.store))).no_store(),
            Err(error) => Response::error(507, &error).no_store(),
        }
    }

    /// Files the quotes and notes of earlier versions, and sends those the server's books have.
    pub(crate) fn adopt_notes(&self, books: &[Book]) -> Result<(), String> {
        let adopted = self.store.adopt_notes(books)?;
        self.server.enqueue_all(
            adopted.into_iter().map(|i| Change::new(&i.kind, &i.book_id, &i.id, i.updated_at, i.value)).collect(),
        )
    }

    /// Highlights and page notes from every book (B7.1), as the server lists them, and
    /// whether each book's sync.
    fn all_notes(&self) -> Response {
        match self.notes_of_all() {
            Ok(books) => Response::json(&json!({"books": books})).no_store(),
            Err(error) => Response::error(507, &error).no_store(),
        }
    }

    pub(crate) fn notes_of_all(&self) -> Result<Vec<Value>, String> {
        let books = self.all_books();
        if !self.store.profile().only_read() {
            self.adopt_notes(&books)?;
        }
        let live = |items: BTreeMap<String, SyncItem>, page_notes: bool| -> Vec<SyncItem> {
            let mut items: Vec<_> = items
                .into_values()
                .filter(|i| i.value["deleted"] != true && (!page_notes || i.value["kind"] == "pageNote"))
                .collect();
            items.sort_by_key(|i| i.seq);
            items
        };
        let mut found: Vec<(String, Value)> = Vec::new();
        for book in &books {
            let st = self.store.state(&book.id);
            let (highlights, marks) = (live(st.highlights.clone(), false), live(st.marks.clone(), true));
            if highlights.is_empty() && marks.is_empty() {
                continue;
            }
            // A book on the server only has its chapters in the last detail fetched.
            let detail = book.remote.then(|| self.server.remote_book(&book.id)).flatten().and_then(|rb| rb.detail);
            let contents = match &detail {
                Some(detail) => detail["contents"].clone(),
                None => json!(contents(book, &st)),
            };
            let labels = detail.map(|detail| detail["pageLabels"].clone()).filter(Value::is_array);
            found.push((
                book.sort_title.clone(),
                json!({
                    "id": book.id, "title": book.title, "authors": book.authors, "format": book.kind.format(),
                    "pageCount": book.page_count, "contents": contents, "pageLabels": labels.unwrap_or(json!([])),
                    "highlights": highlights, "marks": marks, "synced": self.server.on_server(&book.id),
                }),
            ));
        }
        found.sort_by(|a, b| a.0.cmp(&b.0));
        Ok(found.into_iter().map(|(_, book)| book).collect())
    }

    fn put_mark(&self, b: &Book, id: &str, body: &Value) -> Response {
        if !valid_item_id(id) {
            return Response::error(400, "a valid mark id is required");
        }
        let kind = body["kind"].as_str().unwrap_or("");
        if !matches!(kind, "bookmark" | "pageNote") {
            return Response::error(400, "kind must be bookmark or pageNote");
        }
        let deleted = body["deleted"].as_bool().unwrap_or(false);
        let mut value = json!({"kind": kind, "deleted": deleted});
        if !deleted {
            let locator = &body["locator"];
            let text = |key: &str| locator[key].as_str().is_some_and(|text| !text.trim().is_empty());
            // A page of a PDF or comic has to be one of its pages, when they're counted.
            let place = locator["locations"].is_object()
                && (b.kind == Kind::Epub
                    || locator["locations"]["position"].as_u64().is_some_and(|page| {
                        let last = if b.page_count > 0 { b.page_count as u64 } else { u64::from(u32::MAX) };
                        (1..=last).contains(&page)
                    }));
            let note = body["note"].as_str().unwrap_or("");
            let created = body["createdAt"].as_i64().unwrap_or(0);
            if !text("href") || !text("type") || !place || note.len() > 16000 || created < 0 {
                return Response::error(400, "A mark needs a valid reading position");
            }
            if kind == "pageNote" && note.trim().is_empty() {
                return Response::error(400, "Write a non-empty note of up to 16,000 bytes.");
            }
            value["locator"] = locator.clone();
            value["note"] = json!(note.trim());
            value["createdAt"] = json!(created);
            if kind == "pageNote" {
                let old = self.store.marks(&b.id).into_iter().find(|m| m.id == id).map(|m| m.value).unwrap_or_default();
                value["tags"] = match tags(body, &old) {
                    Ok(tags) => tags,
                    Err(message) => return Response::error(400, message),
                };
            }
        }
        let at = body["updatedAt"].as_i64().unwrap_or_else(now_ms);
        let item = match self.store.put_mark(&b.id, id, at, value) {
            Ok(item) => item,
            Err(error) => return Response::error(507, &error),
        };
        if item.updated_at == at
            && let Err(error) = self.server.enqueue(Change::new("mark", &b.id, id, at, item.value.clone()))
        {
            return Response::error(507, &error);
        }
        Response::json(&json!(item))
    }

    fn put_highlight(&self, b: &Book, id: &str, body: &Value) -> Response {
        if !matches!(b.kind, Kind::Epub | Kind::Pdf) || !valid_item_id(id) {
            return Response::error(400, "a valid highlight id in an EPUB or PDF is required");
        }
        let deleted = body["deleted"].as_bool().unwrap_or(false);
        let mut value = json!({"deleted": deleted});
        if !deleted {
            let color = body["color"].as_str().filter(|c| !c.is_empty()).unwrap_or("paper");
            if !HIGHLIGHT_COLORS.contains(&color) {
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
            let old =
                self.store.highlights(&b.id).into_iter().find(|h| h.id == id).map(|h| h.value).unwrap_or_default();
            // The server is always told, as leaving one out means keeping it.
            value["style"] = match body["style"].as_str().or(old["style"].as_str()).unwrap_or("highlight") {
                style @ ("highlight" | "underline") => json!(style),
                _ => return Response::error(400, "style must be highlight or underline"),
            };
            value["tags"] = match tags(body, &old) {
                Ok(tags) => tags,
                Err(message) => return Response::error(400, message),
            };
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

    fn book_view(&self, book: &Book, body: Option<&[u8]>) -> Response {
        if !book.kind.is_comic() {
            return Response::error(404, "No comic view settings for this title.").no_store();
        }
        self.comic_view(&book.id, body)
    }

    fn comic_view(&self, id: &str, body: Option<&[u8]>) -> Response {
        if let Some(body) = body {
            let Some(view) = (body.len() <= 2048)
                .then(|| serde_json::from_slice::<ComicView>(body).ok())
                .flatten()
                .filter(ComicView::valid)
            else {
                return Response::error(400, "Choose valid comic view settings.").no_store();
            };
            return match self.store.save_comic_view(id, view) {
                Ok(()) => Response::no_content(),
                Err(error) => Response::error(507, &error).no_store(),
            };
        }
        Response::json(&json!(self.store.state(id).comic_view)).no_store()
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

    fn publication(&self, b: &Book, path: &str, range: Option<&str>) -> Response {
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
            // A player asks for a file piece by piece, and again for what it wasn't given.
            href if range.is_some() && ["audio/", "video/"].iter().any(|kind| mime_for(href).starts_with(kind)) => {
                match epub.read_part(href, range.and_then(Part::parse).unwrap_or(Part::From(0, None))) {
                    Ok(None) => Response::error(404, "no such resource"),
                    Ok(Some((_, size, body))) if body.is_empty() => {
                        Response::error(416, "There is no such part of this file.")
                            .with_header("Content-Range", format!("bytes */{size}"))
                    }
                    Ok(Some((start, size, body))) => {
                        let end = start + body.len() as u64 - 1;
                        let mut response = Response::bytes(mime_for(href), body)
                            .with_header("Accept-Ranges", "bytes")
                            .with_header("Content-Range", format!("bytes {start}-{end}/{size}"));
                        response.status = 206;
                        response
                    }
                    Err(error) => Response::error(422, &error),
                }
            }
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
                    "id": folder_id(path), "path": path, "name": name, "kind": folder.kind, "books": folder.books,
                    "available": folder.unavailable.is_none(), "unavailableReason": folder.unavailable,
                })
            })
            .collect();
        Response::json(&json!({"folders": folders, "openedFiles": opened, "books": books})).no_store()
    }

    /// What a folder holds, which decides how its files group into series (B10.1).
    fn set_folder_kind(&self, body: &Value) -> Response {
        let kind = body["kind"].as_str().unwrap_or("");
        if !matches!(kind, "" | "books" | "comics" | "manga") {
            return Response::error(400, "kind must be books, comics or manga");
        }
        match self.folder_scope(body["id"].as_str().unwrap_or("")) {
            Ok(Some(folder)) => match self.store.set_folder_kind(&folder, kind) {
                Ok(()) => self.local_info(),
                Err(error) => Response::error(507, &error),
            },
            Ok(None) => Response::error(400, "A library folder is required."),
            Err(error) => error,
        }
    }

    fn delete_folder(&self, q: &HashMap<String, String>) -> Response {
        let folder = match self.folder_scope(q.get("folder").map_or("", String::as_str)) {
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
        let folders = match self.folder_scope(q.get("folder").map_or("", String::as_str)) {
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

/// An id a client gave a highlight or a mark, as the server checks it.
fn valid_item_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 80 && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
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

pub(crate) fn progress_json(p: Option<&Progress>) -> Value {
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

pub(crate) fn tail(s: &str, n: usize) -> &str {
    let count = s.chars().count();
    if count <= n { s } else { &s[s.char_indices().nth(count - n).map_or(0, |(i, _)| i)..] }
}

pub(crate) fn head(s: &str, n: usize) -> &str {
    s.char_indices().nth(n).map_or(s, |(i, _)| &s[..i])
}

// --- contents, as server/internal/httpapi/books.go ------------------------------------

pub(crate) fn strip_fragment(href: &str) -> String {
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
