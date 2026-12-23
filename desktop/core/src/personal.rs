//! What a reader keeps for themselves, in state.json (backlog B10.3–B10.9): saved
//! filters, shelves, goals, reviews, the times they read a book, time spent reading,
//! and reading lists. The rules are the server's (server/internal/store/diary.go).

use super::{BookState, StateFile, Store, SyncItem};
use crate::catalog::Versioned;
use crate::util::{now_ms, query_pairs};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;

/// How soon after marking a book finished or stopped a change back means it was a slip,
/// and not another reading.
const CHANGED_MIND: i64 = 3_600_000;
/// A session is told to the server again as it grows, for two days at most.
const SESSION_GROWS: i64 = 2;

/// Something kept that isn't about one book. A deleted one stays as `{"deleted":true}`.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct UserItem {
    pub kind: String,
    pub id: String,
    pub updated_at: i64,
    pub value: Value,
}

impl UserItem {
    pub fn deleted(&self) -> bool {
        self.value["deleted"] == true
    }

    /// A filter by one of this computer's folders, which means nothing to a server.
    pub fn only_here(&self) -> bool {
        self.value["query"].as_str().is_some_and(|query| {
            let query = crate::util::query_pairs(query);
            query.contains_key("folder") || query.contains_key("source")
        })
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct ListEntry {
    pub book_id: String,
    /// What a book that isn't in the library is looked for by.
    pub series: String,
    pub number: String,
    pub volume: String,
    pub year: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct List {
    pub id: String,
    pub name: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub description: String,
    pub entries: Vec<ListEntry>,
    pub updated_at: i64,
    /// Set for a list kept on the server.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub owner: String,
    pub mine: bool,
    pub shared: bool,
}

/// Time spent reading a book on one day, and how much of it the server has.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Session {
    pub book_id: String,
    pub day: String,
    pub seconds: i64,
    pub pages: i64,
    #[serde(skip_serializing_if = "is_zero")]
    pub sent_seconds: i64,
    #[serde(skip_serializing_if = "is_zero")]
    pub sent_pages: i64,
}

fn is_zero(n: &i64) -> bool {
    *n == 0
}

/// An id a client makes, as the server takes them.
pub(crate) fn valid_id(id: &str) -> bool {
    (1..=80).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}

/// One time through a book, in Unix milliseconds. One without an end is under way.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Reading {
    deleted: bool,
    #[serde(skip_serializing_if = "is_zero")]
    started_at: i64,
    #[serde(skip_serializing_if = "is_zero")]
    finished_at: i64,
    #[serde(skip_serializing_if = "is_zero")]
    stopped_at: i64,
}

impl Reading {
    fn end(&self) -> i64 {
        self.finished_at.max(self.stopped_at)
    }
}

fn last_reading(state: &BookState) -> Option<(String, Reading)> {
    state
        .diary
        .values()
        .filter(|item| item.kind == "reading")
        .filter_map(|item| Some((item, serde_json::from_value::<Reading>(item.value.clone()).ok()?)))
        .filter(|(_, r)| !r.deleted)
        .max_by_key(|(item, r)| (if r.end() == 0 { i64::MAX } else { r.end() }, item.seq))
        .map(|(item, r)| (item.id.clone(), r))
}

/// Where a change to a book's state starts or ends a reading: the reading to save.
fn reading_after(was: &BookState, now: &BookState, at: i64) -> Option<(Option<String>, Reading)> {
    let ended = |status: &str| matches!(status, "finished" | "stopped");
    let read_at = |s: &BookState| s.progress.as_ref().map_or(0, |p| p.progress_updated_at);
    let read = read_at(now) > read_at(was);
    // Only opening a book, even one read before, isn't reading it: a page has to turn.
    let opened = now.last_opened_at > was.last_opened_at;
    if was.status == now.status && (!read || ended(&now.status)) {
        return None;
    }
    let last = last_reading(now);
    if !ended(&now.status) {
        if let Some((id, mut last)) = last.filter(|(_, last)| last.end() != 0) {
            if ended(&was.status) && at - last.end() < CHANGED_MIND {
                (last.finished_at, last.stopped_at) = (0, 0);
                last.deleted = last.started_at == 0;
                return Some((Some(id), last));
            }
            if at <= last.end() {
                return None;
            }
        } else if last_reading(now).is_some() {
            return None; // under way
        }
        return (read || now.status == "reading" && !opened)
            .then(|| (None, Reading { started_at: at, ..Reading::default() }));
    }
    let (id, mut reading) = match last {
        Some((id, last)) if last.end() == 0 => (Some(id), last),
        // Finished after all, or stopped after all.
        Some((id, last)) if ended(&was.status) => (Some(id), Reading { finished_at: 0, stopped_at: 0, ..last }),
        // Marked without a page being read: there's no reading to date.
        Some(_) => return None,
        None if was.last_opened_at.is_none() && was.progress.is_none() => return None,
        None => (None, Reading::default()),
    };
    if now.status == "finished" {
        reading.finished_at = at
    } else {
        reading.stopped_at = at
    }
    Some((id, reading))
}

/// Records where the change of a book's state from `was` starts or ends a reading.
pub(super) fn keep_diary(s: &mut StateFile, book: &str, was: &BookState, at: i64) {
    let Some(st) = s.books.get(book) else { return };
    let Some((id, reading)) = reading_after(was, st, at) else { return };
    let Ok(value) = serde_json::to_value(reading) else { return };
    save_diary(s, book, "reading", &id.unwrap_or_else(crate::util::random_id), at, value);
}

fn save_diary(s: &mut StateFile, book: &str, kind: &str, id: &str, at: i64, value: Value) -> SyncItem {
    s.seq += 1;
    let item = SyncItem { seq: s.seq, book_id: book.into(), kind: kind.into(), id: id.into(), updated_at: at, value };
    let diary = &mut s.books.entry(book.to_string()).or_default().diary;
    let key = format!("{kind}/{id}");
    // What the reader changes here is newer than what was worked out from the same page.
    if diary.get(&key).is_none_or(|old| old.updated_at <= at) {
        diary.insert(key.clone(), item);
    }
    diary[&key].clone()
}

/// The newer of each mark, review and reading wins. `book` files them under another book.
pub(super) fn merge_items(
    items: &mut BTreeMap<String, SyncItem>,
    incoming: BTreeMap<String, SyncItem>,
    book: Option<&str>,
) {
    for (key, mut item) in incoming {
        if items.get(&key).is_none_or(|old| old.updated_at < item.updated_at) {
            if let Some(book) = book {
                item.book_id = book.into();
            }
            items.insert(key, item);
        }
    }
}

/// Files what's kept about a book under its server's id.
pub(super) fn relabel(state: &mut StateFile, from: &str, to: &str) {
    if let Some(origin) = state.origins.remove(from) {
        state.origins.entry(to.into()).or_insert(origin);
    }
    for session in state.sessions.values_mut().filter(|s| s.book_id == from) {
        session.book_id = to.into();
    }
    for entry in state.lists.values_mut().flat_map(|l| &mut l.entries).filter(|e| e.book_id == from) {
        entry.book_id = to.into();
    }
}

/// Adds what a backup has.
pub(super) fn merge(
    current: &mut StateFile,
    items: BTreeMap<String, UserItem>,
    lists: BTreeMap<String, List>,
    sessions: BTreeMap<String, Session>,
    seen: BTreeMap<String, i64>,
) {
    for (key, item) in items {
        if current.items.get(&key).is_none_or(|old| old.updated_at < item.updated_at) {
            current.items.insert(key, item);
        }
    }
    for (id, list) in lists {
        if current.lists.get(&id).is_none_or(|old| old.updated_at < list.updated_at) {
            current.lists.insert(id, list);
        }
    }
    for (id, session) in sessions {
        if current.sessions.get(&id).is_none_or(|old| old.seconds < session.seconds) {
            current.sessions.insert(id, session);
        }
    }
    for (id, at) in seen {
        let had = current.series_seen.entry(id).or_default();
        *had = (*had).max(at);
    }
}

/// A saved search of an older Monterrey Desktop as a listing's query: its shelf was a tab.
fn search_query(old: &str) -> String {
    let mut pairs: Vec<(String, String)> = query_pairs(old).into_iter().collect();
    pairs.sort();
    pairs
        .into_iter()
        .filter_map(|(key, value)| match key.as_str() {
            "shelf" if matches!(value.as_str(), "reading" | "want" | "finished") => Some(("status".into(), value)),
            "shelf" => None,
            _ => Some((key, value)),
        })
        .map(|(key, value)| format!("{key}={}", crate::util::encode_query(&value)))
        .collect::<Vec<_>>()
        .join("&")
}

impl Store {
    // --- saved filters, shelves, the order of collections, goals ------------------------

    /// Everything kept, deletions too.
    pub(crate) fn items(&self) -> Vec<UserItem> {
        self.state.lock().map(|s| s.items.values().cloned().collect()).unwrap_or_default()
    }

    pub(crate) fn item(&self, kind: &str, id: &str) -> Option<UserItem> {
        self.state.lock().ok()?.items.get(&format!("{kind}/{id}")).filter(|i| !i.deleted()).cloned()
    }

    /// Saves items unless a newer edit of one is here. Returns whether any was.
    pub(crate) fn put_items(&self, items: Vec<UserItem>) -> Result<bool, String> {
        let newer = |s: &StateFile, item: &UserItem| {
            s.items.get(&format!("{}/{}", item.kind, item.id)).is_none_or(|old| old.updated_at < item.updated_at)
        };
        if !self.state.lock().is_ok_and(|s| items.iter().any(|item| newer(&s, item))) {
            return Ok(false);
        }
        self.update_state(|s| {
            for item in items {
                if newer(s, &item) {
                    s.items.insert(format!("{}/{}", item.kind, item.id), item);
                }
            }
            true
        })
    }

    /// Puts the items of the account that's now in use in place of the last one's, which
    /// it returns (B12.5). A filter by one of this computer's folders stays.
    pub(crate) fn swap_items(&self, items: Vec<UserItem>) -> Result<Vec<UserItem>, String> {
        self.update_state(|s| {
            let (stay, leave): (BTreeMap<_, _>, _) =
                std::mem::take(&mut s.items).into_iter().partition(|(_, item)| item.only_here());
            s.items = stay;
            s.items.extend(items.into_iter().map(|item| (format!("{}/{}", item.kind, item.id), item)));
            leave.into_values().collect()
        })
    }

    /// Makes saved filters of the searches an older version saved, once.
    pub(super) fn keep_searches(&self) {
        let saved: Vec<(String, Versioned<Option<String>>)> =
            self.library.lock().map(|l| l.saved_searches.clone().into_iter().collect()).unwrap_or_default();
        let items = saved
            .into_iter()
            .filter_map(|(name, saved)| {
                let id = format!("search-{}", &format!("{:x}", Sha256::digest(&name))[..16]);
                let query = search_query(&saved.value?);
                let name: String = name.chars().take(80).collect();
                let value = json!({"name": name, "query": query, "series": false, "pinned": false});
                Some(UserItem { kind: "filter".into(), id, updated_at: saved.updated_at.max(1), value })
            })
            .collect();
        let _ = self.put_items(items);
    }

    // --- the diary ----------------------------------------------------------------------

    /// Saves a review or a reading unless a newer edit is here; returns the one kept.
    pub(crate) fn put_diary(
        &self,
        book: &str,
        kind: &str,
        id: &str,
        at: i64,
        value: Value,
    ) -> Result<SyncItem, String> {
        self.update_state(|s| save_diary(s, book, kind, id, at, value))
    }

    // --- time spent reading -------------------------------------------------------------

    pub(crate) fn sessions(&self) -> BTreeMap<String, Session> {
        self.state.lock().map(|s| s.sessions.clone()).unwrap_or_default()
    }

    /// Records a session, or its growth.
    pub(crate) fn put_session(&self, id: &str, book: &str, day: &str, seconds: i64, pages: i64) -> Result<(), String> {
        self.update_state(|s| {
            let had = s.sessions.entry(id.to_string()).or_default();
            had.book_id = book.into();
            had.day = day.into();
            had.seconds = had.seconds.max(seconds);
            had.pages = had.pages.max(pages);
        })
    }

    /// Notes what of a session the server has now. Returns the seconds and pages it didn't.
    pub(crate) fn session_sent(&self, id: &str, seconds: i64, pages: i64) -> Result<(i64, i64), String> {
        self.update_state(|s| {
            let Some(had) = s.sessions.get_mut(id) else { return (0, 0) };
            let new = ((seconds - had.sent_seconds).max(0), (pages - had.sent_pages).max(0));
            had.sent_seconds += new.0;
            had.sent_pages += new.1;
            new
        })
    }

    /// Forgets sessions the server's own list has and that can't grow any more.
    pub(crate) fn drop_sent_sessions(&self) -> Result<(), String> {
        let oldest = (chrono::Local::now().date_naive() - chrono::Days::new(SESSION_GROWS as u64)).to_string();
        let done = |x: &Session| x.sent_seconds >= x.seconds && x.sent_pages >= x.pages && x.day < oldest;
        if !self.sessions().values().any(done) {
            return Ok(());
        }
        self.update_state(|s| s.sessions.retain(|_, x| !done(x)))
    }

    // --- series and collections -----------------------------------------------------------

    pub(crate) fn series_seen(&self) -> BTreeMap<String, i64> {
        self.state.lock().map(|s| s.series_seen.clone()).unwrap_or_default()
    }

    pub(crate) fn see_series(&self, id: &str) -> Result<(), String> {
        self.update_state(|s| {
            s.series_seen.insert(id.into(), now_ms());
        })
    }

    /// Moves a collection's books to another name, or takes them all out of it when `to`
    /// is empty. Returns the changes, each a book, a name and whether it left.
    pub(crate) fn rename_collection(&self, from: &str, to: &str) -> Result<Vec<(String, String, bool, i64)>, String> {
        self.update_state(|s| {
            let mut changes = Vec::new();
            for (book, at) in s.collections.get(from).cloned().unwrap_or_default() {
                let left = s.collection_deletions.get(to).and_then(|c| c.get(&book)).copied().unwrap_or(0);
                let at = now_ms().max(at + 1).max(left + 1);
                changes.push((book.clone(), from.to_string(), true, at));
                if !to.is_empty() {
                    changes.push((book, to.to_string(), false, at));
                }
            }
            for (book, name, deleted, at) in &changes {
                super::backup::merge_collection(s, name.clone(), book.clone(), *deleted, *at);
            }
            changes
        })
    }

    // --- reading lists --------------------------------------------------------------------

    pub(crate) fn lists(&self) -> Vec<List> {
        self.state.lock().map(|s| s.lists.values().cloned().collect()).unwrap_or_default()
    }

    pub(crate) fn list(&self, id: &str) -> Option<List> {
        self.state.lock().ok()?.lists.get(id).cloned()
    }

    pub(crate) fn put_list(&self, list: List) -> Result<(), String> {
        self.update_state(|s| {
            s.lists.insert(list.id.clone(), list);
        })
    }

    pub(crate) fn remove_list(&self, id: &str) -> Result<bool, String> {
        self.update_state(|s| s.lists.remove(id).is_some())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::Progress;

    const DAY: i64 = 24 * 3_600_000;

    /// The same story as the server's TestDiaryAndStopped.
    #[test]
    fn readings_start_and_end_as_on_the_server() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path().join("data"), dir.path().join("cache"));
        let progress = |at: i64, how: f64| {
            let p = Progress {
                locator: json!({"href": "1"}),
                total_progression: how,
                progress_updated_at: at,
                ..Progress::default()
            };
            store.set_progress("b", p, true).unwrap();
        };
        let state = |at: i64, status: Option<&str>, opened: bool| {
            store.set_status("b", status, opened, at, true).unwrap();
        };
        let expect = |what: &str, want: &[(i64, i64, i64)]| {
            let mut got: Vec<(i64, i64, i64)> = store
                .state("b")
                .diary
                .values()
                .map(|i| serde_json::from_value::<Reading>(i.value.clone()).unwrap())
                .filter(|r| !r.deleted)
                .map(|r| (r.started_at, r.finished_at, r.stopped_at))
                .collect();
            got.sort();
            assert_eq!(got, want, "{what}");
        };
        let base = 1_000 * DAY;
        state(base, None, true);
        expect("only opened", &[]);
        progress(base + 1, 0.1);
        progress(base + DAY, 0.5);
        expect("begun", &[(base + 1, 0, 0)]);
        state(base + 2 * DAY, Some("finished"), false);
        let first = (base + 1, base + 2 * DAY, 0);
        expect("finished", &[first]);
        progress(base + 3 * DAY, 0.2);
        expect("a late position from another device", &[first]);
        state(base + 4 * DAY, Some("reading"), true);
        expect("only opened again", &[first]);
        state(base + 5 * DAY, Some("finished"), false);
        expect("finished again without a page being read", &[first]);
        state(base + 10 * DAY, Some("reading"), false);
        expect("read again", &[first, (base + 10 * DAY, 0, 0)]);
        state(base + 11 * DAY, Some("stopped"), false);
        expect("stopped", &[first, (base + 10 * DAY, 0, base + 11 * DAY)]);
        state(base + 11 * DAY + 60_000, None, true);
        assert_eq!(store.state("b").status, "reading");
        expect("taken up again", &[first, (base + 10 * DAY, 0, 0)]);
    }

    #[test]
    fn an_old_saved_search_becomes_a_filter() {
        assert_eq!(search_query("shelf=reading&sort=title&q=two words"), "q=two%20words&status=reading&sort=title");
        assert_eq!(search_query("shelf=all&tag=art"), "tag=art");
    }
}
