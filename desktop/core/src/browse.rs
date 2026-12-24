//! The library beyond a list of books (backlog B10.1–B10.5): filters that combine, series,
//! what to read next, the home page's shelves, and names to browse by. The answers have
//! the server's shapes (server/internal/httpapi/series.go, shelves.go) and hold local and
//! server books alike.

use std::cmp::Ordering;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::PathBuf;

use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use crate::api::{Core, Response};
use crate::model::{Book, Kind, TERM_ROLES};
use crate::series::series_key;
use crate::store::{BookState, author_sort};
use crate::util::{percent_decode, query_pairs, sort_title};

/// How many books or series a home shelf shows.
const SHELF: usize = 20;

pub(crate) type Row = (Book, BookState);

/// What a view of the library is limited to: one of its folders, or a saved filter opened as
/// a library of its own (B17.10).
pub(crate) enum Scope {
    Folder(PathBuf),
    Filter { filters: Box<Filters>, within: Option<Box<Scope>> },
}

/// Before a saved filter's id, where a view has a folder's.
const FILTER: &str = "filter:";

/// A listing's filters, as its query has them.
#[derive(Clone, Default)]
pub(crate) struct Filters {
    q: HashMap<String, String>,
    terms: Vec<(String, String)>,
}

impl Filters {
    pub fn read(query: &str) -> Result<Self, Response> {
        let mut filters = Self { q: query_pairs(query), terms: Vec::new() };
        for pair in query.split('&') {
            let (role, name) = pair.split_once('=').unwrap_or((pair, ""));
            // `tag` was the desktop's own filter before roles, by any case.
            if TERM_ROLES.contains(&role) {
                let name = percent_decode(&name.replace('+', " "));
                if name.is_empty() || filters.terms.len() == 20 {
                    return Err(Response::error(
                        400,
                        "filters by a person or subject need a name, and there can be 20 of them",
                    ));
                }
                filters.terms.push((role.into(), name));
            }
        }
        let one_of = |key: &str, allowed: &[&str], message: &str| {
            if allowed.contains(&filters.get(key)) { Ok(()) } else { Err(Response::error(400, message)) }
        };
        one_of(
            "status",
            &["", "reading", "want", "finished", "stopped", "unread"],
            "status must be reading, want, finished, stopped or unread",
        )?;
        // Desktop: "computer" (files here, downloads included) or "server".
        one_of("source", &["", "computer", "server"], "source must be computer or server")?;
        one_of("kind", &["", "books", "comics", "manga"], "kind must be books, comics or manga")?;
        one_of(
            "format",
            &["", "epub", "pdf", "cbz", "cbr", "cb7", "cbt", "images", "comics"],
            "Choose a supported book format.",
        )?;
        one_of(
            "sort",
            &["", "recent", "added", "title", "author", "progress", "published", "grouped", "series", "started"],
            "sort must be recent, added, title, author, progress, published, grouped or series",
        )?;
        for key in ["yearFrom", "yearTo", "pagesMin", "pagesMax", "rating"] {
            if !filters.get(key).is_empty() && filters.number(key).is_none_or(|n| !(1..=1_000_000).contains(&n)) {
                return Err(Response::error(400, &format!("{key} must be a positive whole number")));
            }
        }
        // Comics from one decade or year, or undated ones (backlog-comics C3.1).
        let decade = filters.get("decade");
        if !matches!(decade, "" | "undated")
            && filters.number("decade").is_none_or(|d| !(1000..=2990).contains(&d) || d % 10 != 0)
        {
            return Err(Response::error(400, "decade must be a year ending in 0, such as 1960, or undated"));
        }
        if !filters.get("year").is_empty() && filters.number("year").is_none_or(|y| !(1000..=2999).contains(&y)) {
            return Err(Response::error(400, "year must be a year, such as 1964"));
        }
        Ok(filters)
    }

    pub fn get(&self, key: &str) -> &str {
        self.q.get(key).map(String::as_str).unwrap_or("")
    }

    /// The words searched for, taken out so the listing is by the other filters alone.
    pub fn take_query(&mut self) -> String {
        self.q.remove("q").unwrap_or_default()
    }

    fn number(&self, key: &str) -> Option<i64> {
        self.get(key).parse().ok()
    }

    /// `limit` and where to start: a cursor, or an offset.
    pub fn page(&self, most: usize) -> (usize, usize) {
        let limit = self.get("limit").parse().unwrap_or(most.min(50)).clamp(1, most);
        (limit, self.get("cursor").parse().or_else(|_| self.get("offset").parse()).unwrap_or(0))
    }

    fn matches(&self, core: &Core, b: &Book, st: &BookState, tags: &[String]) -> bool {
        let source = match self.get("source") {
            "computer" => !b.remote,
            "server" => b.remote || core.server.on_server(&b.id),
            _ => true,
        };
        let format = match self.get("format") {
            "" => true,
            "comics" => b.kind.is_comic(),
            "cbz" => b.kind == Kind::Cbz,
            "cbr" => b.kind == Kind::Cbr,
            "cb7" => b.kind == Kind::Cb7,
            "cbt" => b.kind == Kind::Cbt,
            "images" => b.kind == Kind::ImageFolder,
            other => b.kind.format() == other,
        };
        let status = match self.get("status") {
            "" => true,
            "unread" => unread(st),
            other => st.status == other,
        };
        let year = |key: &str, keep: fn(i64, i64) -> bool| {
            self.number(key).is_none_or(|want| b.year.is_some_and(|year| keep(year, want)))
        };
        let pages =
            |key: &str, keep: fn(i64, i64) -> bool| self.number(key).is_none_or(|want| keep(b.page_count as i64, want));
        let series = self.get("series").trim();
        let language = self.get("language").to_lowercase();
        let dated = match self.get("decade") {
            "" => true,
            "undated" => b.kind.is_comic() && b.year.is_none(),
            _ => {
                let from = self.number("decade").unwrap_or(0);
                b.kind.is_comic() && b.year.is_some_and(|y| (from..from + 10).contains(&y))
            }
        };
        source
            && format
            && status
            && dated
            && self.number("year").is_none_or(|y| b.kind.is_comic() && b.year == Some(y))
            && (self.get("library").is_empty() || self.number("library").is_some_and(|id| id != 0 && b.library_id == id))
            && (self.get("kind").is_empty() || b.library_kind == self.get("kind"))
            // A series by its record, or by name as an older saved search has it.
            && (series.is_empty()
                || (series == "none" && b.series_id.is_empty())
                || b.series_id == series || b.series.to_lowercase() == series.to_lowercase())
            && year("yearFrom", |year, from| year >= from)
            && year("yearTo", |year, to| year <= to)
            && pages("pagesMin", |pages, min| pages >= min)
            && pages("pagesMax", |pages, max| pages <= max)
            && self.number("rating").is_none_or(|min| rating(st) >= min)
            && (language.is_empty()
                || b.terms("language", &[]).iter().any(|has| {
                    has.strip_prefix(&language).is_some_and(|rest| rest.is_empty() || rest.starts_with('-'))
                }))
            && self.terms.iter().all(|(role, name)| {
                let same = |has: &String| has == name || role == "tag" && has.to_lowercase() == name.to_lowercase();
                b.terms(role, tags).iter().any(same)
            })
    }
}

pub(crate) fn unread(st: &BookState) -> bool {
    matches!(st.status.as_str(), "" | "want") && st.last_opened_at.is_none() && progression(st) == 0.0
}

pub(crate) fn rating(st: &BookState) -> i64 {
    st.diary.get("review/").and_then(|review| review.value["rating"].as_i64()).unwrap_or(0)
}

fn progression(st: &BookState) -> f64 {
    st.progress.as_ref().map_or(0.0, |p| p.total_progression)
}

fn title_key(b: &Book) -> String {
    if b.sort_title.is_empty() { b.title.to_lowercase() } else { b.sort_title.to_lowercase() }
}

/// Puts what has no number last.
fn number_order(a: Option<f64>, b: Option<f64>) -> Ordering {
    a.unwrap_or(f64::INFINITY).total_cmp(&b.unwrap_or(f64::INFINITY))
}

/// A series' reading order: its volumes, each before the chapters in it, then what's in
/// no volume, then specials.
fn series_order(a: &Book, b: &Book) -> Ordering {
    let undated = |x: &Book| (x.year.is_none(), x.year, x.month.unwrap_or(0));
    (a.special.cmp(&b.special))
        .then_with(|| number_order(a.volume, b.volume))
        .then_with(|| a.chapter.is_some().cmp(&b.chapter.is_some()))
        .then_with(|| number_order(a.series_index, b.series_index))
        .then_with(|| undated(a).cmp(&undated(b)))
        .then_with(|| title_key(a).cmp(&title_key(b)))
}

pub(crate) fn sort_rows(rows: &mut [Row], sort: &str) {
    match sort {
        "published" => rows.sort_by(|(a, _), (b, _)| {
            (a.year.is_none(), a.year, a.month.unwrap_or(0))
                .cmp(&(b.year.is_none(), b.year, b.month.unwrap_or(0)))
                .then_with(|| a.series.to_lowercase().cmp(&b.series.to_lowercase()))
                .then_with(|| number_order(a.series_index, b.series_index))
                .then_with(|| title_key(a).cmp(&title_key(b)))
        }),
        "grouped" => rows.sort_by(|(a, _), (b, _)| {
            (a.series.is_empty(), a.series.to_lowercase())
                .cmp(&(b.series.is_empty(), b.series.to_lowercase()))
                .then_with(|| number_order(a.series_index, b.series_index))
                .then_with(|| (a.year, a.month).cmp(&(b.year, b.month)))
                .then_with(|| title_key(a).cmp(&title_key(b)))
        }),
        "series" => rows.sort_by(|(a, _), (b, _)| series_order(a, b)),
        "added" => {
            rows.sort_by(|(a, _), (b, _)| b.added_at.cmp(&a.added_at).then_with(|| title_key(a).cmp(&title_key(b))))
        }
        "title" => rows.sort_by_cached_key(|(b, _)| title_key(b)),
        "author" => rows.sort_by_cached_key(|(b, _)| {
            // Whole numbers in thousandths sort as the numbers do.
            let index = (b.series_index.unwrap_or(0.0) * 1000.0) as i64;
            (author_sort(b).to_lowercase(), b.series.to_lowercase(), index, title_key(b))
        }),
        "progress" => rows.sort_by(|(a, sa), (b, sb)| {
            progression(sb).total_cmp(&progression(sa)).then_with(|| title_key(a).cmp(&title_key(b)))
        }),
        _ => rows.sort_by(|(a, sa), (b, sb)| {
            sb.last_opened_at
                .unwrap_or(0)
                .cmp(&sa.last_opened_at.unwrap_or(0))
                .then_with(|| b.added_at.cmp(&a.added_at))
                .then_with(|| title_key(a).cmp(&title_key(b)))
        }),
    }
}

/// The book to go on with, from books in reading order: the one opened last if it isn't
/// finished, else the first unfinished one after it, else the first unfinished one.
pub(crate) fn continue_with(books: &[Row]) -> Option<&Row> {
    let done = |(_, st): &&Row| !matches!(st.status.as_str(), "finished" | "stopped");
    let mut last = 0;
    for (i, (_, st)) in books.iter().enumerate() {
        if st.last_opened_at.is_some() && st.last_opened_at > books[last].1.last_opened_at {
            last = i;
        }
    }
    books[last.min(books.len())..].iter().find(done).or_else(|| books.iter().find(done))
}

/// The id of a series of books that are only on this computer.
fn local_series_id(folder: Option<&std::path::Path>, key: &str) -> String {
    let folder = folder.map(|f| f.to_string_lossy()).unwrap_or_default();
    format!("local-{}", &format!("{:x}", Sha256::digest(format!("{folder}\n{key}")))[..20])
}

/// A series with its books in reading order.
pub(crate) struct Group {
    id: String,
    name: String,
    books: Vec<Row>,
}

impl Group {
    fn finished(&self) -> usize {
        self.books.iter().filter(|(_, st)| st.status == "finished").count()
    }

    fn started(&self) -> usize {
        let open = |st: &BookState| {
            !matches!(st.status.as_str(), "finished" | "stopped")
                && (st.last_opened_at.is_some() || progression(st) > 0.0)
        };
        self.books.iter().filter(|(_, st)| open(st)).count()
    }

    fn progression(&self) -> f64 {
        let read = |st: &BookState| if st.status == "finished" { 1.0 } else { progression(st) };
        self.books.iter().map(|(_, st)| read(st)).sum::<f64>() / self.books.len().max(1) as f64
    }

    fn last_opened(&self) -> Option<i64> {
        self.books.iter().filter_map(|(_, st)| st.last_opened_at).max()
    }

    fn updated(&self) -> i64 {
        self.books.iter().map(|(b, _)| b.added_at).max().unwrap_or(0)
    }

    fn matches(&self, status: &str) -> bool {
        let finished = self.finished();
        match status {
            "reading" => finished < self.books.len() && (finished > 0 || self.started() > 0),
            "finished" => finished == self.books.len(),
            "want" => self.books.iter().any(|(_, st)| st.status == "want"),
            "stopped" => self.books.iter().any(|(_, st)| st.status == "stopped"),
            "unread" => finished == 0 && self.started() == 0,
            _ => true,
        }
    }
}

fn groups(rows: Vec<Row>) -> Vec<Group> {
    let mut by_id: BTreeMap<String, Vec<Row>> = BTreeMap::new();
    for row in rows.into_iter().filter(|(b, _)| !b.series_id.is_empty()) {
        by_id.entry(row.0.series_id.clone()).or_default().push(row);
    }
    by_id
        .into_iter()
        .map(|(id, mut books)| {
            sort_rows(&mut books, "series");
            // The name most of its books give it.
            let mut names: BTreeMap<&str, usize> = BTreeMap::new();
            for (b, _) in &books {
                *names.entry(&b.series).or_default() += 1;
            }
            let most = names.values().max().copied().unwrap_or(0);
            let name =
                names.into_iter().find(|(_, n)| *n == most).map(|(name, _)| name.to_string()).unwrap_or_default();
            Group { id, name, books }
        })
        .collect()
}

impl Core {
    /// Fills in the series of each book, its library's kind and the server's ids. The
    /// books of a folder share a series with those of the same series that the server has.
    pub(crate) fn join_series(&self, books: &mut [Book]) {
        let kinds = self.store.folder_kinds();
        let edited = self.store.overlays();
        let mut linked: HashMap<(Option<PathBuf>, String), String> = HashMap::new();
        self.server.with_catalog(|remote, libraries| {
            let library_kinds: HashMap<i64, &str> =
                libraries.iter().filter_map(|l| Some((l["id"].as_i64()?, l["kind"].as_str()?))).collect();
            for b in books.iter_mut() {
                let Some(summary) = remote.get(&b.id).map(|rb| &rb.summary) else { continue };
                if let Some(direction) = summary["readingDirection"].as_str() {
                    b.reading_direction = direction.into();
                }
                b.library_id = summary["libraryId"].as_i64().unwrap_or(0);
                b.library_kind = library_kinds.get(&b.library_id).copied().unwrap_or("").into();
                // An edit made here says where the book belongs on this computer.
                if !b.remote && edited.get(&b.local_id).is_some_and(|o| o.value.is_some()) {
                    continue;
                }
                b.series_id = summary["seriesId"].as_str().unwrap_or("").into();
                if b.series_id.is_empty() {
                    continue; // not in a series, or an older server
                }
                b.series = summary["series"].as_str().unwrap_or("").into();
                b.series_index = summary["seriesIndex"].as_f64();
                b.volume = summary["volume"].as_f64();
                b.chapter = summary["chapter"].as_f64();
                b.special = summary["special"] == true;
                if !b.remote {
                    linked.insert((b.folder.clone(), series_key(&b.series)), b.series_id.clone());
                }
            }
        });
        for b in books.iter_mut().filter(|b| b.library_kind.is_empty()) {
            b.library_kind = match b.folder.as_ref().and_then(|folder| kinds.get(folder)) {
                Some(kind) => kind.clone(),
                None if !b.kind.is_comic() => "books".into(),
                None if b.reading_direction == "rtl" => "manga".into(),
                None => "comics".into(),
            };
        }
        for b in books.iter_mut().filter(|b| b.series_id.is_empty() && !b.series.is_empty()) {
            let key = (b.folder.clone(), series_key(&b.series));
            b.series_id = match linked.get(&key) {
                Some(id) => id.clone(),
                None => local_series_id(b.folder.as_deref(), &key.1),
            };
        }
    }

    /// A book as a listing has it, with its series.
    pub(crate) fn listed(&self, id: &str) -> Option<Book> {
        self.all_books().into_iter().find(|b| b.id == id || b.local_id == id)
    }

    /// The books a listing's filters keep, each with its reading state.
    pub(crate) fn view_scope(&self, id: &str) -> Result<Option<Scope>, Response> {
        self.scope_within(id, 0)
    }

    fn scope_within(&self, id: &str, depth: usize) -> Result<Option<Scope>, Response> {
        let Some(filter) = id.strip_prefix(FILTER) else {
            return Ok(self.folder_scope(id)?.map(Scope::Folder));
        };
        let saved = self.store.item("filter", filter).filter(|item| !item.deleted());
        // A filter can be saved within another; two that name each other can't be followed.
        let Some(saved) = saved.filter(|_| depth < 4) else {
            return Err(Response::error(404, "This saved filter was deleted.").no_store());
        };
        let filters = Filters::read(saved.value["query"].as_str().unwrap_or_default())?;
        let within = self.scope_within(filters.get("folder"), depth + 1)?.map(Box::new);
        Ok(Some(Scope::Filter { filters: Box::new(filters), within }))
    }

    pub(crate) fn listing(&self, filters: &Filters) -> Result<Vec<Row>, Response> {
        let books = self.books_listed(self.view_scope(filters.get("folder"))?.as_ref());
        Ok(self.filtered(filters, &books))
    }

    pub(crate) fn filtered(&self, filters: &Filters, books: &[Book]) -> Vec<Row> {
        let collection = filters.get("collection");
        let members = (!collection.is_empty()).then(|| self.store.collections().remove(collection).unwrap_or_default());
        let words: Vec<String> = filters.get("q").to_lowercase().split_whitespace().map(String::from).collect();
        let overlays =
            if filters.terms.iter().any(|(role, _)| role == "tag") { self.store.overlays() } else { BTreeMap::new() };
        let states = self.store.states();
        books
            .iter()
            .filter(|b| members.as_ref().is_none_or(|members| members.contains_key(&b.id)))
            .filter(|b| {
                words.is_empty() || {
                    let hay = format!("{} {} {} {}", b.title, b.subtitle, b.authors.join(" "), b.series).to_lowercase();
                    words.iter().all(|w| hay.contains(w.as_str()))
                }
            })
            .filter_map(|b| {
                let st = states.get(&b.id).cloned().unwrap_or_default();
                let tags = overlays.get(&b.local_id).and_then(|o| o.value.as_ref()).map(|o| o.tags.as_slice());
                filters.matches(self, b, &st, tags.unwrap_or_default()).then(|| (b.clone(), st))
            })
            .collect()
    }

    pub(crate) fn list_books(&self, query: &str) -> Response {
        let filters = match Filters::read(query) {
            Ok(filters) => filters,
            Err(error) => return error,
        };
        let mut rows = match self.listing(&filters) {
            Ok(rows) => rows,
            Err(error) => return error,
        };
        sort_rows(&mut rows, filters.get("sort"));
        let (limit, offset) = filters.page(500);
        let total = rows.len();
        let items: Vec<Value> = rows.iter().skip(offset).take(limit).map(|(b, st)| self.summarize(b, st)).collect();
        let next = if offset + limit < total { (offset + limit).to_string() } else { String::new() };
        Response::json(&json!({"items": items, "total": total, "nextCursor": next})).no_store()
    }

    /// How many comics a listing holds in each decade, and how many are undated (C3.1).
    pub(crate) fn decades(&self, query: &str) -> Response {
        let rows = match Filters::read(query).and_then(|filters| self.listing(&filters)) {
            Ok(rows) => rows,
            Err(error) => return error,
        };
        let mut decades: BTreeMap<i64, usize> = BTreeMap::new();
        let mut undated = 0;
        for (book, _) in rows.iter().filter(|(b, _)| b.kind.is_comic()) {
            match book.year {
                Some(year) => *decades.entry(year.div_euclid(10) * 10).or_default() += 1,
                None => undated += 1,
            }
        }
        let decades: Vec<Value> =
            decades.into_iter().map(|(decade, count)| json!({"decade": decade, "count": count})).collect();
        Response::json(&json!({"decades": decades, "undated": undated})).no_store()
    }

    // --- series -------------------------------------------------------------------------

    fn summarize_series(&self, g: &Group) -> Value {
        let record = self.server.series_record(&g.id);
        let cover = g.books.iter().find(|(b, _)| b.has_cover).map(|(b, st)| self.summarize(b, st)["cover"].clone());
        let first = &g.books[0].0;
        let library = if first.library_id != 0 {
            self.server
                .libraries()
                .iter()
                .find(|l| l["id"].as_i64() == Some(first.library_id))
                .and_then(|l| l["name"].as_str().map(String::from))
                .unwrap_or_default()
        } else {
            let name = first.folder.as_ref().and_then(|f| f.file_name());
            name.map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "Opened files".into())
        };
        let years = g.books.iter().filter_map(|(b, _)| b.year);
        let direction = record["readingDirection"].as_str().map(String::from);
        let manga = first.library_kind == "manga" && first.kind.is_comic();
        let mut out = json!({
            "id": g.id, "name": record["name"].as_str().unwrap_or(&g.name), "libraryId": first.library_id,
            "library": library, "kind": first.library_kind, "books": g.books.len(), "finished": g.finished(),
            "started": g.started(), "progression": g.progression(), "updatedAt": g.updated() / 1000,
            "readingDirection": direction.unwrap_or_else(|| if manga { "rtl".into() } else { first.reading_direction.clone() }),
            "cover": cover,
        });
        if let (Some(from), Some(to)) = (years.clone().min(), years.max()) {
            (out["firstYear"], out["lastYear"]) = (json!(from), json!(to));
        }
        if let Some(opened) = g.last_opened() {
            out["lastOpenedAt"] = json!(opened / 1000);
            // Books that arrived since the reader last read or looked at the series.
            let since = opened.max(self.store.series_seen().get(&g.id).copied().unwrap_or(0));
            let new = |(b, st): &&Row| b.added_at > since && st.last_opened_at.is_none() && st.status.is_empty();
            let new = g.books.iter().filter(new).count();
            if new > 0 {
                out["new"] = json!(new);
            }
        }
        out
    }

    /// The series among the books a listing would show. The status is the series' own.
    fn series_of(&self, filters: &Filters, books: &[Book]) -> Vec<Group> {
        let mut any = filters.clone();
        let status = any.q.remove("status").unwrap_or_default();
        let mut found = groups(self.filtered(&any, books));
        found.retain(|g| g.matches(&status) && (filters.get("unread") != "1" || g.finished() < g.books.len()));
        let name = |g: &Group| sort_title(&g.name).to_lowercase();
        match filters.get("sort") {
            "title" => found.sort_by_cached_key(name),
            "added" => found.sort_by_cached_key(|g| (std::cmp::Reverse(g.updated()), name(g))),
            "author" => found
                .sort_by_cached_key(|g| (g.books.iter().map(|(b, _)| author_sort(b).to_lowercase()).min(), name(g))),
            "started" => found.sort_by_cached_key(|g| {
                let first = g.books.iter().filter_map(|(b, _)| b.year).min();
                (first.is_none(), first, name(g))
            }),
            "progress" => {
                found.sort_by(|a, b| b.progression().total_cmp(&a.progression()).then_with(|| name(a).cmp(&name(b))))
            }
            _ => {
                found.sort_by_cached_key(|g| (std::cmp::Reverse((g.last_opened().unwrap_or(0), g.updated())), name(g)))
            }
        }
        found
    }

    pub(crate) fn list_series(&self, query: &str) -> Response {
        let filters = match Filters::read(query) {
            Ok(filters) => filters,
            Err(error) => return error,
        };
        let books = match self.view_scope(filters.get("folder")) {
            Ok(scope) => self.books_listed(scope.as_ref()),
            Err(error) => return error,
        };
        let found = self.series_of(&filters, &books);
        // One-off comics are in no series, so a shelf of series says how many it leaves out.
        let others = self.filtered(&filters, &books).iter().filter(|(b, _)| b.series_id.is_empty()).count();
        let (limit, offset) = filters.page(500);
        let items: Vec<Value> = found.iter().skip(offset).take(limit).map(|g| self.summarize_series(g)).collect();
        let next = if offset + limit < found.len() { (offset + limit).to_string() } else { String::new() };
        Response::json(&json!({"items": items, "total": found.len(), "others": others, "nextCursor": next})).no_store()
    }

    fn series(&self, id: &str) -> Option<Group> {
        let states = self.store.states();
        let rows = self
            .books_listed(None)
            .into_iter()
            .filter(|b| b.series_id == id)
            .map(|b| {
                let st = states.get(&b.id).cloned().unwrap_or_default();
                (b, st)
            })
            .collect();
        groups(rows).pop()
    }

    fn describe_series(&self, g: &Group) -> Response {
        let mut out = self.summarize_series(g);
        let record = self.server.series_record(&g.id);
        if record.is_null() {
            out["server"] = json!(false);
        }
        let description = record["description"].as_str().filter(|d| !d.is_empty());
        let description = description.unwrap_or(&g.books[0].0.description);
        if !description.is_empty() {
            out["description"] = json!(description);
        }
        out["continue"] = continue_with(&g.books).map_or(Value::Null, |(b, st)| self.summarize(b, st));
        out["items"] = g.books.iter().map(|(b, st)| self.summarize(b, st)).collect();
        Response::json(&out).no_store()
    }

    pub(crate) fn series_detail(&self, id: &str) -> Response {
        let Some(group) = self.series(id) else { return Response::error(404, "not found") };
        let answer = self.describe_series(&group);
        let _ = self.store.see_series(id);
        answer
    }

    /// Marks all of a series read, or none of it.
    pub(crate) fn set_series_state(&self, id: &str, body: &Value) -> Response {
        let Some(group) = self.series(id) else { return Response::error(404, "not found") };
        let status = body["status"].as_str().unwrap_or("");
        if !matches!(status, "" | "finished" | "want") {
            return Response::error(400, "status must be finished, want or empty");
        }
        for (book, st) in &group.books {
            // Wanting a series leaves what's read or being read as it is.
            if st.status == status || status == "want" && !st.status.is_empty() {
                continue;
            }
            let answer = self.set_state(book, json!({"status": status}));
            if answer.status >= 400 {
                return answer;
            }
        }
        match self.series(id) {
            Some(group) => self.describe_series(&group),
            None => Response::error(404, "not found"),
        }
    }

    /// What to read after a book, in the order it was opened from (B10.2): the reading
    /// list, decade or year in the query, else its series.
    pub(crate) fn next_book(&self, id: &str, query: &str) -> Response {
        let filters = match Filters::read(query) {
            Ok(filters) => filters,
            Err(error) => return error,
        };
        let Some(this) = self.listed(id) else { return Response::error(404, "book not found") };
        let list = filters.get("list");
        let next = if !list.is_empty() {
            self.reading_list(list).and_then(|list| {
                let at = list.entries.iter().position(|e| e.book_id == this.id)?;
                list.entries[at + 1..].iter().find_map(|e| self.book(&e.book_id))
            })
        } else if !filters.get("decade").is_empty() || !filters.get("year").is_empty() {
            let mut filters = filters.clone();
            filters.q.remove("status"); // finishing a book takes it off its shelf
            let sort = if filters.get("sort") == "grouped" { "grouped" } else { "published" };
            match self.listing(&filters) {
                Ok(mut rows) => {
                    sort_rows(&mut rows, sort);
                    after(rows, &this.id)
                }
                Err(error) => return error,
            }
        } else {
            // Specials follow only specials, and a western comic's issues don't follow
            // its collected volumes, which hold the same story.
            self.series(&this.series_id).and_then(|g| after(g.books, &this.id)).filter(|next| {
                next.special == this.special
                    && (this.library_kind == "manga" || next.volume.is_none() == this.volume.is_none())
            })
        };
        let next = next.map(|b| self.summarize(&b, &self.store.state(&b.id)));
        Response::json(&json!({"next": next})).no_store()
    }

    // --- the home page (B10.3) ------------------------------------------------------------

    /// What to read next in each series that's partway through with no book open.
    fn on_deck(&self, books: &[Book]) -> Vec<Row> {
        let filters = Filters { q: HashMap::from([("status".into(), "reading".into())]), terms: Vec::new() };
        self.series_of(&filters, books)
            .into_iter()
            .filter(|g| g.finished() > 0 && g.started() == 0)
            .filter(|g| {
                let last = g.books.iter().filter(|(_, st)| st.last_opened_at.is_some());
                last.max_by_key(|(_, st)| st.last_opened_at).is_none_or(|(_, st)| st.status != "stopped")
            })
            .filter_map(|g| continue_with(&g.books).cloned())
            .take(SHELF)
            .collect()
    }

    pub(crate) fn home_shelves(&self) -> Response {
        let mut shelves: Vec<(String, String, String)> = [
            ("continue", "Continue reading", "status=reading"),
            ("ondeck", "On deck", ""),
            ("added", "Recently added", "sort=added"),
            ("updated", "Recently updated series", "sort=added&view=series"),
            ("want", "Want to read", "status=want"),
        ]
        .map(|(id, name, query)| (id.into(), name.into(), query.into()))
        .into();
        let mut pinned: Vec<_> =
            self.store.items().into_iter().filter(|i| i.kind == "filter" && i.value["pinned"] == true).collect();
        pinned.sort_by_key(|i| i.value["name"].as_str().unwrap_or("").to_lowercase());
        for filter in pinned {
            let mut query = filter.value["query"].as_str().unwrap_or("").to_string();
            if filter.value["series"] == true {
                query = format!("{query}&view=series").trim_start_matches('&').into();
            }
            let name = filter.value["name"].as_str().unwrap_or("").into();
            shelves.push((format!("filter:{}", filter.id), name, query));
        }
        let layout = self.store.item("shelves", "home").map(|i| i.value).unwrap_or_default();
        let names = |key: &str| -> Vec<String> {
            layout[key].as_array().into_iter().flatten().filter_map(|s| s.as_str().map(String::from)).collect()
        };
        // One that hasn't been placed comes after the shelf it follows by default.
        let mut order = names("order");
        for i in 0..shelves.len() {
            if !order.contains(&shelves[i].0) {
                let before = i.checked_sub(1).and_then(|before| order.iter().position(|id| *id == shelves[before].0));
                order.insert(before.map_or(0, |at| at + 1), shelves[i].0.clone());
            }
        }
        let hidden = names("hidden");
        let books = self.books_listed(None);
        let away: HashSet<i64> = (self.server.libraries().iter())
            .filter(|l| l["onHome"] == false)
            .filter_map(|l| l["id"].as_i64())
            .collect();
        let at_home: Vec<Book> = books.iter().filter(|b| !away.contains(&b.library_id)).cloned().collect();
        let mut seen = HashSet::new();
        let shelves: Vec<Value> = order
            .iter()
            .filter(|id| seen.insert(id.as_str()))
            .filter_map(|id| shelves.iter().find(|(known, ..)| known == id))
            .map(|(id, name, query)| {
                let mut shelf = json!({"id": id, "name": name, "query": query});
                if hidden.contains(id) {
                    shelf["hidden"] = json!(true);
                    return shelf;
                }
                let Ok(filters) = Filters::read(query) else { return shelf };
                let all = if matches!(id.as_str(), "added" | "updated" | "ondeck") { &at_home } else { &books };
                if id == "updated" || filters.get("view") == "series" {
                    let found = self.series_of(&filters, all);
                    shelf["series"] = found.iter().take(SHELF).map(|g| self.summarize_series(g)).collect();
                } else {
                    let rows = if id == "ondeck" {
                        self.on_deck(all)
                    } else {
                        let mut rows = self.filtered(&filters, all);
                        sort_rows(&mut rows, filters.get("sort"));
                        rows
                    };
                    shelf["books"] = rows.iter().take(SHELF).map(|(b, st)| self.summarize(b, st)).collect();
                }
                shelf
            })
            .collect();
        Response::json(&json!({"shelves": shelves})).no_store()
    }

    // --- names to browse by (B10.5) ---------------------------------------------------------

    pub(crate) fn browse(&self, role: &str, query: &str) -> Response {
        if role != "language" && !TERM_ROLES.contains(&role) {
            return Response::error(404, "not found");
        }
        let filters = match Filters::read(query) {
            Ok(filters) => filters,
            Err(error) => return error,
        };
        let rows = match self.listing(&filters) {
            Ok(rows) => rows,
            Err(error) => return error,
        };
        let overlays = self.store.overlays();
        let find = filters.get("find").trim().to_lowercase();
        let mut counts: BTreeMap<(String, String), usize> = BTreeMap::new();
        for (b, _) in &rows {
            let tags = overlays.get(&b.local_id).and_then(|o| o.value.as_ref()).map(|o| o.tags.as_slice());
            for name in b.terms(role, tags.unwrap_or_default()) {
                let key = name.to_lowercase();
                if find.is_empty() || key.starts_with(&find) || key.contains(&format!(" {find}")) {
                    *counts.entry((key, name)).or_default() += 1;
                }
            }
        }
        let (limit, offset) = filters.page(500);
        let items: Vec<Value> = counts
            .iter()
            .skip(offset)
            .take(limit)
            .map(|((_, name), books)| json!({"name": name, "books": books}))
            .collect();
        Response::json(&json!({"items": items, "total": counts.len()})).no_store()
    }
}

/// The book after `id` in a listing.
fn after(rows: Vec<Row>, id: &str) -> Option<Book> {
    let mut rows = rows.into_iter().map(|(b, _)| b).skip_while(|b| b.id != id);
    rows.next();
    rows.next()
}
