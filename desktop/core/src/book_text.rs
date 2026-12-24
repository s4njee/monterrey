//! Search inside every book on this computer (B17.5). The words are kept in a database of
//! their own, made in the background once the reader turns it on. The file's being there is
//! what "on" means, so deleting it turns the search off and leaves nothing behind.
//!
//! The pieces of text, the query and the places are as on the server
//! (server/internal/library/passages.go, store/book_text.go), against the same cases in
//! design/book-text.json. EPUBs are read here; the text of PDFs comes from PDF.js, through
//! the same queue as their pages and covers (pdf.rs).

use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Condvar, Mutex, MutexGuard};
use std::time::Duration;

use rusqlite::{Connection, params};
use serde_json::{Value, json};

use crate::api::{Core, Response, head, tail};
use crate::browse::Filters;
use crate::epub::Epub;
use crate::model::{Book, Kind};
use crate::quotes::book_key;
use crate::util::strip_markup;

const FILE: &str = "book-text.sqlite3";
/// The database and what SQLite keeps beside it.
pub(crate) const FILES: [&str; 3] = [FILE, "book-text.sqlite3-wal", "book-text.sqlite3-shm"];
const UNAVAILABLE: &str = "The search index couldn’t be opened. Delete it in Settings and turn it on again.";

/// The limits for one book, as on the server.
const MAX_TEXT: usize = 8 << 20;
const MAX_PASSAGES: usize = 12_000;
const PASSAGE: usize = 3072;
const OVERLAP: usize = 160;
/// Books in one answer, and passages of each.
const MAX_BOOKS: usize = 50;
const PER_BOOK: usize = 3;

#[derive(Debug, PartialEq)]
struct Passage {
    href: String,
    /// The first position of the file it's in (a PDF's page), and how many the file has.
    position: usize,
    positions: usize,
    /// The fraction of the file where it starts, and how much of the file it is.
    start: f64,
    span: f64,
    body: String,
}

#[derive(Default)]
struct Passages {
    items: Vec<Passage>,
    bytes: usize,
}

impl Passages {
    fn has_room(&self) -> bool {
        self.bytes < MAX_TEXT && self.items.len() < MAX_PASSAGES
    }

    /// Splits text into pieces that overlap a little, so a phrase across a cut is still found.
    fn add(&mut self, href: &str, position: usize, positions: usize, text: &str) {
        let length = text.len();
        let mut start = 0;
        while start < length && self.has_room() {
            let mut end = length.min(start + PASSAGE).min(start + MAX_TEXT - self.bytes);
            if end < length {
                end = floor(text, end);
                if let Some(split) = text[start..end].rfind(' ')
                    && split >= (end - start) / 2
                    && split != 0
                {
                    end = start + split;
                }
            }
            if end <= start {
                break;
            }
            let body = text[start..end].to_owned();
            self.bytes += body.len();
            self.items.push(Passage {
                href: href.to_owned(),
                position,
                positions,
                start: start as f64 / length as f64,
                span: (end - start) as f64 / length as f64,
                body,
            });
            if end == length || end - start <= OVERLAP || !self.has_room() {
                break;
            }
            let mut next = end - OVERLAP;
            while !text.is_char_boundary(next) {
                next += 1;
            }
            if let Some(space) = text[next..end].find(' ') {
                next += space + 1;
            }
            start = next;
        }
    }
}

/// The nearest place at or before `i` that doesn't cut a character.
fn floor(text: &str, mut i: usize) -> usize {
    while !text.is_char_boundary(i) {
        i -= 1;
    }
    i
}

/// Words with one space between them. The marks around a match are control characters, so
/// a book can't hold any.
fn normalize(text: &str) -> String {
    text.split(|c: char| c.is_whitespace() || c.is_control())
        .filter(|word| !word.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

/// Every word has to be there, each as the start of one in the book.
fn fts_query(query: &str) -> String {
    query
        .split_whitespace()
        .map(|word| word.replace('"', ""))
        .filter(|word| !word.is_empty())
        .map(|word| format!("\"{word}\"*"))
        .collect::<Vec<_>>()
        .join(" ")
}

/// A match with its place. `marked` is the snippet with \u{1} and \u{2} around each match
/// and \u{3} where it was cut.
fn hit(pdf: bool, pages: usize, p: &Passage, marked: &str) -> Option<Value> {
    let (left, rest) = marked.split_once('\u{1}')?;
    let (matched, right) = rest.split_once('\u{2}')?;
    if matched.is_empty() {
        return None;
    }
    let visible = |s: &str| s.replace(['\u{1}', '\u{2}'], "").replace('\u{3}', "…");
    let snippet = |before: String, after: String| {
        let mut out = json!({"highlight": matched});
        for (key, text) in [("before", before), ("after", after)] {
            if !text.is_empty() {
                out[key] = json!(text);
            }
        }
        out
    };
    let shown = snippet(visible(left), visible(right));
    if pdf {
        return Some(json!({"snippet": shown, "locator": {
            "href": p.href, "type": "application/pdf",
            "locations": {
                "position": p.position, "progression": 0.0, "fragments": [format!("page={}", p.position)],
                "totalProgression": p.position as f64 / pages.max(1) as f64,
            },
        }}));
    }
    let plain = marked.replace(['\u{1}', '\u{2}'], "");
    let left = left.trim_start_matches('\u{3}');
    let found = p.body.find(plain.trim_matches('\u{3}')).map(|at| at + left.len());
    let (text, progression) = match found.filter(|from| from + matched.len() <= p.body.len()) {
        Some(from) => (
            snippet(tail(&p.body[..from], 60).into(), head(&p.body[from + matched.len()..], 60).into()),
            (p.start + p.span * from as f64 / p.body.len().max(1) as f64).min(1.0),
        ),
        None => (snippet(left.into(), visible(right).trim_end_matches('…').into()), p.start),
    };
    let place = progression * p.positions as f64;
    Some(json!({"snippet": shown, "locator": {
        "href": p.href, "type": "application/xhtml+xml",
        "locations": {
            "position": p.position + (place as usize).min(p.positions.saturating_sub(1)),
            "progression": progression,
            "totalProgression": (((p.position - 1) as f64 + place) / pages.max(1) as f64).min(1.0),
        },
        "text": text,
    }}))
}

fn connect(path: &Path) -> rusqlite::Result<Connection> {
    let db = Connection::open(path)?;
    db.busy_timeout(Duration::from_secs(5))?;
    db.pragma_update(None, "journal_mode", "WAL")?;
    // It can always be made again, so it doesn't have to survive a power cut.
    db.pragma_update(None, "synchronous", "OFF")?;
    db.pragma_update(None, "foreign_keys", true)?;
    db.execute_batch(
        "BEGIN IMMEDIATE;
         CREATE TABLE IF NOT EXISTS books (id INTEGER PRIMARY KEY, key TEXT NOT NULL UNIQUE);
         CREATE TABLE IF NOT EXISTS passages (
            id INTEGER PRIMARY KEY,
            book INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            href TEXT NOT NULL,
            position INTEGER NOT NULL,
            positions INTEGER NOT NULL,
            start REAL NOT NULL,
            span REAL NOT NULL,
            body TEXT NOT NULL
         );
         CREATE INDEX IF NOT EXISTS passages_book ON passages(book);
         CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(
            body, content='passages', content_rowid='id', tokenize='unicode61 remove_diacritics 2'
         );
         CREATE TRIGGER IF NOT EXISTS words_insert AFTER INSERT ON passages BEGIN
            INSERT INTO words(rowid, body) VALUES (new.id, new.body);
         END;
         CREATE TRIGGER IF NOT EXISTS words_delete AFTER DELETE ON passages BEGIN
            INSERT INTO words(words, rowid, body) VALUES ('delete', old.id, old.body);
         END;
         COMMIT;",
    )?;
    Ok(db)
}

/// A book's key, the passage, and its snippet with the matches marked.
type Found = (String, Passage, String);
type Slot = Mutex<Option<Connection>>;

pub(crate) struct BookText {
    path: PathBuf,
    /// Two connections, so a search doesn't wait for a book being added.
    write: Slot,
    read: Slot,
    /// Books whose text couldn't be read, and why. They're tried again at the next start.
    failed: Mutex<HashMap<String, String>>,
    hurry: (Mutex<bool>, Condvar),
}

fn locked<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|e| e.into_inner())
}

impl BookText {
    pub fn new(data: &Path) -> Self {
        Self {
            path: data.join(FILE),
            write: Mutex::default(),
            read: Mutex::default(),
            failed: Mutex::default(),
            hurry: Default::default(),
        }
    }

    pub fn on(&self) -> bool {
        self.path.is_file()
    }

    /// Runs `f` on the index. None when it's off: only turning it on makes the file.
    fn with<T>(
        &self,
        slot: &Slot,
        f: impl FnOnce(&mut Connection) -> rusqlite::Result<T>,
    ) -> Result<Option<T>, String> {
        let mut db = locked(slot);
        if !self.on() {
            *db = None;
            return Ok(None);
        }
        if db.is_none() {
            *db = Some(connect(&self.path).map_err(|_| UNAVAILABLE)?);
        }
        f(db.as_mut().expect("just opened")).map(Some).map_err(|_| UNAVAILABLE.into())
    }

    fn turn_on(&self) -> Result<(), String> {
        let mut db = locked(&self.write);
        if !self.on() {
            fs::create_dir_all(self.path.parent().ok_or(UNAVAILABLE)?).map_err(|e| e.to_string())?;
            *db = Some(connect(&self.path).map_err(|_| UNAVAILABLE)?);
        }
        drop(db);
        self.wake();
        Ok(())
    }

    /// Deletes the index, and with it turns the search off.
    pub fn delete(&self) -> Result<(), String> {
        let (mut write, mut read) = (locked(&self.write), locked(&self.read));
        (*write, *read) = (None, None);
        locked(&self.failed).clear();
        for name in FILES {
            match fs::remove_file(self.path.with_file_name(name)) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.to_string()),
                _ => {}
            }
        }
        Ok(())
    }

    fn done(&self) -> Result<Option<HashSet<String>>, String> {
        self.with(&self.read, |db| db.prepare("SELECT key FROM books")?.query_map([], |row| row.get(0))?.collect())
    }

    fn save(&self, key: &str, passages: &[Passage]) -> Result<(), String> {
        self.with(&self.write, |db| {
            let tx = db.transaction()?;
            tx.execute("DELETE FROM books WHERE key = ?1", [key])?;
            tx.execute("INSERT INTO books(key) VALUES (?1)", [key])?;
            let book = tx.last_insert_rowid();
            {
                let mut insert = tx.prepare(
                    "INSERT INTO passages(book, href, position, positions, start, span, body)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                )?;
                for p in passages {
                    insert.execute(params![
                        book,
                        p.href,
                        p.position as i64,
                        p.positions as i64,
                        p.start,
                        p.span,
                        p.body
                    ])?;
                }
            }
            tx.commit()
        })
        .map(|_| ())
    }

    fn forget(&self, key: &str) -> Result<(), String> {
        self.with(&self.write, |db| db.execute("DELETE FROM books WHERE key = ?1", [key])).map(|_| ())
    }

    pub fn fail(&self, book: &Book, why: String) {
        locked(&self.failed).insert(book_key(book), why);
    }

    fn wake(&self) {
        *locked(&self.hurry.0) = true;
        self.hurry.1.notify_all();
    }

    /// Waits a while, or until the search is turned on.
    fn rest(&self, time: Duration) {
        let hurry = locked(&self.hurry.0);
        let mut hurry =
            self.hurry.1.wait_timeout_while(hurry, time, |hurry| !*hurry).unwrap_or_else(|e| e.into_inner()).0;
        *hurry = false;
    }

    /// The best passages of the books in `keys`, best book first.
    fn search(&self, query: &str, keys: &[&String]) -> Result<Option<Vec<Found>>, String> {
        let keys = serde_json::to_string(keys).map_err(|e| e.to_string())?;
        self.with(&self.read, |db| {
            // Ranked first, so only the winners have their snippets made.
            db.prepare(
                "WITH found AS MATERIALIZED (
                    SELECT p.id, p.book, words.rank AS score FROM words JOIN passages p ON p.id = words.rowid
                    WHERE words MATCH ?1 AND p.book IN (
                        SELECT id FROM books WHERE key IN (SELECT value FROM json_each(?2)))
                 ), placed AS (
                    SELECT id, book, row_number() OVER (PARTITION BY book ORDER BY score, id) AS place,
                        min(score) OVER (PARTITION BY book) AS best
                    FROM found
                 ), chosen AS (
                    SELECT id, place, best, book FROM placed WHERE place <= ?3
                    ORDER BY best, book, place LIMIT ?4
                 )
                 SELECT b.key, p.href, p.position, p.positions, p.start, p.span, p.body,
                    snippet(words, 0, char(1), char(2), char(3), 22)
                 FROM chosen JOIN passages p ON p.id = chosen.id JOIN books b ON b.id = p.book
                 JOIN words ON words.rowid = p.id
                 WHERE words MATCH ?1 ORDER BY chosen.best, chosen.book, chosen.place",
            )?
            .query_map(params![query, keys, PER_BOOK as i64, (PER_BOOK * (MAX_BOOKS + 1)) as i64], |row| {
                let passage = Passage {
                    href: row.get(1)?,
                    position: row.get::<_, i64>(2)? as usize,
                    positions: row.get::<_, i64>(3)? as usize,
                    start: row.get(4)?,
                    span: row.get(5)?,
                    body: row.get(6)?,
                };
                Ok((row.get(0)?, passage, row.get(7)?))
            })?
            .collect()
        })
    }
}

/// Whether a book has words to look in. Pages of comics are pictures.
fn has_words(book: &Book) -> bool {
    matches!(book.kind, Kind::Epub | Kind::Pdf) && !book.remote
}

impl Core {
    /// Adds the text of the next EPUB, or takes out a book that left the library.
    /// False when there's nothing to do.
    pub fn index_book_text(&self) -> bool {
        if !self.text.on() || self.store.profile().blocked() {
            return false;
        }
        let Ok(Some(done)) = self.text.done() else { return false };
        let books = self.store.books();
        let keys: HashSet<String> = books.iter().filter(|b| has_words(b)).map(book_key).collect();
        if let Some(gone) = done.iter().find(|key| !keys.contains(*key)) {
            return self.text.forget(gone).is_ok();
        }
        let waiting = |b: &&Book| {
            let key = book_key(b);
            b.kind == Kind::Epub
                && has_words(b)
                && !done.contains(&key)
                && !locked(&self.text.failed).contains_key(&key)
        };
        // One on a drive that isn't connected waits for it.
        let Some(book) = books.iter().filter(waiting).find(|b| b.path.exists()) else { return false };
        match self.epub_passages(book) {
            Ok(passages) => self.text.save(&book_key(book), &passages.items).is_ok(),
            Err(why) => {
                self.text.fail(book, why);
                true
            }
        }
    }

    /// Waits for the next look at the library; `busy` when there was something to do.
    pub fn rest_book_text(&self, busy: bool) {
        self.text.rest(if busy { Duration::from_millis(100) } else { Duration::from_secs(15) });
    }

    fn epub_passages(&self, book: &Book) -> Result<Passages, String> {
        let epub = Epub::open(&self.store.readable(book)?)?;
        let mut out = Passages::default();
        let mut start = 1;
        for (i, document) in epub.documents()?.enumerate() {
            if !out.has_room() {
                break;
            }
            let (href, markup) = document?;
            let positions = book.spine.get(i).map_or(1, |s| s.positions);
            out.add(href, start, positions, &normalize(&strip_markup(&markup)));
            start += positions;
        }
        Ok(out)
    }

    /// The next PDF whose text isn't in the index.
    pub(crate) fn pending_pdf_text(&self) -> Option<Book> {
        let done = self.text.done().ok()??;
        self.store.books().into_iter().find(|b| {
            let key = book_key(b);
            b.kind == Kind::Pdf
                && b.page_count > 0
                && !b.pdf_locked()
                && !done.contains(&key)
                && !locked(&self.text.failed).contains_key(&key)
                && b.path.exists()
        })
    }

    pub(crate) fn save_pdf_text(&self, book: &Book, pages: &[String]) -> Result<(), String> {
        let mut out = Passages::default();
        for (i, page) in pages.iter().enumerate().take(book.page_count) {
            out.add("publication.pdf", i + 1, 1, &normalize(page));
        }
        self.text.save(&book_key(book), &out.items)
    }

    /// Whether the search is on, and how far it is.
    pub(crate) fn text_state(&self) -> Response {
        let done = match self.text.done() {
            Ok(done) => done,
            Err(why) => return Response::error(500, &why),
        };
        let Some(done) = done else { return Response::json(&json!({"on": false})).no_store() };
        let failed = locked(&self.text.failed).clone();
        let (mut total, mut ready, mut unread) = (0, 0, Vec::new());
        for book in self.all_books().iter().filter(|b| has_words(b)) {
            let key = book_key(book);
            total += 1;
            if done.contains(&key) {
                ready += 1;
            } else if let Some(why) = failed.get(&key) {
                unread.push(json!({"id": book.id, "title": book.title, "why": why}));
            } else if book.pdf_locked() {
                unread.push(json!({"id": book.id, "title": book.title, "why": "It’s password-protected."}));
            } else if let Some(why) = book.pdf_error.as_ref() {
                unread.push(json!({"id": book.id, "title": book.title, "why": why}));
            }
        }
        Response::json(&json!({"on": true, "total": total, "ready": ready, "unread": unread})).no_store()
    }

    pub(crate) fn start_text(&self) -> Response {
        match self.text.turn_on() {
            Ok(()) => self.text_state(),
            Err(why) => Response::error(507, &why),
        }
    }

    /// The books a listing's filters let through that have the words of `q` inside.
    pub(crate) fn search_text(&self, query: &str) -> Response {
        let mut filters = match Filters::read(query) {
            Ok(filters) => filters,
            Err(error) => return error,
        };
        let words = fts_query(&filters.take_query());
        if words.is_empty() {
            return Response::json(&json!({"on": self.text.on(), "items": [], "more": false})).no_store();
        }
        let rows = match self.listing(&filters) {
            Ok(rows) => rows,
            Err(error) => return error,
        };
        let books: HashMap<String, _> =
            rows.iter().filter(|(b, _)| has_words(b)).map(|row| (book_key(&row.0), row)).collect();
        let found = match self.text.search(&words, &books.keys().collect::<Vec<_>>()) {
            Ok(Some(found)) => found,
            Ok(None) => return Response::json(&json!({"on": false, "items": [], "more": false})).no_store(),
            Err(why) => return Response::error(500, &why),
        };
        let mut items: Vec<(String, Value)> = Vec::new();
        for (key, passage, marked) in found {
            let Some((book, state)) = books.get(&key) else { continue };
            let Some(hit) = hit(book.kind == Kind::Pdf, book.page_count, &passage, &marked) else { continue };
            if items.last().is_none_or(|(last, _)| *last != key) {
                let mut item = self.summarize(book, state);
                item["textMatches"] = json!([]);
                items.push((key, item));
            }
            if let Some(list) = items.last_mut().and_then(|(_, item)| item["textMatches"].as_array_mut()) {
                list.push(hit);
            }
        }
        let more = items.len() > MAX_BOOKS;
        let items: Vec<Value> = items.into_iter().take(MAX_BOOKS).map(|(_, item)| item).collect();
        Response::json(&json!({"on": true, "items": items, "more": more})).no_store()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Fractions are only compared to six places.
    fn rounded(value: &Value) -> Value {
        match value {
            Value::Number(n) => json!((n.as_f64().unwrap() * 1e6).round()),
            Value::Array(list) => list.iter().map(rounded).collect(),
            Value::Object(map) => map.iter().map(|(k, v)| (k.clone(), rounded(v))).collect(),
            other => other.clone(),
        }
    }

    #[test]
    fn queries_pieces_and_places_follow_the_shared_cases() {
        let spec: Value = serde_json::from_str(include_str!("../../../design/book-text.json")).unwrap();
        for case in spec["queries"].as_array().unwrap() {
            assert_eq!(fts_query(case["typed"].as_str().unwrap()), case["asked"].as_str().unwrap());
        }
        for case in spec["split"].as_array().unwrap() {
            let text = normalize(&case["text"].as_str().unwrap().repeat(case["repeat"].as_u64().unwrap() as usize));
            let mut out = Passages::default();
            out.add("a.xhtml", 1, 1, &text);
            let pieces: Vec<Value> = out
                .items
                .iter()
                .map(|p| {
                    let start = (p.start * text.len() as f64).round() as usize;
                    json!([start, start + p.body.len()])
                })
                .collect();
            assert_eq!(json!(pieces), case["pieces"], "{}", case["name"]);
        }
        for case in spec["matches"].as_array().unwrap() {
            let p = &case["passage"];
            let passage = Passage {
                href: p["href"].as_str().unwrap().into(),
                position: p["position"].as_u64().unwrap() as usize,
                positions: p["positions"].as_u64().unwrap() as usize,
                start: p["start"].as_f64().unwrap(),
                span: p["span"].as_f64().unwrap(),
                body: p["body"].as_str().unwrap().into(),
            };
            let pages = case["pages"].as_u64().unwrap() as usize;
            let got = hit(case["format"] == "pdf", pages, &passage, case["marked"].as_str().unwrap());
            assert_eq!(rounded(&json!(got)), rounded(&case["hit"]), "{}", case["name"]);
        }
    }

    #[test]
    fn a_book_has_a_limit() {
        let mut out = Passages::default();
        out.add("a", 1, 1, &"word ".repeat(3 << 20));
        assert!(out.bytes <= MAX_TEXT && out.items.len() <= MAX_PASSAGES && out.items.len() > 2000);
    }
}
