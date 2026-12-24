//! Your place in Kavita (B13.8): how far you've read a book that came from there, there and
//! here, and sending yours. Only when the reader asks: nothing syncs on its own.
//!
//! OPDS has no way to say it, so this uses Kavita's own API, with the key in the catalog's
//! address. Kavita keeps a place as the number of pages read. An EPUB's pages are the files
//! of its reading order, so a place inside one is its beginning.
use super::*;
use crate::api::strip_fragment;
use crate::model::{Book, Kind};
use crate::store::BookState;
use crate::util::mime_for;

/// Where a downloaded book came from.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub(crate) struct Origin {
    pub catalog: String,
    /// Its download link, with the catalog's key hidden.
    pub href: String,
}

/// The path of Kavita before `/api`, the key and the chapter in one of its catalog's links.
fn chapter_link(url: &Url) -> Option<(String, String, u64)> {
    let parts: Vec<&str> = url.path_segments()?.collect();
    let api = parts.windows(3).position(|w| w[0] == "api" && w[1] == "opds" && !w[2].is_empty())?;
    let chapter = parts[api + 3..]
        .windows(2)
        .find(|w| w[0] == "chapter")
        .map(|w| w[1].to_string())
        .or_else(|| url.query_pairs().find(|(k, _)| k == "chapterId").map(|(_, v)| v.into_owned()))?;
    let base = parts[..api].iter().map(|p| format!("/{p}")).collect();
    Some((base, parts[api + 2].into(), chapter.parse().ok()?))
}

/// One chapter of a Kavita, with a way in.
struct Chapter {
    api: String,
    token: String,
    id: u64,
    pages: u64,
    /// What Kavita wants back with a place.
    info: Value,
}

fn call(method: &str, address: &str, token: &str, body: Option<&Value>) -> Result<Value, Failure> {
    let sent = body.map(|b| b.to_string()).unwrap_or_default();
    let agent = agent(false);
    let bearer = format!("Bearer {token}");
    let answer = if method == "GET" {
        agent.get(address).header("Accept", "application/json").header("Authorization", &bearer).call()
    } else {
        let mut request = agent.post(address).header("Accept", "application/json");
        if !token.is_empty() {
            request = request.header("Authorization", &bearer);
        }
        request.header("Content-Type", "application/json").send(sent.as_bytes())
    };
    let mut answer = answer.map_err(|_| Failure::Offline)?;
    if !answer.status().is_success() {
        return Err(Failure::Status(answer.status().as_u16()));
    }
    let mut bytes = Vec::new();
    answer.body_mut().as_reader().take(1 << 20).read_to_end(&mut bytes).map_err(|_| Failure::Offline)?;
    Ok(serde_json::from_slice(&bytes).unwrap_or(Value::Null))
}

impl Chapter {
    fn open(source: &Source, href: &str) -> Result<Self, Failure> {
        let gone = || Failure::Invalid("This book's link isn't one Kavita has any more.".into());
        let url = source.linked(href).filter(|u| u.origin() == source.address.origin()).ok_or_else(gone)?;
        let (base, key, id) = chapter_link(&url).ok_or_else(gone)?;
        let api = format!("{}{base}/api", url.origin().ascii_serialization());
        let ask: String = url::form_urlencoded::Serializer::new(String::new())
            .append_pair("apiKey", &key)
            .append_pair("pluginName", "Cafe")
            .finish();
        let token = match call("POST", &format!("{api}/Plugin/authenticate?{ask}"), "", None) {
            Ok(user) => user["token"].as_str().filter(|t| !t.is_empty()).map(str::to_string),
            Err(Failure::Status(400 | 401 | 403)) => None,
            Err(failure) => return Err(failure),
        };
        let token = token.ok_or_else(|| {
            Failure::Invalid("Kavita didn't accept the key in this catalog's address. Change the address.".into())
        })?;
        let info = call("GET", &format!("{api}/Reader/chapter-info?chapterId={id}"), &token, None)?;
        let pages = info["pages"].as_u64().filter(|n| *n > 0).ok_or_else(gone)?;
        Ok(Self { api, token, id, pages, info })
    }

    /// Pages read, and when, as Kavita has it.
    fn place(&self) -> Result<Option<(u64, String)>, Failure> {
        let place = call("GET", &format!("{}/Reader/get-progress?chapterId={}", self.api, self.id), &self.token, None)?;
        let at = place["lastModifiedUtc"].as_str().unwrap_or_default();
        let at = at.get(..19).filter(|at| !at.starts_with("0001")).map(|at| format!("{at}Z")).unwrap_or_default();
        Ok(place["pageNum"].as_u64().filter(|n| *n > 0).map(|n| (n.min(self.pages), at)))
    }

    fn send(&self, read: u64) -> Result<(), Failure> {
        let body = json!({
            "libraryId": self.info["libraryId"], "seriesId": self.info["seriesId"], "volumeId": self.info["volumeId"],
            "chapterId": self.id, "pageNum": read,
        });
        call("POST", &format!("{}/Reader/progress", self.api), &self.token, Some(&body)).map(|_| ())
    }
}

/// How many parts a book has here, counted as Kavita does: `theirs` when it isn't known.
fn parts(book: &Book, theirs: u64) -> u64 {
    let count = if book.kind == Kind::Epub { book.spine.len() } else { book.pages.len() };
    if count == 0 { theirs } else { count as u64 }
}

/// The parts read before the reader's place, as Kavita counts them; all of them once finished.
fn read_here(book: &Book, state: &BookState, count: u64) -> Option<u64> {
    if state.status == "finished" {
        return Some(count);
    }
    let locator = &state.progress.as_ref()?.locator;
    if book.kind != Kind::Epub {
        let position = locator["locations"]["position"].as_u64()?.clamp(1, count);
        return Some(if position == count { count } else { position - 1 });
    }
    let href = strip_fragment(locator["href"].as_str()?);
    Some(book.spine.iter().position(|s| strip_fragment(&s.href) == href)? as u64)
}

/// The two may count pages a little differently.
fn scaled(read: u64, from: u64, to: u64) -> u64 {
    if read >= from { to } else { (read * to / from.max(1)).min(to - 1) }
}

/// The place here for Kavita's: `read` parts of `count`.
fn locator(book: &Book, read: u64, count: u64) -> (Value, f64) {
    let at = read.min(count - 1) as usize;
    if book.kind == Kind::Epub {
        let first: usize = book.spine[..at].iter().map(|s| s.positions).sum();
        let pages = book.page_count.max(1);
        let (position, progression, total) =
            if read >= count { (pages, 1.0, 1.0) } else { (first + 1, 0.0, first as f64 / pages as f64) };
        let locations = json!({ "position": position, "progression": progression, "totalProgression": total });
        return (
            json!({ "href": book.spine[at].href, "type": "application/xhtml+xml", "locations": locations }),
            total,
        );
    }
    let total = (at + 1) as f64 / count as f64;
    let locations = json!({ "position": at + 1, "progression": 0, "totalProgression": total });
    let locator = match book.pages.get(at).filter(|_| book.kind.is_comic()) {
        Some(page) => json!({ "href": page.name, "type": mime_for(&page.name), "locations": locations }),
        None => json!({ "href": "publication.pdf", "type": "application/pdf", "locations": locations }),
    };
    (locator, total)
}

fn show(read: u64, count: u64) -> Value {
    json!({ "part": (read + 1).min(count), "parts": count, "finished": read >= count })
}

impl Opds {
    /// The Kavita that a book came from, by the name of its catalog here.
    pub(crate) fn kavita_of(&self, store: &Store, book: &str) -> Option<String> {
        let origin = store.origin(book)?;
        chapter_link(&linked(&origin.href)?)?;
        Self::catalog(store, &origin.catalog).ok().map(|c| c.name)
    }

    /// Both places of a downloaded book, with Kavita's as one to take here.
    pub(crate) fn kavita_place(&self, store: &Store, book: &Book) -> Response {
        self.with_chapter(store, &book.id, |chapter| {
            let count = parts(book, chapter.pages);
            let theirs = chapter.place()?.map(|(read, at)| {
                let read = scaled(read, chapter.pages, count);
                let (locator, total) = locator(book, read, count);
                let mut place = show(read, count);
                place["at"] = json!(at);
                place["locator"] = locator;
                place["totalProgression"] = json!(total);
                place
            });
            let here = read_here(book, &store.state(&book.id), count).map(|read| show(read, count));
            Ok(json!({ "unit": if book.kind == Kind::Epub { "part" } else { "page" }, "theirs": theirs, "here": here }))
        })
    }

    /// Sends the reader's place in a downloaded book, or in a comic read without downloading.
    pub(crate) fn send_kavita_place(&self, store: &Store, id: &str, book: Option<&Book>) -> Response {
        let unread = || Failure::Invalid("You haven't started this here yet.".into());
        self.with_chapter(store, id, |chapter| {
            let (read, count) = match book {
                Some(book) => {
                    let count = parts(book, chapter.pages);
                    (read_here(book, &store.state(id), count).ok_or_else(unread)?, count)
                }
                None => {
                    let stream = store.streams().into_iter().find(|s| s.id == id).ok_or_else(unread)?;
                    let at = stream.place().ok_or_else(unread)? as u64;
                    let count = stream.pages.count;
                    (if at + 1 == count { count } else { at }, count)
                }
            };
            let read = scaled(read, count, chapter.pages);
            chapter.send(read)?;
            Ok(show(read, chapter.pages))
        })
    }

    fn with_chapter(&self, store: &Store, id: &str, f: impl Fn(&Chapter) -> Result<Value, Failure>) -> Response {
        let origin = if is_stream(id) {
            store.streams().into_iter().find(|s| s.id == id).map(|s| Origin { catalog: s.catalog, href: s.pages.href })
        } else {
            store.origin(id)
        };
        let Some(origin) = origin else {
            return Response::error(404, "This book didn't come from a Kavita catalog.").no_store();
        };
        let source = match self.source(store, &origin.catalog) {
            Ok(source) => source,
            Err(response) => return response,
        };
        match Chapter::open(&source, &origin.href).and_then(|chapter| f(&chapter)) {
            Ok(value) => Response::json(&value).no_store(),
            Err(Failure::Status(404 | 406 | 410)) => {
                Response::error(404, &format!("{} doesn't have this book any more.", source.catalog.name)).no_store()
            }
            Err(failure) => failure.response(&source.catalog.name).no_store(),
        }
    }
}

/// Whether a page stream is one of Kavita's.
pub(super) fn is_kavita(href: &str) -> bool {
    linked(href).is_some_and(|url| chapter_link(&url).is_some())
}
