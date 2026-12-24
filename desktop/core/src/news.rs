//! News as a book (B17.11): a feed its reader subscribed to becomes an EPUB of what is new in
//! it, every day or every week, and a few past issues are kept. Only the feed itself is
//! asked for. Pictures are left out, since each would tell another site what is being read.

use std::collections::BTreeSet;
use std::fs;
use std::io::Read;
use std::path::PathBuf;
use std::sync::{LazyLock, Mutex, MutexGuard, OnceLock};
use std::time::Duration;

use chrono::{DateTime, Local, NaiveDate, TimeZone};
use dom_query::Document;
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use url::Url;

use crate::api::{Core, Response};
use crate::catalog::Overlay;
use crate::epub::decode_markup;
use crate::file_details::{Element, inside};
use crate::textbook::{self, Chapter, TextBook};
use crate::util::now_ms;

/// The issues' folder and the list of subscriptions, in the data folder (storage.rs counts both).
const FILES: [&str; 2] = ["news", "news.json"];
const FEED_LIMIT: u64 = 8 << 20;
const FIRST_ISSUE: usize = 30;
const LARGEST_ISSUE: usize = 100;
const SEEN: usize = 2000;
const RETRY: i64 = 60 * 60 * 1000;
const UNREACHABLE: &str = "The feed couldn’t be reached. Check its address and your connection.";
const NO_FEED: &str = "There is no feed at this address.";
const GONE: &str = "This subscription was removed.";

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Issue {
    book: String,
    number: u32,
    title: String,
    at: i64,
    file: String,
}

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Feed {
    id: String,
    url: String,
    title: String,
    /// Days between issues: 1 or 7.
    every: u32,
    /// How many issues stay.
    keep: usize,
    /// When it was last read, and last asked for.
    read_at: i64,
    tried_at: i64,
    error: String,
    number: u32,
    issues: Vec<Issue>,
    /// Articles that were in an issue, or in the feed before the first one, oldest first.
    seen: Vec<String>,
}

pub(crate) struct News {
    file: PathBuf,
    folder: PathBuf,
    feeds: Mutex<Vec<Feed>>,
    /// One issue is made at a time.
    busy: Mutex<()>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

impl News {
    pub(crate) fn new(data: &std::path::Path) -> Self {
        let file = data.join(FILES[1]);
        let feeds = fs::read(&file).ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default();
        Self { file, folder: data.join(FILES[0]), feeds: Mutex::new(feeds), busy: Mutex::new(()) }
    }

    fn update<T>(&self, change: impl FnOnce(&mut Vec<Feed>) -> T) -> Result<T, String> {
        let mut feeds = lock(&self.feeds);
        let mut next = feeds.clone();
        let out = change(&mut next);
        let save = || -> std::io::Result<()> {
            let folder = self.file.parent().unwrap_or(&self.file);
            fs::create_dir_all(folder)?;
            let mut new = tempfile::NamedTempFile::new_in(folder)?;
            serde_json::to_writer(&mut new, &next)?;
            new.persist(&self.file)?;
            Ok(())
        };
        save().map_err(|e| format!("Your subscriptions couldn’t be saved: {e}"))?;
        *feeds = next;
        Ok(out)
    }

    fn get(&self, id: &str) -> Option<Feed> {
        lock(&self.feeds).iter().find(|f| f.id == id).cloned()
    }
}

fn day(at: i64) -> NaiveDate {
    Local.timestamp_millis_opt(at).single().unwrap_or_default().date_naive()
}

/// Whether the next issue should be made: on another day, or a week later. A feed that
/// couldn't be read is tried again after an hour.
fn due(feed: &Feed, now: i64) -> bool {
    let waited = (day(now) - day(feed.read_at)).num_days();
    (waited >= i64::from(feed.every) || waited < 0) && !(0..RETRY).contains(&(now - feed.tried_at))
}

struct Article {
    key: String,
    title: String,
    author: String,
    link: String,
    date: Option<NaiveDate>,
    html: String,
}

fn words(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// A title may have markup in it, escaped once more than the rest.
fn title_of(text: &str) -> String {
    if text.contains(['<', '&']) { words(&Document::from(text).text()) } else { words(text) }
}

fn web(link: &str, base: &Url) -> Option<Url> {
    base.join(link.trim()).ok().filter(|url| matches!(url.scheme(), "http" | "https"))
}

fn escape(text: &str) -> String {
    quick_xml::escape::escape(text).into_owned()
}

/// Reads RSS (0.9 to 2.0) and Atom. Gives the feed's title, its language and its articles.
fn parse(xml: &str, base: &Url) -> Option<(String, String, Vec<Article>)> {
    // What holds the title; in RSS 1.0 the articles are beside it.
    let channel = inside(xml, "channel").or_else(|| inside(xml, "feed"))?.items;
    let first = |of: &[Element], names: &[&str]| -> String {
        let found = names.iter().find_map(|name| of.iter().find(|e| e.name == *name && !e.text.trim().is_empty()));
        found.map(|e| e.text.trim().to_owned()).unwrap_or_default()
    };
    let title = title_of(&first(&channel, &["title"]));
    let language = first(&channel, &["language"]);
    let is_article = |e: &&Element| e.name == "item" || e.name == "entry";
    let beside = if channel.iter().any(|e| is_article(&e)) { None } else { inside(xml, "RDF") };
    let items = beside.as_ref().map_or(&channel, |all| &all.items);
    let mut articles = Vec::new();
    for item in items.iter().filter(is_article) {
        let xml = &xml[item.all.clone()];
        let Some(parts) = inside(xml, &item.name) else { continue };
        let parts = parts.items;
        // Atom's own words can be XHTML elements instead of text.
        let body = |name: &str| {
            parts.iter().filter(|e| e.name == name).find_map(|e| {
                let kind = e.attrs.get("type").map_or("", String::as_str);
                let html = match kind {
                    "xhtml" => xml[e.inner.clone()].to_owned(),
                    "text" => escape(&e.text),
                    _ => e.text.clone(),
                };
                (!html.trim().is_empty()).then_some(html)
            })
        };
        let link = parts
            .iter()
            .filter(|e| e.name == "link")
            .filter(|e| e.attrs.get("rel").is_none_or(|rel| rel == "alternate"))
            .map(|e| e.attrs.get("href").unwrap_or(&e.text))
            .find_map(|link| web(link, base).filter(|_| !link.trim().is_empty()))
            .map(String::from)
            .unwrap_or_default();
        let author = parts.iter().find(|e| e.name == "author").and_then(|e| inside(&xml[e.all.clone()], "author"));
        let author = author.map(|a| first(&a.items, &["name"])).unwrap_or_default();
        let author = if author.is_empty() { first(&parts, &["creator", "author"]) } else { author };
        let date = first(&parts, &["pubDate", "published", "date", "updated"]);
        let date = DateTime::parse_from_rfc3339(&date).or_else(|_| DateTime::parse_from_rfc2822(&date)).ok();
        let title = title_of(&first(&parts, &["title"]));
        let key = [first(&parts, &["guid", "id"]), link.clone(), title.clone()].into_iter().find(|k| !k.is_empty());
        let Some(key) = key else { continue };
        articles.push(Article {
            key: format!("{:x}", Sha256::digest(key.as_bytes()))[..20].to_owned(),
            title,
            author: words(&author),
            link,
            date: date.map(|d| d.with_timezone(&Local).date_naive()),
            html: ["encoded", "content", "description", "summary"].iter().find_map(|n| body(n)).unwrap_or_default(),
        });
    }
    Some((title, language, articles))
}

fn long_date(date: NaiveDate) -> String {
    date.format("%-d %B %Y").to_string()
}

/// One article as a chapter: its text as the reader of web pages takes it, without pictures,
/// scripts and styles.
fn chapter(article: &Article) -> Chapter {
    static SPLIT: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r##" href="c[0-9]+\.xhtml#"##).expect("a valid pattern"));
    let title = if article.title.is_empty() { "Untitled" } else { &article.title };
    let mut about: Vec<String> = Vec::new();
    about.extend((!article.author.is_empty()).then(|| article.author.clone()));
    about.extend(article.date.map(long_date));
    let mut page = String::new();
    if !about.is_empty() {
        page += &format!("<p><em>{}</em></p>\n", escape(&about.join(" · ")));
    }
    let end = article.html.len().min(2 << 20);
    page += &article.html[..article.html.floor_char_boundary(end)];
    let mut html = format!("<h1>{}</h1>\n", escape(title));
    if let Ok(read) = textbook::read("article.html", page.as_bytes(), &|_| None) {
        for part in read.chapters {
            // It stays in one file, so its links to itself lead there.
            html += &SPLIT.replace_all(&part.html, " href=\"#");
        }
    }
    if !article.link.is_empty() {
        html += &format!("<p><a href=\"{}\">Read it on the web</a></p>\n", escape(&article.link));
    }
    Chapter { title: title.to_owned(), html }
}

/// Reads the feed at an address, or the one that a web page there names.
fn fetch(address: &str) -> Result<(Url, String), String> {
    static AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    let agent = AGENT.get_or_init(|| {
        ureq::Agent::config_builder()
            .max_redirects(5)
            .timeout_connect(Some(Duration::from_secs(10)))
            .timeout_global(Some(Duration::from_secs(60)))
            .user_agent(concat!("MonterreyDesktop/", env!("CARGO_PKG_VERSION")))
            .build()
            .into()
    });
    let get = |url: &Url| -> Result<(Url, String), String> {
        use ureq::ResponseExt;
        let accept = "application/rss+xml, application/atom+xml, application/xml;q=0.9, text/html;q=0.5, */*;q=0.1";
        let answer = agent.get(url.as_str()).header("Accept", accept).call().map_err(|error| match error {
            ureq::Error::StatusCode(404 | 410) => NO_FEED.to_owned(),
            ureq::Error::StatusCode(status) => format!("The site answered with an error ({status})."),
            _ => UNREACHABLE.to_owned(),
        })?;
        let at = Url::parse(&answer.get_uri().to_string()).unwrap_or_else(|_| url.clone());
        let mut data = Vec::new();
        answer.into_body().into_reader().take(FEED_LIMIT + 1).read_to_end(&mut data).map_err(|_| UNREACHABLE)?;
        if data.len() as u64 > FEED_LIMIT {
            return Err("The feed is larger than 8 MB.".into());
        }
        Ok((at, decode_markup(data)))
    };
    let (url, text) = get(&Url::parse(address).map_err(|_| NO_FEED)?)?;
    if parse(&text, &url).is_some() {
        return Ok((url, text));
    }
    let named = Document::from(text.as_str()).select("link[rel~=alternate][href]").iter().find_map(|link| {
        let kind = link.attr("type")?.to_lowercase();
        let feed = kind.starts_with("application/rss+xml") || kind.starts_with("application/atom+xml");
        web(&link.attr("href")?, &url).filter(|_| feed)
    });
    get(&named.ok_or(NO_FEED)?)
}

/// The address as typed, made whole.
fn address(typed: &str) -> Result<String, String> {
    let typed = typed.trim();
    let typed = typed.strip_prefix("feed://").unwrap_or(typed);
    let whole = if typed.contains("://") { typed.to_owned() } else { format!("https://{typed}") };
    let url = Url::parse(&whole).ok().filter(|u| matches!(u.scheme(), "http" | "https") && u.has_host());
    let url =
        url.filter(|_| !typed.is_empty() && whole.len() <= 2000).ok_or("Type the address of a feed or a website.")?;
    if !url.username().is_empty() || url.password().is_some() {
        return Err("A feed with a sign-in can’t be used here.".into());
    }
    Ok(url.into())
}

fn schedule(body: &Value) -> Result<(u32, usize), String> {
    let every = match body["every"].as_str() {
        Some("day") => 1,
        Some("week") => 7,
        _ => return Err("Choose every day or every week.".into()),
    };
    let keep = body["keep"].as_u64().filter(|n| (1..=30).contains(n)).ok_or("Keep between 1 and 30 issues.")?;
    Ok((every, keep as usize))
}

impl Core {
    pub(crate) fn news(&self) -> Response {
        let feeds: Vec<Value> = lock(&self.news.feeds)
            .iter()
            .map(|f| {
                let issues = f.issues.iter().rev().filter(|i| self.store.book(&i.book).is_some());
                json!({
                    "id": f.id, "url": f.url, "title": f.title, "every": if f.every == 7 { "week" } else { "day" },
                    "keep": f.keep, "readAt": f.read_at, "error": f.error,
                    "issues": issues.map(|i| json!({"book": i.book, "title": i.title, "at": i.at})).collect::<Vec<_>>(),
                })
            })
            .collect();
        Response::json(&json!({"feeds": feeds})).no_store()
    }

    fn news_answer(&self, done: Result<(), String>) -> Response {
        match done {
            Ok(()) => self.news(),
            Err(why) if why == GONE => Response::error(404, &why).no_store(),
            Err(why) => Response::error(422, &why).no_store(),
        }
    }

    /// `POST /api/local/news`: subscribes, and makes the first issue.
    pub(crate) fn subscribe(&self, body: &Value) -> Response {
        self.news_answer((|| {
            let (every, keep) = schedule(body)?;
            let typed = address(body["url"].as_str().unwrap_or_default())?;
            let (url, text) = fetch(&typed)?;
            let url = String::from(url);
            let id = format!("{:x}", Sha256::digest(url.as_bytes()))[..16].to_owned();
            if self.news.get(&id).is_some() {
                return Err("You subscribe to this feed already.".into());
            }
            let feed = Feed { id: id.clone(), url, every, keep, ..Feed::default() };
            self.news.update(|feeds| feeds.push(feed))?;
            let made = self.issue(&id, &text);
            if made.is_err() {
                self.news.update(|feeds| feeds.retain(|f| f.id != id))?;
            }
            made.map(|_| ())
        })())
    }

    pub(crate) fn change_subscription(&self, id: &str, body: &Value) -> Response {
        self.news_answer((|| {
            let (every, keep) = schedule(body)?;
            let found = self.news.update(|feeds| {
                feeds.iter_mut().find(|f| f.id == id).map(|f| (f.every, f.keep) = (every, keep)).is_some()
            })?;
            if !found {
                return Err(GONE.into());
            }
            self.drop_issues(id)
        })())
    }

    /// `DELETE`: no more issues. Those there are stay as books.
    pub(crate) fn unsubscribe(&self, id: &str) -> Response {
        self.news_answer(self.news.update(|feeds| feeds.retain(|f| f.id != id)))
    }

    /// `POST …/now`: looks for something new at once.
    pub(crate) fn news_now(&self, id: &str) -> Response {
        self.news_answer(self.read_feed(id).map(|_| ()))
    }

    /// Makes the issues that are due, and says whether there are new ones. The app calls it
    /// from time to time.
    pub fn make_news(&self) -> bool {
        if self.store.profile().blocked() {
            return false;
        }
        let due: Vec<String> =
            lock(&self.news.feeds).iter().filter(|f| due(f, now_ms())).map(|f| f.id.clone()).collect();
        due.iter().filter(|id| self.read_feed(id).unwrap_or(false)).count() > 0
    }

    fn read_feed(&self, id: &str) -> Result<bool, String> {
        let feed = self.news.get(id).ok_or(GONE)?;
        let made = fetch(&feed.url).and_then(|(_, text)| self.issue(id, &text));
        self.news.update(|feeds| {
            if let Some(f) = feeds.iter_mut().find(|f| f.id == id) {
                f.tried_at = now_ms();
                f.error = made.as_ref().err().cloned().unwrap_or_default();
            }
        })?;
        made
    }

    /// Makes a book of the articles that are new. False when there are none.
    fn issue(&self, id: &str, text: &str) -> Result<bool, String> {
        let _one = lock(&self.news.busy);
        let mut feed = self.news.get(id).ok_or(GONE)?;
        let base = Url::parse(&feed.url).map_err(|_| NO_FEED)?;
        let (title, language, articles) = parse(text, &base).ok_or(NO_FEED)?;
        feed.title = if title.is_empty() { base.host_str().unwrap_or("News").to_owned() } else { title };
        let seen: BTreeSet<&str> = feed.seen.iter().map(String::as_str).collect();
        let mut keys = BTreeSet::new();
        let new: Vec<&Article> =
            articles.iter().filter(|a| !seen.contains(a.key.as_str()) && keys.insert(a.key.as_str())).collect();
        let most = if feed.number == 0 { FIRST_ISSUE } else { LARGEST_ISSUE };
        let now = now_ms();
        if feed.number == 0 && new.is_empty() {
            return Err("This feed has no articles yet.".into());
        }
        if !new.is_empty() {
            feed.number += 1;
            let name = format!("{}, {}", feed.title, long_date(day(now)));
            let language = language.split(['-', '_']).next().unwrap_or_default().to_lowercase();
            let book = TextBook {
                title: name.clone(),
                author: feed.title.clone(),
                language: if (2..=3).contains(&language.len()) { language } else { String::new() },
                chapters: new.iter().take(most).map(|a| chapter(a)).collect(),
                images: Vec::new(),
            };
            let folder = self.news.folder.join(id);
            fs::create_dir_all(&folder).map_err(|e| e.to_string())?;
            let file = format!("{} {}.epub", day(now), feed.number);
            let mut out = tempfile::NamedTempFile::new_in(&folder).map_err(|e| e.to_string())?;
            book.write_epub(&mut out, &format!("urn:cafe:news:{id}:{}", feed.number))?;
            let path = folder.join(&file);
            out.persist(&path).map_err(|e| e.to_string())?;
            let added = self.store.add_file(&path, None)?;
            let details = Overlay {
                title: name.clone(),
                authors: vec![feed.title.clone()],
                series: feed.title.clone(),
                series_index: Some(f64::from(feed.number)),
                tags: vec!["News".into()],
                cover: None,
            };
            self.store.set_overlay(&added, Some(details))?;
            feed.issues.push(Issue { book: added, number: feed.number, title: name, at: now, file });
        }
        let new: Vec<String> = new.iter().map(|a| a.key.clone()).collect();
        let any = !new.is_empty();
        feed.seen.extend(new);
        feed.seen.drain(..feed.seen.len().saturating_sub(SEEN));
        (feed.read_at, feed.error) = (now, String::new());
        self.news.update(|feeds| {
            if let Some(f) = feeds.iter_mut().find(|f| f.id == id) {
                // The schedule may have changed in the meantime.
                (feed.every, feed.keep) = (f.every, f.keep);
                *f = feed;
            }
        })?;
        self.drop_issues(id)?;
        Ok(any)
    }

    /// Deletes the oldest issues over the number to keep. One that is being read, or has
    /// highlights or notes, stays until that changes.
    fn drop_issues(&self, id: &str) -> Result<(), String> {
        let feed = self.news.get(id).ok_or(GONE)?;
        let held = |issue: &Issue| {
            let Some(book) = self.store.book(&issue.book) else { return false };
            let state = self.store.state(book.server_id.as_deref().unwrap_or(&book.id));
            let marked = state.highlights.values().chain(state.marks.values()).any(|i| i.value["deleted"] != true);
            marked || state.status == "reading"
        };
        let over = feed.issues.len().saturating_sub(feed.keep);
        let mut gone = Vec::new();
        for issue in feed.issues.iter().take(over).filter(|issue| !held(issue)) {
            let path = self.news.folder.join(id).join(&issue.file);
            // Only the file made here; its reader may have put another in the book's place.
            if self.store.book(&issue.book).is_some_and(|b| Some(&b.path) == path.canonicalize().ok().as_ref()) {
                self.store.remove_book(&issue.book)?;
                self.store.forget_overlay(&issue.book)?;
            }
            let _ = fs::remove_file(path);
            gone.push(issue.number);
        }
        if gone.is_empty() {
            return Ok(());
        }
        self.news.update(|feeds| {
            if let Some(f) = feeds.iter_mut().find(|f| f.id == id) {
                f.issues.retain(|i| !gone.contains(&i.number));
            }
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn base() -> Url {
        Url::parse("https://news.example/feed").unwrap()
    }

    #[test]
    fn feeds_of_each_kind() {
        let rss = r#"<?xml version="1.0"?><rss version="2.0" xmlns:content="c" xmlns:dc="d" xmlns:media="m"><channel>
            <title>The &amp;amp; Daily</title><language>en-GB</language><image><title>Logo</title></image>
            <item><title>One</title><link>/one</link><guid>1</guid><dc:creator>Ann</dc:creator><media:content url="x"/>
              <pubDate>Tue, 22 Dec 2026 12:00:00 GMT</pubDate><description>Short</description>
              <content:encoded><![CDATA[<p onclick="x()">Long <b>text</b><script>bad()</script><img src="https://t.example/p.gif" alt="A cat"></p>]]></content:encoded></item>
            <item><description>No name or address</description></item>
            <item><title>Two</title><link>javascript:alert(1)</link><description>&lt;p&gt;Escaped &amp;amp; fine&lt;/p&gt;</description></item></channel></rss>"#;
        let (title, language, found) = parse(rss, &base()).unwrap();
        assert_eq!((title.as_str(), language.as_str(), found.len()), ("The & Daily", "en-GB", 2));
        assert_eq!((found[0].link.as_str(), found[0].author.as_str()), ("https://news.example/one", "Ann"));
        assert_eq!(found[0].date, NaiveDate::from_ymd_opt(2026, 12, 22));
        let html = chapter(&found[0]).html;
        assert!(html.contains("Long <b>text</b>") && html.contains("Ann · 22 December 2026"), "{html}");
        assert!(!html.contains("script") && !html.contains("t.example") && !html.contains("onclick"), "{html}");
        assert_eq!(found[1].link, "");
        assert!(chapter(&found[1]).html.contains("Escaped &amp; fine"));

        let atom = r##"<feed xmlns="http://www.w3.org/2005/Atom"><title type="text">Blog</title>
            <entry><id>urn:1</id><title>Post</title><link rel="self" href="/self"/><link href="/post"/><author><name>Bo</name></author>
              <updated>2026-12-23T10:00:00Z</updated><content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><h2>A</h2><p>x <a href="#b">to b</a></p><h2 id="b">B</h2><p>y</p></div></content></entry></feed>"##;
        let (title, _, found) = parse(atom, &base()).unwrap();
        assert_eq!(
            (title.as_str(), found[0].link.as_str(), found[0].author.as_str()),
            ("Blog", "https://news.example/post", "Bo")
        );
        let html = chapter(&found[0]).html;
        assert!(html.contains("<a href=\"#b\">to b</a>") && html.contains("id=\"b\""), "{html}");

        let rdf = r#"<rdf:RDF xmlns:rdf="r" xmlns="http://purl.org/rss/1.0/"><channel><title>Old</title></channel><item><title>I</title><link>http://a.example/1</link></item></rdf:RDF>"#;
        let (title, _, found) = parse(rdf, &base()).unwrap();
        assert_eq!((title.as_str(), found.len()), ("Old", 1));
        assert!(parse("<html><head><title>x</title></head></html>", &base()).is_none());
        assert!(parse("nothing", &base()).is_none());
    }

    #[test]
    fn schedules_and_addresses() {
        let at = |d: u32, h: u32| Local.with_ymd_and_hms(2026, 12, d, h, 0, 0).unwrap().timestamp_millis();
        let feed = |every, read, tried| Feed { every, read_at: read, tried_at: tried, ..Feed::default() };
        assert!(!due(&feed(1, at(10, 1), at(10, 1)), at(10, 23)));
        assert!(due(&feed(1, at(10, 21), at(10, 21)), at(11, 6)));
        assert!(!due(&feed(1, at(9, 6), at(10, 6)), at(10, 6) + 1000), "tried just now");
        assert!(due(&feed(1, at(9, 6), at(10, 6)), at(10, 8)));
        assert!(!due(&feed(7, at(10, 6), at(10, 6)), at(16, 23)));
        assert!(due(&feed(7, at(10, 6), at(10, 6)), at(17, 1)));
        assert_eq!(address(" news.example/feed ").unwrap(), "https://news.example/feed");
        assert_eq!(address("feed://http://a.example/").unwrap(), "http://a.example/");
        for bad in ["", "ftp://a.example", "file:///etc/passwd", "https://ann:secret@a.example/"] {
            assert!(address(bad).is_err(), "{bad}");
        }
    }
}
