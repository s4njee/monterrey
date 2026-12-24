//! What a reader keeps for themselves (backlog B10.3–B10.9), answered as the server does
//! (server/internal/httpapi/personal.go, lists.go). What's about a server's book goes to
//! the server too; reading lists are kept there when all their books are.

use std::collections::{BTreeMap, HashMap};

use chrono::{Datelike, Days, Local, NaiveDate, TimeZone};
use quick_xml::events::Event;
use serde_json::{Value, json};

use crate::api::{Core, Response};
use crate::browse::{Row, continue_with};
use crate::model::Book;
use crate::remote::Error;
use crate::series::series_key;
use crate::server::Change;
use crate::store::{List, ListEntry, UserItem, valid_id};
use crate::util::{attrs, now_ms, random_id};

const MOST_ENTRIES: usize = 5000;
const MISSING: &str = "A book that isn't available to you";
/// Stands in for a book kept private, while that's locked (the server's privateEntry).
pub(crate) const PRIVATE: &str = "A private book";

/// The time a change was made, when it can be one.
fn changed_at(body: &Value) -> Option<i64> {
    body["updatedAt"].as_i64().filter(|at| *at > 0 && *at <= now_ms() + 5 * 60_000)
}

fn bad_time() -> Response {
    Response::error(400, "updatedAt must be a Unix millisecond timestamp, and not in the future")
}

fn text(value: &Value) -> String {
    value.as_str().unwrap_or("").trim().to_string()
}

/// A saved filter, shelves, an order or a goal as the server keeps it, or what's wrong.
fn read_item(kind: &str, id: &str, value: &Value) -> Result<Value, &'static str> {
    let names = |value: &Value, most: usize| -> Option<Vec<String>> {
        let list: Vec<String> = serde_json::from_value(value.clone()).ok()?;
        (list.len() <= most && list.iter().all(|s| !s.is_empty() && s.len() <= 400)).then_some(list)
    };
    match kind {
        "filter" => {
            let (name, query) = (text(&value["name"]), text(&value["query"]));
            if name.is_empty() || name.chars().count() > 80 || query.len() > 4000 {
                return Err("a saved filter needs a name of at most 80 characters, and its query");
            }
            crate::browse::Filters::read(&query).map_err(|_| "a saved filter needs its query")?;
            Ok(
                json!({"name": name, "query": query, "series": value["series"] == true, "pinned": value["pinned"] == true}),
            )
        }
        "shelves" if id == "home" => match (names(&value["order"], 200), names(&value["hidden"], 200)) {
            (Some(order), Some(hidden)) => Ok(json!({"order": order, "hidden": hidden})),
            _ => Err("the home page's shelves are an order and those hidden, as lists of names"),
        },
        "collections" if id == "order" => match names(&value["order"], 2000) {
            Some(order) => Ok(json!({"order": order})),
            None => Err("the order of collections is a list of names"),
        },
        "goal" => match (id.parse::<i64>(), value["books"].as_i64()) {
            (Ok(1000..=2999), Some(books @ 1..=10_000)) => Ok(json!({"books": books})),
            _ => Err("a goal is a year and a number of books"),
        },
        "colors" if id == "names" => {
            let fine = |(color, name): (&String, &Value)| {
                let name = name.as_str().unwrap_or("");
                crate::api::HIGHLIGHT_COLORS.contains(&color.as_str())
                    && (1..=40).contains(&name.chars().count())
                    && name == name.trim()
                    && !name.chars().any(char::is_control)
            };
            match value["names"].as_object() {
                Some(names) if names.iter().all(fine) => Ok(json!({"names": names})),
                _ => Err("the names of highlight colours are at most 40 characters each"),
            }
        }
        _ => Err("kind must be filter, shelves, collections, goal or colors"),
    }
}

/// A day's reading of one book.
#[derive(Clone, Default)]
struct Read {
    seconds: i64,
    pages: i64,
}

struct Finished {
    book: String,
    title: String,
    authors: Vec<String>,
    started: i64,
    finished: i64,
}

pub(crate) fn day_of(ms: i64) -> Option<NaiveDate> {
    Local.timestamp_millis_opt(ms).single().map(|at| at.date_naive())
}

/// Keeps a title from being read as a formula by a spreadsheet.
pub(crate) fn csv_text(s: &str) -> String {
    if s.starts_with(['=', '+', '-', '@', '\t', '\r']) { format!("'{s}") } else { s.to_string() }
}

/// An identifier's ISBN, such as "urn:isbn:978-0-306-40615-7", without its dashes.
fn isbn(id: &str) -> Option<String> {
    let id = id.to_uppercase();
    let digits: String = id.rsplit(':').next()?.chars().filter(|c| !matches!(c, '-' | ' ')).collect();
    let fits = match digits.len() {
        13 => digits.starts_with("978") || digits.starts_with("979"),
        10 => true,
        _ => false,
    };
    (fits && digits.char_indices().all(|(i, c)| c.is_ascii_digit() || c == 'X' && i == 9 && digits.len() == 10))
        .then_some(digits)
}

impl Core {
    // --- saved filters, shelves, the order of collections, goals ------------------------

    pub(crate) fn user_items(&self, kind: &str) -> Response {
        let mut items: Vec<UserItem> = self.store.items();
        items.retain(|i| !i.deleted() && (kind.is_empty() || i.kind == kind));
        items.sort_by_key(|i| (i.kind.clone(), i.value["name"].as_str().unwrap_or("").to_lowercase(), i.id.clone()));
        Response::json(&json!(items)).no_store()
    }

    pub(crate) fn put_user_item(&self, kind: &str, id: &str, body: &Value) -> Response {
        let Some(at) = changed_at(body) else { return bad_time() };
        if !valid_id(id) || !matches!(kind, "filter" | "shelves" | "collections" | "goal" | "colors") {
            return Response::error(400, "kind must be filter, shelves, collections, goal or colors, with a valid id");
        }
        let value = if body["deleted"] == true {
            json!({"deleted": true})
        } else {
            match read_item(kind, id, &body["value"]) {
                Ok(value) => value,
                Err(message) => return Response::error(400, message),
            }
        };
        let item = UserItem { kind: kind.into(), id: id.into(), updated_at: at, value };
        if let Err(error) = self.store.put_items(vec![item.clone()]) {
            return Response::error(507, &error);
        }
        self.server.wake(false);
        Response::json(&json!(self.store.item(kind, id).unwrap_or(item)))
    }

    // --- collections (B10.7) --------------------------------------------------------------

    /// Gives a collection another name, or takes every book out of it.
    pub(crate) fn change_collection(&self, from: &str, to: Option<&str>) -> Response {
        let to = to.map(str::trim);
        if to.is_some_and(|to| to.is_empty() || to.chars().count() > 80 || to.chars().any(char::is_control)) {
            return Response::error(400, "collection name must be 1 to 80 characters with no control characters");
        }
        if !self.store.collections().contains_key(from) {
            return Response::error(404, "not found");
        }
        if to != Some(from) {
            let changes = match self.store.rename_collection(from, to.unwrap_or("")) {
                Ok(changes) => changes,
                Err(error) => return Response::error(507, &error),
            };
            let changes = changes
                .into_iter()
                .map(|(book, name, deleted, at)| {
                    Change::new("collection", &book, &name, at, json!({"deleted": deleted}))
                })
                .collect();
            if let Err(error) = self.server.enqueue_all(changes) {
                return Response::error(507, &error);
            }
        }
        self.collections("")
    }

    // --- ratings and the diary (B10.8) ------------------------------------------------------

    pub(crate) fn diary(&self, b: &Book) -> Response {
        let mut items: Vec<_> = self.store.state(&b.id).diary.into_values().collect();
        items.retain(|i| i.value["deleted"] != true);
        items.sort_by_key(|i| {
            let first =
                ["startedAt", "finishedAt", "stoppedAt"].iter().find_map(|k| i.value[k].as_i64().filter(|t| *t > 0));
            (i.kind != "review", first, i.seq)
        });
        Response::json(&json!(items)).no_store()
    }

    fn put_diary(&self, b: &Book, kind: &str, id: &str, at: i64, value: Value) -> Response {
        let item = match self.store.put_diary(&b.id, kind, id, at, value) {
            Ok(item) => item,
            Err(error) => return Response::error(507, &error),
        };
        match self.server.enqueue(Change::new(kind, &b.id, id, item.updated_at, item.value.clone())) {
            Ok(()) => Response::json(&json!(item)),
            Err(error) => Response::error(507, &error),
        }
    }

    pub(crate) fn put_review(&self, b: &Book, body: &Value) -> Response {
        let Some(at) = changed_at(body) else { return bad_time() };
        let (rating, review) = (body["rating"].as_i64().unwrap_or(0), text(&body["text"]));
        if !(0..=5).contains(&rating) || review.len() > 50_000 {
            return Response::error(400, "a rating is 1 to 5, or 0 for none, and a review is at most 50000 bytes");
        }
        let value = json!({"deleted": rating == 0 && review.is_empty(), "rating": rating, "text": review});
        self.put_diary(b, "review", "", at, value)
    }

    pub(crate) fn put_reading(&self, b: &Book, id: &str, body: &Value) -> Response {
        let Some(at) = changed_at(body) else { return bad_time() };
        let time = |key: &str| body[key].as_i64().unwrap_or(0);
        let (started, finished, stopped) = (time("startedAt"), time("finishedAt"), time("stoppedAt"));
        let end = finished.max(stopped);
        let deleted = body["deleted"] == true;
        let fits = started.min(finished).min(stopped) >= 0
            && (started != 0 || end != 0)
            && (finished == 0 || stopped == 0)
            && (end == 0 || end >= started)
            && end.max(started) <= now_ms() + 24 * 3_600_000;
        if !valid_id(id) || !deleted && !fits {
            return Response::error(400, "a reading needs a start or an end, in that order and not in the future");
        }
        let mut value = json!({"deleted": deleted});
        for (key, time) in [("startedAt", started), ("finishedAt", finished), ("stoppedAt", stopped)] {
            if time > 0 && !deleted {
                value[key] = json!(time);
            }
        }
        self.put_diary(b, "reading", id, at, value)
    }

    // --- statistics (B10.9) -------------------------------------------------------------------

    pub(crate) fn put_session(&self, b: &Book, id: &str, body: &Value) -> Response {
        let day = text(&body["day"]);
        let date = NaiveDate::parse_from_str(&day, "%Y-%m-%d").ok().filter(|_| day.len() == 10);
        let (seconds, pages) = (body["seconds"].as_i64().unwrap_or(0), body["pages"].as_i64().unwrap_or(0));
        if date.is_none_or(|day| day > Local::now().date_naive() + Days::new(1))
            || !valid_id(id)
            || !(1..=24 * 3600).contains(&seconds)
            || !(0..=100_000).contains(&pages)
        {
            return Response::error(400, "a session needs its day, such as 2026-12-21, and its seconds and pages");
        }
        if let Err(error) = self.store.put_session(id, &b.id, &day, seconds, pages) {
            return Response::error(507, &error);
        }
        let value = json!({"day": day, "seconds": seconds, "pages": pages});
        match self.server.enqueue(Change::new("session", &b.id, id, now_ms(), value)) {
            Ok(()) => Response::no_content(),
            Err(error) => Response::error(507, &error),
        }
    }

    /// Time spent reading by day and book: what the server knows, and what was read here
    /// that it doesn't.
    fn reading_days(&self) -> BTreeMap<(String, String), Read> {
        let mut days: BTreeMap<(String, String), Read> = BTreeMap::new();
        let mut add = |day: &str, book: &str, seconds: i64, pages: i64| {
            if (seconds > 0 || pages > 0) && NaiveDate::parse_from_str(day, "%Y-%m-%d").is_ok() {
                let read = days.entry((day.into(), book.into())).or_default();
                read.seconds += seconds;
                read.pages += pages;
            }
        };
        let signed_in = self.server.account().is_some();
        for row in self.server.sessions() {
            let number = |key: &str| row[key].as_i64().unwrap_or(0);
            add(
                row["day"].as_str().unwrap_or(""),
                row["bookId"].as_str().unwrap_or(""),
                number("seconds"),
                number("pages"),
            );
        }
        for x in self.store.sessions().values() {
            let (seconds, pages) = if signed_in { (x.sent_seconds, x.sent_pages) } else { (0, 0) };
            add(&x.day, &x.book_id, x.seconds - seconds, x.pages - pages);
        }
        days
    }

    /// The readings that were finished, latest first.
    fn finished(&self, books: &HashMap<String, Book>) -> Vec<Finished> {
        let mut out = Vec::new();
        for (id, st) in self.store.states() {
            let Some(book) = books.get(&id) else { continue };
            for item in st.diary.values().filter(|i| i.kind == "reading" && i.value["deleted"] != true) {
                let time = |key: &str| item.value[key].as_i64().unwrap_or(0);
                if time("finishedAt") > 0 {
                    out.push(Finished {
                        book: id.clone(),
                        title: book.title.clone(),
                        authors: book.authors.clone(),
                        started: time("startedAt"),
                        finished: time("finishedAt"),
                    });
                }
            }
        }
        out.sort_by_key(|f| (std::cmp::Reverse(f.finished), f.title.clone()));
        out
    }

    /// What the reader has noted of each book, for the reading history file (B11.8); of
    /// every book with `all`, to match one to.
    pub(crate) fn history(&self, all: bool) -> Response {
        let mut states = self.store.states();
        let collections = self.store.collections();
        let mut out = Vec::new();
        for b in self.all_books() {
            let st = states.remove(&b.id).unwrap_or_default();
            let items = |kind: &'static str| {
                st.diary.values().filter(move |i| i.kind == kind && i.value["deleted"] != true).map(|i| i.value.clone())
            };
            let readings: Vec<Value> = items("reading").collect();
            let review = items("review").next().unwrap_or_default();
            if !all && st.status.is_empty() && readings.is_empty() && review.is_null() {
                continue;
            }
            let isbns: Vec<String> = b.identifiers.iter().filter_map(|id| isbn(id)).collect();
            let shelves: Vec<_> =
                collections.iter().filter(|(_, books)| books.contains_key(&b.id)).map(|c| c.0).collect();
            out.push(json!({
                "id": b.id, "title": b.title, "authors": b.authors, "isbns": isbns, "publisher": b.publisher,
                "pages": b.page_count, "year": b.year, "addedAt": b.added_at, "status": st.status,
                "rating": review["rating"].as_i64().unwrap_or(0), "text": review["text"].as_str().unwrap_or(""),
                "collections": shelves, "readings": readings,
            }));
        }
        Response::json(&json!(out)).no_store()
    }

    fn books_by_id(&self) -> HashMap<String, Book> {
        self.all_books().into_iter().map(|b| (b.id.clone(), b)).collect()
    }

    pub(crate) fn stats(&self, year: &str) -> Response {
        let today = Local::now().date_naive();
        let year = match year {
            "" => today.year(),
            year => match year.parse() {
                Ok(year @ 1000..=2999) => year,
                _ => return Response::error(400, "year must be a year, such as 2026"),
            },
        };
        let books = self.books_by_id();
        let mut days: BTreeMap<NaiveDate, Read> = BTreeMap::new();
        let mut authors: BTreeMap<String, (i64, i64)> = BTreeMap::new();
        for ((day, book), read) in self.reading_days() {
            let Ok(date) = NaiveDate::parse_from_str(&day, "%Y-%m-%d") else { continue };
            let total = days.entry(date).or_default();
            total.seconds += read.seconds;
            total.pages += read.pages;
            for author in books.get(&book).filter(|_| date.year() == year).into_iter().flat_map(|b| &b.authors) {
                authors.entry(author.clone()).or_default().1 += read.seconds;
            }
        }
        // Seconds, pages and books finished of each year.
        let mut years: BTreeMap<i32, [i64; 3]> = BTreeMap::from([(year, [0; 3])]);
        let (mut longest, mut run, mut previous) = (0, 0, None);
        for (day, read) in &days {
            let total = years.entry(day.year()).or_default();
            total[0] += read.seconds;
            total[1] += read.pages;
            run = if previous.is_some_and(|p: NaiveDate| p + Days::new(1) == *day) { run + 1 } else { 1 };
            previous = Some(*day);
            longest = longest.max(run);
        }
        // A streak holds until a whole day passes without reading.
        let current = if previous.is_some_and(|p| p + Days::new(1) >= today) { run } else { 0 };
        let mut finished = Vec::new();
        for f in self.finished(&books) {
            let Some(day) = day_of(f.finished) else { continue };
            years.entry(day.year()).or_default()[2] += 1;
            if day.year() == year {
                for author in &f.authors {
                    authors.entry(author.clone()).or_default().0 += 1;
                }
                let mut row =
                    json!({"bookId": f.book, "title": f.title, "authors": f.authors, "finishedAt": f.finished});
                if f.started > 0 {
                    row["startedAt"] = json!(f.started);
                }
                finished.push(row);
            }
        }
        let mut authors: Vec<(String, (i64, i64))> = authors.into_iter().collect();
        authors.sort_by(|(a, x), (b, y)| y.cmp(x).then_with(|| a.cmp(b)));
        let total =
            |[seconds, pages, finished]: [i64; 3]| json!({"seconds": seconds, "pages": pages, "finished": finished});
        let days: Vec<Value> = days
            .iter()
            .filter(|(day, _)| day.year() == year)
            .map(|(day, read)| json!({"day": day.to_string(), "seconds": read.seconds, "pages": read.pages}))
            .collect();
        let all: Vec<Value> = years
            .iter()
            .rev()
            .map(|(year, sums)| {
                let mut row = total(*sums);
                row["year"] = json!(year);
                row
            })
            .collect();
        let authors: Vec<Value> = authors
            .iter()
            .take(10)
            .map(|(name, (books, seconds))| json!({"name": name, "books": books, "seconds": seconds}))
            .collect();
        Response::json(&json!({
            "year": year, "total": total(years[&year]), "days": days, "years": all, "currentStreak": current,
            "longestStreak": longest, "authors": authors, "finished": finished,
        }))
        .no_store()
    }

    /// A reader's statistics as CSV: each day's reading by book, or the books finished.
    pub fn export_stats(&self, what: &str) -> Result<Vec<u8>, String> {
        let books = self.books_by_id();
        let mut out = csv::Writer::from_writer(Vec::new());
        let names = |b: &Book| csv_text(&b.authors.join("; "));
        match what {
            "" | "days" => {
                out.write_record(["day", "title", "authors", "minutes", "pages"]).map_err(|e| e.to_string())?;
                for ((day, id), read) in self.reading_days() {
                    let (title, authors) = books.get(&id).map(|b| (csv_text(&b.title), names(b))).unwrap_or_default();
                    let minutes = format!("{:.1}", read.seconds as f64 / 60.0);
                    out.write_record([day, title, authors, minutes, read.pages.to_string()])
                        .map_err(|e| e.to_string())?;
                }
            }
            "finished" => {
                out.write_record(["title", "authors", "started", "finished"]).map_err(|e| e.to_string())?;
                let day = |ms: i64| day_of(ms).filter(|_| ms > 0).map(|d| d.to_string()).unwrap_or_default();
                for f in self.finished(&books) {
                    let row = [csv_text(&f.title), csv_text(&f.authors.join("; ")), day(f.started), day(f.finished)];
                    out.write_record(row).map_err(|e| e.to_string())?;
                }
            }
            _ => return Err("of must be days or finished".into()),
        }
        out.into_inner().map_err(|e| e.to_string())
    }

    // --- reading lists (B10.6) ------------------------------------------------------------------

    /// A list kept here, or the server's as it was last seen.
    pub(crate) fn reading_list(&self, id: &str) -> Option<List> {
        self.store.list(id).or_else(|| self.server.lists().into_iter().find(|l| l.id == id))
    }

    fn describe_list(&self, list: &List, books: &HashMap<String, Book>) -> Value {
        let local = self.store.list(&list.id).is_some();
        let mut found: Vec<Row> = Vec::new();
        let mut cover = Value::Null;
        let mut finished = 0;
        let hidden = self.hidden_ids();
        let items: Vec<Value> = list
            .entries
            .iter()
            .map(|e| {
                if hidden.contains(&e.book_id) {
                    return json!({"bookId": e.book_id, "series": PRIVATE, "book": null});
                }
                let mut entry = json!(e);
                entry["book"] = Value::Null;
                if let Some(b) = books.get(&e.book_id) {
                    let st = self.store.state(&b.id);
                    entry["book"] = self.summarize(b, &st);
                    if cover.is_null() {
                        cover = entry["book"]["cover"].clone();
                    }
                    finished += usize::from(st.status == "finished");
                    found.push((b.clone(), st));
                } else if !e.book_id.is_empty() && e.series.is_empty() {
                    entry["series"] = json!(MISSING);
                }
                entry
            })
            .collect();
        let mut out = json!({
            "id": list.id, "name": list.name, "owner": if local { "You" } else { &list.owner },
            "mine": local || list.mine, "shared": list.shared, "local": local, "entries": items.len(),
            "books": found.len(), "finished": finished, "updatedAt": list.updated_at, "cover": cover,
            "continue": continue_with(&found).map(|(b, st)| self.summarize(b, st)), "items": items,
        });
        if !list.description.is_empty() {
            out["description"] = json!(list.description);
        }
        out
    }

    pub(crate) fn reading_lists(&self) -> Response {
        let books = self.books_by_id();
        let mut lists = self.store.lists();
        lists.extend(self.server.lists());
        lists.sort_by_key(|l| (l.name.to_lowercase(), l.id.clone()));
        let out: Vec<Value> = lists
            .iter()
            .map(|list| {
                let mut out = self.describe_list(list, &books);
                if let Some(out) = out.as_object_mut() {
                    out.remove("items");
                    out.remove("continue");
                }
                out
            })
            .collect();
        Response::json(&Value::Array(out)).no_store()
    }

    pub(crate) fn show_list(&self, id: &str) -> Response {
        let Some(mut list) = self.reading_list(id) else { return Response::error(404, "not found") };
        let books = self.books_by_id();
        // Books that arrived since are looked for again.
        if self.store.list(id).is_some() && self.match_entries(&mut list.entries, &books) {
            let _ = self.store.put_list(list.clone());
        }
        Response::json(&self.describe_list(&list, &books)).no_store()
    }

    /// Finds the books entries mean by series and number, where it's sure (the server's
    /// MatchEntries). Returns whether it found any.
    fn match_entries(&self, entries: &mut [ListEntry], books: &HashMap<String, Book>) -> bool {
        if !entries.iter().any(|e| e.book_id.is_empty() && !e.series.is_empty()) {
            return false;
        }
        let mut by_key: HashMap<String, Vec<&Book>> = HashMap::new();
        for b in books.values().filter(|b| !b.special && !b.series.is_empty() && b.series_index.is_some()) {
            by_key.entry(series_key(&b.series)).or_default().push(b);
        }
        let mut any = false;
        for e in entries.iter_mut().filter(|e| e.book_id.is_empty() && !e.series.is_empty()) {
            let Ok(number) = e.number.trim().parse::<f64>() else { continue };
            let year = e.year.trim().parse::<i64>().unwrap_or(0);
            let volume = e.volume.trim().parse::<i64>().unwrap_or(0);
            // A volume is the year its series began, or its number.
            let mut keys = vec![(series_key(&e.series), 0)];
            if volume >= 1000 {
                keys.push((series_key(&format!("{} ({volume})", e.series)), 4));
            } else if volume > 1 {
                keys.push((series_key(&format!("{} v{volume}", e.series)), 4));
            }
            let mut found: Vec<(i32, &str)> = Vec::new();
            for (key, score) in keys {
                for b in by_key.get(&key).into_iter().flatten().filter(|b| b.series_index == Some(number)) {
                    let dated = b.year.unwrap_or(0);
                    if year != 0 && dated != 0 && (year - dated).abs() > 1 {
                        continue; // another series of the same name
                    }
                    found.push((score + if dated != 0 && dated == year { 2 } else { 0 }, &b.id));
                }
            }
            found.sort_by(|a, b| b.cmp(a));
            if found.len() == 1 || found.len() > 1 && found[0].0 > found[1].0 {
                e.book_id = found[0].1.into();
                any = true;
            }
        }
        any
    }

    /// A list changed as a request asks, or what's wrong with it.
    fn changed_list(&self, mut list: List, body: &Value) -> Result<List, Response> {
        if let Some(name) = body["name"].as_str() {
            list.name = name.trim().into();
        }
        if let Some(description) = body["description"].as_str() {
            list.description = description.trim().into();
        }
        if list.name.is_empty() || list.name.chars().count() > 200 || list.description.len() > 5000 {
            return Err(Response::error(400, "a reading list needs a name of at most 200 characters"));
        }
        if !body["entries"].is_null() {
            let Ok(mut entries) = serde_json::from_value::<Vec<ListEntry>>(body["entries"].clone()) else {
                return Err(Response::error(
                    400,
                    "each entry needs its book, or the series and number it's looked for by",
                ));
            };
            if entries.len() > MOST_ENTRIES {
                return Err(Response::error(400, "a reading list holds at most 5000 books"));
            }
            if entries.iter().any(|e| e.book_id.is_empty() && e.series.is_empty() || e.series.len() > 500) {
                return Err(Response::error(
                    400,
                    "each entry needs its book, or the series and number it's looked for by",
                ));
            }
            // A private book is sent back as it was shown.
            for e in entries.iter_mut().filter(|e| e.series == PRIVATE) {
                if let Some(kept) = list.entries.iter().find(|kept| kept.book_id == e.book_id) {
                    *e = kept.clone();
                }
            }
            list.entries = entries;
        }
        list.updated_at = now_ms();
        Ok(list)
    }

    /// Whether a new list goes to the server: signed in, with every book there.
    fn server_takes(&self, entries: &[ListEntry]) -> bool {
        self.server.client().is_some()
            && entries.iter().all(|e| e.book_id.is_empty() || self.server.on_server(&e.book_id))
    }

    fn keep_list(&self, list: List) -> Response {
        let id = list.id.clone();
        match self.store.put_list(list) {
            Ok(()) => self.show_list(&id),
            Err(error) => Response::error(507, &error),
        }
    }

    pub(crate) fn create_list(&self, body: &Value) -> Response {
        let blank = List { id: format!("local-{}", random_id()), mine: true, ..List::default() };
        let list = match self.changed_list(blank, body) {
            Ok(list) => list,
            Err(error) => return error,
        };
        if self.server_takes(&list.entries) {
            let sent = json!({"name": list.name, "description": list.description, "entries": list.entries});
            match self.server_list("POST", "/api/lists", &sent) {
                Err(Error::Network(_)) => {} // kept here while the server can't be reached
                answer => return self.list_answer(answer),
            }
        }
        Response { status: 201, ..self.keep_list(list) }
    }

    pub(crate) fn update_list(&self, id: &str, body: &Value) -> Response {
        let Some(list) = self.reading_list(id) else { return Response::error(404, "not found") };
        let changed = match self.changed_list(list, body) {
            Ok(list) => list,
            Err(error) => return error,
        };
        if self.store.list(id).is_some() {
            return self.keep_list(changed);
        }
        if !body["entries"].is_null()
            && changed.entries.iter().any(|e| self.store.book(&e.book_id).is_some_and(|b| b.server_id.is_none()))
        {
            return Response::error(
                422,
                "This list is kept on your server, and that book is only on this computer. Put it in a list of its own.",
            );
        }
        self.list_answer(self.server_list("PATCH", &format!("/api/lists/{id}"), body))
    }

    pub(crate) fn delete_list(&self, id: &str) -> Response {
        match self.store.remove_list(id) {
            Ok(true) => return Response::no_content(),
            Ok(false) => {}
            Err(error) => return Response::error(507, &error),
        }
        let Some(client) = self.server.client() else { return Response::error(404, "not found") };
        match client.json("DELETE", &format!("/api/lists/{id}"), None) {
            Ok(_) => match self.server.forget_list(id) {
                Ok(()) => Response::no_content(),
                Err(error) => Response::error(507, &error),
            },
            Err(error) => self.list_answer(Err(error)),
        }
    }

    /// Changes a list on the server, and keeps the server's answer to show offline.
    fn server_list(&self, method: &str, path: &str, body: &Value) -> Result<String, Error> {
        let client = self.server.client().ok_or_else(|| Error::Network("signed out".into()))?;
        let list = client.json(method, path, Some(body))?;
        self.server.keep_list(&list).map_err(|error| Error::Status(507, error))
    }

    fn list_answer(&self, answer: Result<String, Error>) -> Response {
        match answer {
            Ok(id) => self.show_list(&id),
            Err(Error::Status(status, message)) => Response::error(status, &message),
            Err(_) => Response::error(503, "This list is kept on your server, which can't be reached right now."),
        }
    }

    /// Makes a list of a CBL file. What isn't in the library stays in it by name.
    pub(crate) fn import_list(&self, filename: &str, file: &[u8]) -> Response {
        let Some((name, mut entries)) = read_cbl(file).filter(|(_, entries)| !entries.is_empty()) else {
            return Response::error(422, "this isn't a CBL reading list, or it has no books");
        };
        if entries.len() > MOST_ENTRIES {
            return Response::error(422, "a reading list holds at most 5000 books");
        }
        self.match_entries(&mut entries, &self.books_by_id());
        let from_file = filename.rsplit('/').next().unwrap_or("").trim_end_matches(".cbl").trim().to_string();
        let name = [name, from_file].into_iter().find(|n| !n.is_empty()).unwrap_or_else(|| "Imported list".into());
        let name: String = name.chars().take(200).collect();
        self.create_list(&json!({"name": name, "entries": entries}))
    }
}

/// A ComicRack reading list's name and books.
fn read_cbl(file: &[u8]) -> Option<(String, Vec<ListEntry>)> {
    let xml = String::from_utf8_lossy(file);
    let mut reader = quick_xml::Reader::from_str(&xml);
    let (mut root, mut in_name, mut name, mut entries) = (false, false, String::new(), Vec::new());
    loop {
        match reader.read_event() {
            Ok(Event::Start(e) | Event::Empty(e)) => match e.local_name().as_ref() {
                b"ReadingList" => root = true,
                b"Name" => in_name = name.is_empty(),
                b"Book" => {
                    let a = attrs(&e);
                    let cut = |key: &str, most: usize| -> String {
                        a.get(key).map(|v| v.trim().chars().take(most).collect()).unwrap_or_default()
                    };
                    let entry = ListEntry {
                        series: cut("Series", 120),
                        number: cut("Number", 30),
                        volume: cut("Volume", 30),
                        year: cut("Year", 30),
                        ..ListEntry::default()
                    };
                    if !entry.series.is_empty() {
                        entries.push(entry);
                    }
                }
                _ => {}
            },
            Ok(Event::Text(t)) if in_name => name.push_str(&t.decode().unwrap_or_default()),
            Ok(Event::GeneralRef(r)) if in_name => name.push_str(&crate::util::entity(&r)),
            Ok(Event::End(_)) => in_name = false,
            Ok(Event::Eof) => return root.then(|| (name.trim().to_string(), entries)),
            Err(_) => return None,
            _ => {}
        }
    }
}
