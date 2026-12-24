//! KOReader's progress sync (B12.2) for the books on this computer: the place an
//! e-reader sent to a KOReader sync server, and sending this computer's place there.
//!
//! - Nothing moves by itself: the reader chooses "Use this place" or "Send my place".
//! - Books are matched by KOReader's own hash of the file, so both need the same file.
//! - The server module (server/internal/koreader) reads places by the same rules, and
//!   design/koreader.json has the cases both are tested with.

use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::path::Path;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use md5::{Digest, Md5};
use quick_xml::Reader;
use quick_xml::events::Event;
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use ureq::Agent;

use crate::api::Response;
use crate::epub::Epub;
use crate::model::{Book, Kind};
use crate::opds::catalog_address;
use crate::remote::{address_label, device_name, network_message};
use crate::server::Secrets;
use crate::store::{Progress, Store};
use crate::util::{entity, mime_for, percent_decode};

/// The sync server in use. The password's MD5, which is all KOReader's protocol sends, is
/// in the keychain.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub(crate) struct Account {
    pub url: String,
    pub user: String,
}

fn hex(bytes: impl IntoIterator<Item = u8>) -> String {
    bytes.into_iter().map(|b| format!("{b:02x}")).collect()
}

/// KOReader's "binary" hash of a file: the MD5 of 1024 bytes at the start and at 1 KB,
/// 4 KB, 16 KB and so on, up to 1 GB.
fn digest(mut file: impl Read + Seek) -> io::Result<String> {
    let mut sum = Md5::new();
    for offset in std::iter::once(0).chain((0..=10).map(|i| 1024u64 << (2 * i))) {
        file.seek(SeekFrom::Start(offset))?;
        let mut block = Vec::with_capacity(1024);
        file.by_ref().take(1024).read_to_end(&mut block)?;
        if block.is_empty() {
            break;
        }
        sum.update(&block);
    }
    Ok(hex(sum.finalize()))
}

#[derive(Debug, PartialEq)]
struct Step {
    /// An element's name, or text().
    name: String,
    /// Among its siblings of that name, from 1.
    index: usize,
    /// Characters into the text.
    offset: usize,
}

/// A place in an EPUB: which file of the spine, and the way to it inside.
#[derive(Debug)]
struct Pointer {
    /// From 1, counting every page the spine lists.
    fragment: usize,
    steps: Vec<Step>,
}

/// Elements KOReader's engine adds while it lays a page out.
const BOXES: [&str; 7] = ["autoBoxing", "tabularBox", "rubyBox", "mathBox", "floatBox", "inlineBox", "pseudoElem"];

impl Pointer {
    /// Reads a place such as `/body/DocFragment[8]/body/div/p[12]/text().45`.
    fn parse(progress: &str) -> Option<Self> {
        static PATH: OnceLock<Regex> = OnceLock::new();
        static STEP: OnceLock<Regex> = OnceLock::new();
        let path = PATH.get_or_init(|| {
            Regex::new(r"^/body(?:\[1\])?/DocFragment(?:\[([0-9]{1,6})\])?(/.*|\.[0-9]+)?$").expect("a valid pattern")
        });
        let step = STEP.get_or_init(|| {
            Regex::new(r"^([A-Za-z][0-9A-Za-z_:.-]*?|text\(\))(?:\[([0-9]{1,6})\])?(?:\.([0-9]{1,9}))?$")
                .expect("a valid pattern")
        });
        if progress.len() > 4096 {
            return None;
        }
        let found = path.captures(progress)?;
        let number =
            |m: Option<regex::Match>, missing: usize| m.and_then(|m| m.as_str().parse().ok()).unwrap_or(missing);
        let fragment = number(found.get(1), 1);
        if fragment < 1 {
            return None;
        }
        let mut steps = Vec::new();
        let rest = found.get(2).and_then(|m| m.as_str().strip_prefix('/')).unwrap_or_default();
        for (i, part) in rest.split('/').enumerate() {
            let Some(s) = step.captures(part) else { break }; // as near as it can be followed
            let name = &s[1];
            if (i == 0 && name == "body") || BOXES.contains(&name) {
                continue;
            }
            steps.push(Step { name: name.to_lowercase(), index: number(s.get(2), 1), offset: number(s.get(3), 0) });
        }
        Some(Self { fragment, steps })
    }

    /// How far into a page's text it is, from 0 to 1, counting characters that aren't
    /// spaces. A step that isn't there leaves it at the last one that is.
    fn progression(&self, markup: &str) -> f64 {
        let (mut matched, mut at) = (0, 0);
        let count = walk(markup, |path, text, before| {
            let depth = path.len();
            if depth <= matched {
                matched = self.steps.len(); // the last element on the way is behind
            }
            if depth != matched + 1 || matched >= self.steps.len() {
                return;
            }
            let (step, (name, index)) = (&self.steps[matched], &path[matched]);
            if step.name != *name || step.index != *index {
                return;
            }
            at = before + text.map_or(0, |t| letters(&t.chars().take(step.offset).collect::<String>()));
            // Nothing is inside a text.
            matched = if text.is_some() { self.steps.len() } else { matched + 1 };
        });
        if count == 0 { 0.0 } else { at as f64 / count as f64 }
    }
}

/// The start of the text that's `progression` into a page, as KOReader writes places.
fn pointer(markup: &str, fragment: usize, progression: f64) -> String {
    let total = walk(markup, |_, _, _| {});
    let target = progression.clamp(0.0, 1.0) * total as f64;
    let mut place = format!("/body/DocFragment[{fragment}]/body");
    walk(markup, |path, text, before| {
        if text.is_some() && before as f64 <= target {
            let steps: String = path.iter().map(|(name, index)| format!("/{name}[{index}]")).collect();
            place = format!("/body/DocFragment[{fragment}]/body{steps}.0");
        }
    });
    place
}

fn letters(s: &str) -> usize {
    s.chars().filter(|c| !c.is_whitespace()).count()
}

/// Visits a page's elements and texts in order, each with the way to it from `<body>` and
/// how many letters come before it. Returns how many there are in all.
fn walk(markup: &str, mut visit: impl FnMut(&[(String, usize)], Option<&str>, usize)) -> usize {
    #[derive(Default)]
    struct Element {
        seen: std::collections::HashMap<String, usize>,
        texts: usize,
    }
    let mut reader = Reader::from_str(markup);
    reader.config_mut().check_end_names = false;
    reader.config_mut().allow_unmatched_ends = true;
    let mut open: Vec<Element> = Vec::new(); // from body
    let mut path: Vec<(String, usize)> = Vec::new(); // from inside body
    let mut hidden: Option<String> = None;
    let mut text = String::new();
    let mut count = 0;
    loop {
        let event = reader.read_event();
        // Entities come as events of their own, between the pieces of one text.
        match &event {
            Ok(Event::Text(t)) => {
                text.push_str(&String::from_utf8_lossy(t));
                continue;
            }
            Ok(Event::CData(t)) => {
                text.push_str(&String::from_utf8_lossy(t));
                continue;
            }
            Ok(Event::GeneralRef(r)) => {
                let known = entity(r);
                // A letter of an entity that isn't known here still counts as one.
                text.push_str(if known.is_empty() { "\u{fffd}" } else { &known });
                continue;
            }
            _ => {}
        }
        let said = std::mem::take(&mut text);
        let n = letters(&said);
        if n > 0
            && hidden.is_none()
            && let Some(parent) = open.last_mut()
        {
            parent.texts += 1;
            path.push(("text()".into(), parent.texts));
            visit(&path, Some(&said), count);
            path.pop();
            count += n;
        }
        match event {
            Ok(Event::Start(e)) | Ok(Event::Empty(e)) if hidden.is_some() => drop(e),
            Ok(ref event @ (Event::Start(ref e) | Event::Empty(ref e))) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                let empty = matches!(event, Event::Empty(_));
                let Some(parent) = open.last_mut() else {
                    if name == "body" && !empty {
                        open.push(Element::default());
                    }
                    continue;
                };
                let index = parent.seen.entry(name.clone()).or_default();
                *index += 1;
                path.push((name.clone(), *index));
                visit(&path, None, count);
                if empty {
                    path.pop();
                    continue;
                }
                open.push(Element::default());
                if name == "script" || name == "style" {
                    hidden = Some(name);
                }
            }
            Ok(Event::End(e)) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                if hidden.as_ref().is_some_and(|h| *h != name) {
                    continue;
                }
                hidden = None;
                // An element left open is closed by its parent's end.
                if let Some(i) = path.iter().rposition(|(n, _)| *n == name) {
                    path.truncate(i);
                    open.truncate(i + 1);
                } else if name == "body" {
                    path.clear();
                    open.clear();
                }
            }
            Ok(Event::Eof) | Err(_) => return count,
            _ => {}
        }
    }
}

/// A place as the reader opens it.
fn locator(href: &str, kind: &str, position: usize, progression: f64, total: f64) -> Value {
    json!({"href": href, "type": kind, "locations": {
        "position": position, "progression": progression, "totalProgression": total.clamp(0.0, 1.0),
    }})
}

/// Where KOReader's `progress` is in a book, else how far through it `percentage` is.
fn place(book: &Book, epub: Option<&Epub>, progress: &str, percentage: f64) -> Option<Value> {
    let Some(epub) = epub else {
        let pages = if book.pages.is_empty() { book.page_count } else { book.pages.len() };
        let page = match (progress.parse::<usize>(), pages) {
            // A PDF's pages aren't counted until it's first opened.
            (Ok(page), 0) => page.max(1),
            (Err(_), 0) => return None,
            (Ok(page), _) => page.clamp(1, pages),
            (Err(_), _) => ((percentage * pages as f64).round() as usize).clamp(1, pages),
        };
        let total = if pages == 0 { percentage } else { page as f64 / pages as f64 };
        if book.kind == Kind::Pdf {
            let mut l = locator("publication.pdf", "application/pdf", page, 0.0, total);
            l["locations"]["fragments"] = json!([format!("page={page}")]);
            return Some(l);
        }
        let name = &book.pages.get(page - 1)?.name;
        let kind = Some(mime_for(name)).filter(|m| m.starts_with("image/")).unwrap_or("image/png");
        return Some(locator(name, kind, page, 0.0, total));
    };
    let spine = &epub.meta.spine;
    let named = Pointer::parse(progress).and_then(|p| {
        let href = epub.pages.get(p.fragment - 1)?;
        let i = spine.iter().position(|s| percent_decode(&s.href) == *href)?;
        let markup = epub.read(href).ok().flatten().unwrap_or_default();
        Some((i, p.progression(&String::from_utf8_lossy(&markup))))
    });
    let (index, progression) = named.or_else(|| {
        // Only how far through the book is known.
        let mut left = percentage * epub.meta.page_count as f64;
        for (i, s) in spine.iter().enumerate() {
            if left < s.positions as f64 || i + 1 == spine.len() {
                return Some((i, (left / s.positions.max(1) as f64).min(1.0)));
            }
            left -= s.positions as f64;
        }
        None
    })?;
    let start: usize = spine[..index].iter().map(|s| s.positions).sum();
    let n = spine[index].positions;
    let into = progression * n as f64;
    Some(locator(
        &spine[index].href,
        "application/xhtml+xml",
        start + 1 + (into as usize).min(n.saturating_sub(1)),
        progression,
        (start as f64 + into) / epub.meta.page_count.max(1) as f64,
    ))
}

/// A saved place as KOReader writes it.
fn progress_of(epub: Option<&Epub>, saved: &Progress) -> Option<String> {
    let Some(epub) = epub else {
        return saved.locator["locations"]["position"].as_u64().map(|page| page.to_string());
    };
    let href = percent_decode(saved.locator["href"].as_str()?.split('#').next()?);
    let fragment = epub.pages.iter().position(|p| *p == href)? + 1;
    let markup = epub.read(&href).ok()??;
    let progression = saved.locator["locations"]["progression"].as_f64().unwrap_or_default();
    Some(pointer(&String::from_utf8_lossy(&markup), fragment, progression))
}

const KEY: &str = "koreader";
const MAX_ANSWER: u64 = 64 << 10;

pub(crate) struct Koreader {
    secrets: Arc<dyn Secrets>,
    /// The password's MD5 for this run only, when the keychain can't keep it.
    session: Mutex<Option<String>>,
}

impl Koreader {
    pub(crate) fn new(secrets: Arc<dyn Secrets>) -> Self {
        Self { secrets, session: Mutex::default() }
    }

    fn held(&self) -> std::sync::MutexGuard<'_, Option<String>> {
        self.session.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// The sync server in use, for Settings.
    pub(crate) fn account(&self, store: &Store) -> Response {
        let account = store.koreader().map(|a| {
            json!({
                "url": a.url, "user": a.user, "address": address_label(&a.url),
                // The keychain couldn't keep the password: it's asked for again after a restart.
                "passwordUntilQuit": self.held().is_some(),
            })
        });
        Response::json(&json!({ "account": account })).no_store()
    }

    /// Signs in, or makes an account first with `create`: `{url, user, password, create?}`.
    pub(crate) fn sign_in(&self, store: &Store, body: &Value) -> Response {
        let text = |key: &str| body[key].as_str().unwrap_or_default();
        let url = match catalog_address(text("url")) {
            Ok(url) => url.to_string().trim_end_matches('/').to_string(),
            Err(message) => {
                let message = message
                    .replace(
                        "the catalog's address, such as https://example.org/opds",
                        "the sync server's address, such as https://sync.example.org",
                    )
                    .replace("catalogs", "sync servers");
                return Response::error(400, &message).no_store();
            }
        };
        let (user, password) = (text("user").trim().to_string(), text("password"));
        // The name and password travel in headers.
        if user.is_empty() || password.is_empty() || user.len() > 200 || user.chars().any(char::is_control) {
            return Response::error(400, "Enter your user name and password for the sync server.").no_store();
        }
        let key = hex(Md5::digest(password.as_bytes()));
        let account = Account { url, user };
        if body["create"].as_bool().unwrap_or(false)
            && let Err(e) =
                call(&account, None, "POST", "/users/create", Some(&json!({"username": account.user, "password": key})))
        {
            return Response::error(502, &e.message(&account)).no_store();
        }
        if let Err(e) = call(&account, Some(&key), "GET", "/users/auth", None) {
            // Not 401: from the app's own API that means its session ended (web/src/api.ts).
            return Response::error(if e == Failure::SignIn { 403 } else { 502 }, &e.message(&account)).no_store();
        }
        if let Err(error) = store.set_koreader(Some(account)) {
            return Response::error(507, &error).no_store();
        }
        *self.held() = self.secrets.set(KEY, &key).is_err().then_some(key);
        self.account(store)
    }

    pub(crate) fn sign_out(&self, store: &Store) -> Response {
        if let Err(error) = store.set_koreader(None) {
            return Response::error(507, &error).no_store();
        }
        self.secrets.delete(KEY);
        *self.held() = None;
        self.account(store)
    }

    /// Where KOReader was in a book on this computer: `{place, server}`.
    pub(crate) fn place(&self, store: &Store, book: &Book, epub: Option<&Epub>) -> Response {
        let Some(account) = store.koreader() else {
            return Response::json(&json!({"place": null})).no_store();
        };
        // The file read here, then the original of a converted book, where only how far
        // through it is known. An issue of an archive of several has no file of its own.
        let read = if book.part.is_empty() { store.readable(book).ok() } else { None };
        let mut newest: Option<(i64, Value)> = None;
        let mut files = Vec::new();
        if let Some(read) = read {
            files.push((read.clone(), true));
            if read != book.path {
                files.push((book.path.clone(), false));
            }
        }
        let mut hashed = false;
        for (path, same) in files {
            let Some(document) = file_digest(&path) else { continue };
            hashed = true;
            let found = match self.send(&account, "GET", &format!("/syncs/progress/{document}"), None) {
                Ok(found) => found,
                Err(e) => return Response::error(503, &e.message(&account)).no_store(),
            };
            let Some(percentage) = found["percentage"].as_f64().filter(|p| (0.0..=1.0).contains(p)) else { continue };
            let progress = match &found["progress"] {
                Value::String(s) if same => s.clone(),
                Value::Number(n) if same => n.to_string(),
                _ => String::new(),
            };
            let at = found["timestamp"].as_i64().unwrap_or_default().saturating_mul(1000);
            if newest.as_ref().is_some_and(|(newer, _)| *newer >= at) {
                continue;
            }
            if let Some(locator) = place(book, epub, &progress, percentage) {
                let device: String = found["device"].as_str().unwrap_or_default().chars().take(100).collect();
                newest = Some((
                    at,
                    json!({"device": device, "updatedAt": at, "percentage": percentage, "locator": locator}),
                ));
            }
        }
        let mut out = json!({"place": newest.map(|(_, place)| place)});
        if hashed {
            out["server"] = json!(address_label(&account.url));
        }
        Response::json(&out).no_store()
    }

    /// Sends the saved place in a book on this computer.
    pub(crate) fn send_place(&self, store: &Store, book: &Book, epub: Option<&Epub>) -> Response {
        let Some(account) = store.koreader() else {
            return Response::error(409, "Choose a KOReader sync server in Settings first.").no_store();
        };
        if !book.part.is_empty() || store.readable(book).is_ok_and(|read| read != book.path) {
            return Response::error(422, "KOReader reads this file differently, so its places don't match.").no_store();
        }
        let Some(saved) = store.state(&book.id).progress else {
            return Response::error(409, "Read some of this book first.").no_store();
        };
        let (Some(document), Some(progress)) = (file_digest(&book.path), progress_of(epub, &saved)) else {
            return Response::error(422, "Your place in this file couldn't be read.").no_store();
        };
        let device = device_name();
        let body = json!({
            "document": document,
            "progress": progress,
            "percentage": saved.total_progression,
            "device_id": hex(Md5::digest(format!("{device}\n{}", store.data_dir().display()).as_bytes())),
            "device": device,
        });
        match self.send(&account, "PUT", "/syncs/progress", Some(&body)) {
            Ok(_) => self.place(store, book, epub),
            Err(e) => Response::error(503, &e.message(&account)).no_store(),
        }
    }

    fn send(&self, account: &Account, method: &str, path: &str, body: Option<&Value>) -> Result<Value, Failure> {
        let held = self.held().clone();
        let key = held.or_else(|| self.secrets.get(KEY)).ok_or(Failure::SignIn)?;
        call(account, Some(&key), method, path, body)
    }
}

fn file_digest(path: &Path) -> Option<String> {
    if !path.is_file() {
        return None;
    }
    digest(File::open(path).ok()?).ok()
}

#[derive(Debug, PartialEq)]
enum Failure {
    Network(String),
    SignIn,
    /// Its message, or its status.
    Said(String),
}

impl Failure {
    fn message(&self, account: &Account) -> String {
        match self {
            Failure::Network(e) => network_message(e),
            Failure::SignIn => {
                format!(
                    "{} didn't accept the user name and password. Check them in Settings.",
                    address_label(&account.url)
                )
            }
            Failure::Said(what) => format!("{} answered: {what}", address_label(&account.url)),
        }
    }
}

/// One request to a sync server. Redirects aren't followed: the password goes with it.
fn call(
    account: &Account,
    key: Option<&str>,
    method: &str,
    path: &str,
    body: Option<&Value>,
) -> Result<Value, Failure> {
    static AGENT: OnceLock<Agent> = OnceLock::new();
    let agent = AGENT.get_or_init(|| {
        Agent::config_builder()
            .http_status_as_error(false)
            .max_redirects(0)
            .timeout_connect(Some(Duration::from_secs(5)))
            .timeout_global(Some(Duration::from_secs(15)))
            .user_agent(concat!("MonterreyDesktop/", env!("CARGO_PKG_VERSION")))
            .build()
            .into()
    });
    let failed = |e: String| Failure::Network(e.chars().take(160).collect());
    let mut request = ureq::http::Request::builder()
        .method(method)
        .uri(format!("{}{path}", account.url))
        .header("Accept", "application/vnd.koreader.v1+json");
    if let Some(key) = key {
        request = request.header("x-auth-user", &account.user).header("x-auth-key", key);
    }
    let bytes = body.map(|b| b.to_string().into_bytes()).unwrap_or_default();
    let result = if body.is_some() {
        agent.run(request.header("Content-Type", "application/json").body(bytes).map_err(|e| failed(e.to_string()))?)
    } else {
        agent.run(request.body(()).map_err(|e| failed(e.to_string()))?)
    };
    let mut answer = result.map_err(|e| failed(e.to_string()))?;
    let status = answer.status().as_u16();
    let bytes = answer.body_mut().with_config().limit(MAX_ANSWER).read_to_vec().map_err(|e| failed(e.to_string()))?;
    let value: Value = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
    match status {
        200..300 if value.is_object() => Ok(value),
        200..300 => Err(Failure::Said("this isn't a KOReader sync server".into())),
        401 | 403 => Err(Failure::SignIn),
        _ => Err(Failure::Said(match value["message"].as_str() {
            Some(message) => message.chars().take(200).collect(),
            None => format!("error {status}"),
        })),
    }
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;

    use super::*;

    #[test]
    fn follows_the_shared_cases() {
        let spec: Value = serde_json::from_str(include_str!("../../../design/koreader.json")).unwrap();
        for case in spec["digests"].as_array().unwrap() {
            let size = case["size"].as_u64().unwrap();
            let bytes: Vec<u8> = (0..size).map(|i| ((i * 31 + i / 1024) % 251) as u8).collect();
            assert_eq!(digest(Cursor::new(bytes)).unwrap(), case["md5"].as_str().unwrap(), "{size} bytes");
        }
        let document = |case: &Value| spec["documents"][case["document"].as_str().unwrap()].as_str().unwrap();
        for case in spec["places"].as_array().unwrap() {
            let said = case["progress"].as_str().unwrap();
            let p = Pointer::parse(said).unwrap_or_else(|| panic!("{said} isn't read"));
            assert_eq!(p.fragment as u64, case["fragment"].as_u64().unwrap(), "{said}");
            let at = p.progression(document(case));
            assert!((at - case["progression"].as_f64().unwrap()).abs() < 1e-6, "{said}: {at}");
        }
        for said in spec["notPlaces"].as_array().unwrap() {
            assert!(Pointer::parse(said.as_str().unwrap()).is_none(), "{said}");
        }
        for case in spec["pointers"].as_array().unwrap() {
            let fragment = case["fragment"].as_u64().unwrap() as usize;
            let said = pointer(document(case), fragment, case["progression"].as_f64().unwrap());
            assert_eq!(said, case["progress"].as_str().unwrap());
        }
    }
}
