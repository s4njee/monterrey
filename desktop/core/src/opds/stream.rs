//! Reading a catalog's comic without downloading it (B13.4), a page at a time (OPDS-PSE).
//!
//! A streamed comic answers the reader as a book does, under an id of its own, but isn't in
//! the library: it has no marks, statistics or sync. Its place and view are kept here, and
//! **Download to keep** hands them to the downloaded book.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use url::Url;

use super::{Failure, Format, Opds, Pages, SavedCatalog, fetch, hex};
use crate::api::{Request, Response, progress_json};
use crate::images::{self, PAGE_WIDTH_STEP};
use crate::store::{Progress, Store};
use crate::util::{mime_for, now_ms};

const PREFIX: &str = "stream-";
/// Comics whose place is remembered; the ones opened longest ago go first.
const MAX_STREAMS: usize = 200;
const PAGE_LIMIT: u64 = 64 << 20;
const MAX_PAGES: u64 = 10_000;
const FOLDER: &str = "opds-stream";

/// Width and height by page, from 0.
pub(super) type Sizes = HashMap<u64, (u32, u32)>;

/// A comic opened from a catalog. Its links have a stand-in for the catalog's key.
#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Stream {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub catalog: String,
    pub title: String,
    #[serde(default)]
    pub authors: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cover: Option<String>,
    pub pages: Pages,
    /// The file **Download to keep** gets.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub format: Option<Format>,
    /// The catalog's page it was opened from.
    #[serde(default)]
    pub back: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub progress: Option<Progress>,
    #[serde(default)]
    pub opened_at: i64,
}

impl Stream {
    /// The page to open at (from 0) when it was started on the catalog's server.
    fn elsewhere(&self) -> Option<u64> {
        let read = self.pages.last_read.filter(|&n| n > 0 && n < self.pages.count)?;
        // Kavita counts pages read; others say which page, from 1.
        Some(if self.pages.href.contains("chapterId=") { read } else { read - 1 })
    }

    fn progress(&self) -> Option<Progress> {
        self.progress.clone().or_else(|| {
            let at = self.elsewhere()?;
            let total = (at + 1) as f64 / self.pages.count as f64;
            Some(Progress {
                locator: json!({
                    "href": page_name(at), "type": "image/png",
                    "locations": { "position": at + 1, "progression": 0, "totalProgression": total },
                }),
                total_progression: total,
                progress_updated_at: 1,
                device_name: String::new(),
            })
        })
    }

    /// The page being read, from 0.
    pub(super) fn place(&self) -> Option<usize> {
        let position = self.progress()?.locator["locations"]["position"].as_u64()?;
        Some(position.clamp(1, self.pages.count) as usize - 1)
    }
}

fn page_name(n: u64) -> String {
    format!("page-{}", n + 1)
}

/// The address of page `n`, counted from 0 as OPDS-PSE does.
fn page_url(template: &str, n: u64) -> Option<Url> {
    if !template.contains("{pageNumber}") {
        return None;
    }
    let mut url = Url::parse(&template.replace("{pageNumber}", &n.to_string()).replace("{maxWidth}", "2400")).ok()?;
    // Kavita moves the reader's place with every page it sends, also the ones fetched ahead.
    if url.query_pairs().any(|(name, _)| name == "chapterId") {
        url.query_pairs_mut().append_pair("saveProgress", "false");
    }
    Some(url)
}

pub(crate) fn is_stream(id: &str) -> bool {
    id.starts_with(PREFIX)
}

fn cache_key(id: &str, n: u64) -> u64 {
    u64::from_be_bytes(Sha256::digest(format!("{id}\n{n}"))[..8].try_into().unwrap_or_default())
}

impl Opds {
    /// Opens a comic from a catalog's page for reading: returns the id to read it under.
    pub(crate) fn stream(&self, store: &Store, id: &str, body: Value) -> Response {
        if let Err(response) = Self::catalog(store, id) {
            return response;
        }
        let invalid = || Response::error(400, "This comic can't be read without downloading it.").no_store();
        let Ok(mut stream) = serde_json::from_value::<Stream>(body) else { return invalid() };
        let page = page_url(&stream.pages.href, 0);
        if !page.is_some_and(|url| matches!(url.scheme(), "http" | "https"))
            || !(1..=MAX_PAGES).contains(&stream.pages.count)
        {
            return invalid();
        }
        if !stream.back.starts_with("/catalogs") {
            stream.back = format!("/catalogs?catalog={id}");
        }
        stream.id = format!("{PREFIX}{}", hex(&Sha256::digest(format!("{id}\n{}", stream.pages.href))[..10]));
        (stream.catalog, stream.opened_at, stream.progress) = (id.into(), now_ms(), None);
        let opened = stream.id.clone();
        let saved = store.update_streams(|list| {
            if let Some(at) = list.iter().position(|s| s.id == stream.id) {
                stream.progress = list.remove(at).progress;
            }
            list.push(stream);
            let extra = list.len().saturating_sub(MAX_STREAMS);
            list.drain(..extra);
        });
        match saved {
            Ok(()) => Response::json(&json!({ "id": opened })).no_store(),
            Err(error) => Response::error(507, &error).no_store(),
        }
    }

    /// Answers the reader's requests about a streamed comic, as for a book.
    pub(crate) fn read_stream(&self, store: &Store, req: &Request, id: &str, rest: &[&str], width: u32) -> Response {
        let Some(stream) = store.streams().into_iter().find(|s| s.id == id) else {
            return Response::error(404, "Open this comic again from its catalog.").no_store();
        };
        let catalog = match Self::catalog(store, &stream.catalog) {
            Ok(catalog) => catalog,
            Err(response) => return response,
        };
        let body = || serde_json::from_slice::<Value>(req.body).unwrap_or(Value::Null);
        match (req.method, rest) {
            ("GET", []) => Response::json(&detail(&stream, &catalog)).no_store(),
            ("GET", ["pages"]) => {
                let pages: Vec<Value> = (0..stream.pages.count)
                    .map(|n| {
                        json!({
                            "index": n, "href": page_name(n), "width": 0, "height": 0, "spread": false,
                            "url": format!("/api/books/{id}/pages/{n}"),
                        })
                    })
                    .collect();
                Response::json(&json!({ "readingDirection": "ltr", "pages": pages, "streamed": true })).no_store()
            }
            ("GET", ["pages", n]) => match n.parse::<u64>().ok().filter(|n| *n < stream.pages.count) {
                Some(n) => self.streamed_page(store, &stream, n, width),
                None => Response::error(404, "no such page"),
            },
            ("GET", ["geometry"]) => {
                let sizes = self.stream_sizes(store, &stream);
                Response::json(&json!({ "sizes": sizes, "pending": false })).no_store()
            }
            ("GET", ["cover"]) => match &stream.cover {
                Some(cover) => self.cover(store, &stream.catalog, cover),
                None => Response::error(404, "no cover"),
            },
            ("GET", ["progress"]) => Response::json(&progress_json(stream.progress().as_ref())).no_store(),
            ("PUT", ["progress"]) => save_progress(store, &stream, body()),
            ("GET", ["marks"]) => Response::json(&json!([])).no_store(),
            ("GET", ["next"]) => Response::json(&json!({ "next": null })).no_store(),
            // Not in the library: no shelf, statistics or reading speed.
            ("PUT", ["state"] | ["sessions", _]) => Response::no_content(),
            _ => Response::error(404, "Download this comic to use that.").no_store(),
        }
    }

    /// The sizes of the pages fetched so far; the feed doesn't tell them.
    fn stream_sizes(&self, store: &Store, stream: &Stream) -> Vec<Option<(u32, u32)>> {
        let mut sizes = self.sizes.lock().unwrap_or_else(|e| e.into_inner());
        let known = sizes.entry(stream.id.clone()).or_insert_with(|| {
            // Pages kept since the app last ran, which the window may not ask for again.
            let kept = |n| images::require_dimensions(&store.cache.web_cover(FOLDER, cache_key(&stream.id, n))?).ok();
            (0..stream.pages.count).filter_map(|n| Some((n, kept(n)?))).collect()
        });
        (0..stream.pages.count).map(|n| known.get(&n).copied()).collect()
    }

    fn streamed_page(&self, store: &Store, stream: &Stream, n: u64, width: u32) -> Response {
        let key = cache_key(&stream.id, n);
        // The reader asks for a page it is already fetching ahead: that one download serves both.
        let turn = self.streaming.lock().map(|mut m| m.entry(key).or_default().clone()).unwrap_or_default();
        let held = turn.lock().unwrap_or_else(|e| e.into_inner());
        let result = match store.cache.web_cover(FOLDER, key) {
            Some(bytes) => Ok(bytes),
            None => self.fetch_page(store, stream, n).inspect(|bytes| store.cache.put_web_cover(FOLDER, key, bytes)),
        };
        drop(held);
        if let Ok(mut waiting) = self.streaming.lock() {
            waiting.remove(&key);
        }
        let bytes = match result {
            Ok(bytes) => bytes,
            Err(response) => return response.no_store(),
        };
        let size = match images::require_dimensions(&bytes) {
            Ok(size) => size,
            Err(error) => return Response::error(422, &error).no_store(),
        };
        if let Some(sizes) = self.sizes.lock().ok().as_mut().and_then(|m| m.get_mut(&stream.id)) {
            sizes.insert(n, size);
        }
        let width = width.min(4096).div_ceil(PAGE_WIDTH_STEP) * PAGE_WIDTH_STEP;
        if width > 0
            && width < size.0
            && let Ok(Some(jpeg)) = images::resize_jpeg(&bytes, width)
        {
            return Response::bytes("image/jpeg", jpeg).cached("max-age=86400");
        }
        let mime = image::guess_format(&bytes).map_or("image/jpeg", |format| format.to_mime_type());
        Response::bytes(mime, bytes).cached("max-age=86400")
    }

    fn fetch_page(&self, store: &Store, stream: &Stream, n: u64) -> Result<Vec<u8>, Response> {
        let mut source = self.source(store, &stream.catalog)?;
        let url = page_url(&source.keys.show(&stream.pages.href), n)
            .ok_or_else(|| Response::error(400, "That page isn't a web address."))?;
        let mut bytes = Vec::new();
        self.asking(&mut source, |s| {
            bytes.clear();
            fetch(&url, s.auth.as_ref(), "image/avif;q=0, image/*", PAGE_LIMIT, &mut bytes)
        })
        .map_err(|failure| match failure {
            Failure::Status(404 | 410) => {
                Response::error(404, &format!("{} doesn't have page {}.", source.catalog.name, n + 1))
            }
            failure => failure.response(&source.catalog.name),
        })?;
        Ok(bytes)
    }

    /// Downloads a streamed comic into the library, with its place and view. Returns its id.
    pub(crate) fn keep_stream(&self, store: &Store, id: &str) -> Response {
        let Some(stream) = store.streams().into_iter().find(|s| s.id == id) else {
            return Response::error(404, "Open this comic again from its catalog.").no_store();
        };
        let Some(format) = &stream.format else {
            return Response::error(400, "The catalog doesn't offer this comic as a file.").no_store();
        };
        let response = self.read(
            store,
            &stream.catalog,
            json!({ "href": format.href, "kind": format.kind, "title": stream.title }),
        );
        if response.status != 200 {
            return response;
        }
        let kept = serde_json::from_slice::<Value>(&response.body).unwrap_or_default();
        let Some(book) = kept["id"].as_str().and_then(|id| store.book(id).map(|b| b.presented())) else {
            return response;
        };
        // Read again: pages may have been turned while it downloaded.
        let stream = store.streams().into_iter().find(|s| s.id == id).unwrap_or(stream);
        if let Some(at) = stream.place().filter(|_| book.kind.is_comic() || book.kind == crate::model::Kind::Pdf) {
            // A new PDF's pages are counted later, when its window has looked at it.
            let count = if book.pages.is_empty() { stream.pages.count as usize } else { book.pages.len() };
            let at = at.min(count - 1);
            let total = (at + 1) as f64 / count as f64;
            let locations = json!({ "position": at + 1, "progression": 0, "totalProgression": total });
            let locator = match book.pages.get(at).filter(|_| book.kind.is_comic()) {
                Some(page) => json!({ "href": page.name, "type": mime_for(&page.name), "locations": locations }),
                None => json!({ "href": "publication.pdf", "type": "application/pdf", "locations": locations }),
            };
            let progress = Progress {
                locator,
                total_progression: total,
                progress_updated_at: stream.progress.map_or_else(now_ms, |p| p.progress_updated_at),
                device_name: String::new(),
            };
            if let Err(error) = store.set_progress(&book.id, progress, true) {
                return Response::error(507, &error).no_store();
            }
        }
        if let Some(view) = store.state(id).comic_view
            && book.kind.is_comic()
            && store.state(&book.id).comic_view.is_none()
        {
            let _ = store.save_comic_view(&book.id, view);
        }
        response
    }
}

fn save_progress(store: &Store, stream: &Stream, body: Value) -> Response {
    let total = body["totalProgression"].as_f64().filter(|t| (0.0..=1.0).contains(t));
    let position = body["locator"]["locations"]["position"].as_u64();
    let (Some(total), true) = (total, position.is_some_and(|p| (1..=stream.pages.count).contains(&p))) else {
        return Response::error(400, "a valid Locator and totalProgression between 0 and 1 are required");
    };
    let new = Progress {
        locator: body["locator"].clone(),
        total_progression: total,
        progress_updated_at: body["updatedAt"].as_i64().filter(|t| *t > 0).unwrap_or_else(now_ms),
        device_name: String::new(),
    };
    let mut kept = None;
    let saved = store.update_streams(|list| {
        if let Some(s) = list.iter_mut().find(|s| s.id == stream.id) {
            if s.progress.as_ref().is_none_or(|old| old.progress_updated_at < new.progress_updated_at) {
                s.progress = Some(new);
            }
            kept = s.progress.clone();
        }
    });
    match saved {
        Ok(()) => Response::json(&progress_json(kept.as_ref())),
        Err(error) => Response::error(507, &error),
    }
}

fn detail(stream: &Stream, catalog: &SavedCatalog) -> Value {
    let cover = stream.cover.as_ref().map(|_| {
        let url = format!("/api/books/{}/cover", stream.id);
        json!({ "small": url, "medium": url })
    });
    json!({
        "id": stream.id, "format": "cbz", "title": stream.title, "authors": stream.authors,
        "pageCount": stream.pages.count, "readingDirection": "ltr", "cover": cover,
        "state": { "progression": stream.progress().map_or(0.0, |p| p.total_progression) },
        "minutesLeft": 0, "wordCount": 0, "highlights": 0, "contents": null,
        "file": { "name": "", "size": 0, "library": catalog.name },
        "desktop": { "local": false, "server": false, "downloaded": false, "serverName": "" },
        "stream": { "name": catalog.name, "back": stream.back, "canKeep": stream.format.is_some(),
            "kavita": super::kavita::is_kavita(&stream.pages.href) },
    })
}
