//! Project Gutenberg's published CSV catalog and user-initiated EPUB downloads.
//! Search is entirely local after fetching the catalog. Never crawl catalog pages.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use serde::Serialize;
use serde_json::{Value, json};
use ureq::Agent;

use crate::api::Response;
use crate::epub::Epub;
use crate::gutenberg_cover::Covers;
use crate::store::Store;

const CATALOG_URL: &str = "https://www.gutenberg.org/cache/epub/feeds/pg_catalog.csv";
const CATALOG_LIMIT: u64 = 64 << 20;
const BOOK_LIMIT: u64 = 128 << 20;
const REFRESH: Duration = Duration::from_secs(7 * 24 * 60 * 60);
const RETRY: Duration = Duration::from_secs(45);
const PAGE: usize = 24;

const FEATURED: &[(u32, &str, &str)] = &[
    (1342, "Pride and Prejudice", "Jane Austen"),
    (84, "Frankenstein", "Mary Shelley"),
    (11, "Alice’s Adventures in Wonderland", "Lewis Carroll"),
    (1661, "The Adventures of Sherlock Holmes", "Arthur Conan Doyle"),
    (1260, "Jane Eyre", "Charlotte Brontë"),
    (2701, "Moby Dick", "Herman Melville"),
    (98, "A Tale of Two Cities", "Charles Dickens"),
    (1952, "The Yellow Wallpaper", "Charlotte Perkins Gilman"),
    (174, "The Picture of Dorian Gray", "Oscar Wilde"),
    (120, "Treasure Island", "Robert Louis Stevenson"),
    (74, "The Adventures of Tom Sawyer", "Mark Twain"),
    (64317, "The Great Gatsby", "F. Scott Fitzgerald"),
    (46, "A Christmas Carol", "Charles Dickens"),
    (43, "Strange Case of Dr Jekyll and Mr Hyde", "Robert Louis Stevenson"),
    (5200, "Metamorphosis", "Franz Kafka"),
    (55, "The Wonderful Wizard of Oz", "L. Frank Baum"),
];

#[derive(Clone, Debug, Serialize)]
struct Title {
    id: u32,
    title: String,
    author: String,
    #[serde(skip)]
    searchable: String,
}

impl Title {
    fn new(id: u32, title: &str, author: &str) -> Self {
        let title = title.split_whitespace().collect::<Vec<_>>().join(" ");
        let searchable = search_key(&title);
        Self { id, title, author: author.into(), searchable }
    }
}

#[derive(Serialize)]
struct Card<'a> {
    #[serde(flatten)]
    title: &'a Title,
    cached: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    cover: Option<&'a str>,
}

struct Saved {
    title: Title,
    cover: Option<String>,
    added_at: i64,
}

#[derive(Default)]
struct Catalog {
    titles: Option<Arc<Vec<Title>>>,
    next_refresh: Option<Instant>,
    refresh_failed: bool,
}

pub(crate) struct Gutenberg {
    pub(crate) covers: Covers,
    catalog: Mutex<Catalog>,
    fetching: Mutex<HashSet<u32>>,
}

impl Default for Gutenberg {
    fn default() -> Self {
        Self { covers: Covers::new("gutenberg-covers"), catalog: Mutex::default(), fetching: Mutex::default() }
    }
}

impl Gutenberg {
    pub(crate) fn listing(&self, store: &Store, query: &str, offset: usize) -> Response {
        if query.chars().count() > 150 {
            return Response::error(400, "Search for a title using 150 characters or fewer.").no_store();
        }
        let phrase = search_key(query);
        if phrase.is_empty() && !query.trim().is_empty() {
            return Response::json(&json!({ "items": [], "total": 0 })).no_store();
        }
        let featured = FEATURED.iter().map(|&(id, title, author)| Title::new(id, title, author)).collect::<Vec<_>>();
        let directory = books_dir(store);
        let saved = saved_books(store, &directory);
        let card = |title: &Title| {
            let cover = saved.get(&title.id).and_then(|book| book.cover.as_deref());
            let cached = saved.contains_key(&title.id) || regular_file(&directory.join(format!("{}.epub", title.id)));
            serde_json::to_value(Card { title, cached, cover }).unwrap_or_default()
        };
        if phrase.is_empty() {
            let mut saved: Vec<&Saved> = saved.values().collect();
            saved.sort_unstable_by_key(|b| (std::cmp::Reverse(b.added_at), b.title.id));
            return Response::json(&json!({
                "items": featured.iter().map(card).collect::<Vec<_>>(),
                "saved": saved.into_iter().take(12).map(|b| card(&b.title)).collect::<Vec<_>>(),
                "total": featured.len(),
            }))
            .no_store();
        }
        let (catalog, refresh_failed) =
            self.catalog(&store.cache_dir().join("gutenberg-catalog.csv"), download_catalog);
        let mut fallback = featured;
        let featured_ids = fallback.iter().map(|b| b.id).collect::<HashSet<_>>();
        fallback.extend(saved.values().filter(|b| !featured_ids.contains(&b.title.id)).map(|b| b.title.clone()));
        let titles = catalog.as_deref().unwrap_or(&fallback);
        let (results, total) = search(titles, &phrase, offset);
        Response::json(&json!({
            "items": results.into_iter().map(card).collect::<Vec<_>>(),
            "total": total,
            "nextOffset": (offset.saturating_add(PAGE) < total).then(|| offset + PAGE),
            "coverage": if catalog.is_none() { "featured" } else if refresh_failed { "cached" } else { "full" },
        }))
        .no_store()
    }

    /// First search loads any local copy. Reuse it for a week and keep the old
    /// copy if a refresh fails. Serialize refreshes across desktop windows.
    fn catalog(&self, disk: &Path, fetch: impl FnOnce() -> io::Result<Vec<u8>>) -> (Option<Arc<Vec<Title>>>, bool) {
        let mut state = self.catalog.lock().unwrap_or_else(|error| error.into_inner());
        let now = Instant::now();
        if state.next_refresh.is_none()
            && let Ok(file) = File::open(disk)
            && let Ok(meta) = file.metadata()
            && meta.len() <= CATALOG_LIMIT
            && let Ok(titles) = read_catalog(file)
            && titles.len() >= 1000
        {
            state.titles = Some(Arc::new(titles));
            let age = meta.modified().ok().and_then(|m| m.elapsed().ok()).unwrap_or_default();
            state.next_refresh = Some(now + REFRESH.saturating_sub(age));
        }
        if !state.next_refresh.is_some_and(|next| now < next) {
            let refreshed = fetch().ok().and_then(|bytes| {
                let titles = read_catalog(bytes.as_slice()).ok()?;
                // Don't replace a complete catalog with a truncated response.
                let minimum = state.titles.as_ref().map_or(1000, |old| (old.len() / 2).max(1000));
                if titles.len() < minimum {
                    return None;
                }
                let _ = cache_catalog(disk, &bytes);
                Some(Arc::new(titles))
            });
            state.refresh_failed = refreshed.is_none();
            let interval = if let Some(titles) = refreshed {
                state.titles = Some(titles);
                REFRESH
            } else {
                RETRY
            };
            state.next_refresh = Some(Instant::now() + interval);
        }
        (state.titles.clone(), state.refresh_failed)
    }

    pub(crate) fn read(&self, store: &Store, body: Value) -> Response {
        let Some(id) =
            body.get("id").and_then(Value::as_u64).and_then(|id| u32::try_from(id).ok()).filter(|&id| id > 0)
        else {
            return Response::error(400, "Choose a Project Gutenberg title.").no_store();
        };
        match self.acquire(store, id, |target| download_book(id, target)) {
            Ok(id) => Response::json(&json!({ "id": id })).no_store(),
            Err((status, message)) => Response::error(status, &message).no_store(),
        }
    }

    fn acquire(
        &self,
        store: &Store,
        id: u32,
        download: impl FnOnce(&mut File) -> Result<(), (u16, String)>,
    ) -> Result<String, (u16, String)> {
        let directory = books_dir(store);
        let path = directory.join(format!("{id}.epub"));
        {
            let mut active = self.fetching.lock().unwrap_or_else(|error| error.into_inner());
            if active.contains(&id) {
                return Err((409, "This title is already opening in another window. Try again in a moment.".into()));
            }
            if active.len() >= 3 {
                return Err((429, "Several titles are opening. Try again when one finishes.".into()));
            }
            active.insert(id);
        }
        let _transfer = Transfer { active: &self.fetching, id };

        if regular_file(&path) {
            match register(store, &path) {
                Ok(id) => return Ok(id),
                Err(error) if Epub::open(&path).is_ok() => return Err(error),
                Err(_) => {} // Only a corrupt managed copy is eligible for replacement.
            }
        }
        fs::create_dir_all(&directory).map_err(disk_error)?;
        let mut temp = tempfile::Builder::new()
            .prefix(".gutenberg-")
            .suffix(".epub")
            .tempfile_in(&directory)
            .map_err(disk_error)?;
        download(temp.as_file_mut())?;
        if Epub::open(temp.path()).is_err() {
            return Err((502, "Project Gutenberg did not return a readable EPUB for this title.".into()));
        }
        temp.as_file().sync_all().map_err(disk_error)?;
        temp.persist(&path).map_err(|error| disk_error(error.error))?;
        register(store, &path)
    }
}

struct Transfer<'a> {
    active: &'a Mutex<HashSet<u32>>,
    id: u32,
}
impl Drop for Transfer<'_> {
    fn drop(&mut self) {
        self.active.lock().unwrap_or_else(|error| error.into_inner()).remove(&self.id);
    }
}

fn books_dir(store: &Store) -> PathBuf {
    // Book files are durable downloads, not derived covers/pages the cache may evict.
    store.data_dir().join("gutenberg").join("books")
}

fn regular_file(path: &Path) -> bool {
    path.symlink_metadata().is_ok_and(|meta| meta.is_file())
}

fn saved_books(store: &Store, directory: &Path) -> HashMap<u32, Saved> {
    let Ok(root) = directory.canonicalize() else { return HashMap::new() };
    store
        .books_in_directory(&root)
        .into_iter()
        .filter_map(|book| {
            let id = book.path.file_stem()?.to_str()?.parse::<u32>().ok()?;
            if !regular_file(&book.path) {
                return None;
            }
            let book = book.presented();
            Some((
                id,
                Saved {
                    title: Title::new(id, &book.title, book.authors.first().map_or("", String::as_str)),
                    cover: book.has_cover.then(|| format!("/api/books/{}/cover?size=sm", book.id)),
                    added_at: book.added_at,
                },
            ))
        })
        .collect()
}

fn register(store: &Store, path: &Path) -> Result<String, (u16, String)> {
    let id = store.add_file(path, None).map_err(|message| (507, message))?;
    store.set_hidden(&id, false).map_err(|message| (507, message))?;
    store
        .book(&id)
        .map(|book| book.presented().id)
        .ok_or_else(|| (500, "The EPUB was saved, but Monterrey could not open its library record.".into()))
}

fn search_key(title: &str) -> String {
    title
        .split(|c: char| !c.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .map(str::to_lowercase)
        .collect::<Vec<_>>()
        .join(" ")
}

fn search<'a>(titles: &'a [Title], phrase: &str, offset: usize) -> (Vec<&'a Title>, usize) {
    let terms: Vec<&str> = phrase.split_whitespace().collect();
    let mut ranked: [Vec<&Title>; 4] = Default::default();
    for title in titles {
        let key = &title.searchable;
        let rank = if key == phrase {
            0
        } else if key.starts_with(phrase) {
            1
        } else if key.contains(phrase) {
            2
        } else if terms.iter().all(|word| key.contains(word)) {
            3
        } else {
            continue;
        };
        ranked[rank].push(title);
    }
    let total = ranked.iter().map(Vec::len).sum();
    (ranked.into_iter().flatten().skip(offset).take(PAGE).collect(), total)
}

fn read_catalog(source: impl Read) -> Result<Vec<Title>, csv::Error> {
    let mut csv = csv::Reader::from_reader(source);
    let headers = csv.headers()?;
    let field = |name| {
        headers
            .iter()
            .position(|value| value == name)
            .ok_or_else(|| csv::Error::from(io::Error::new(io::ErrorKind::InvalidData, "Invalid Gutenberg CSV header")))
    };
    let (id, kind, title, author) = (field("Text#")?, field("Type")?, field("Title")?, field("Authors")?);
    let mut titles = Vec::new();
    let mut seen = HashSet::new();
    for row in csv.records() {
        let row = row?;
        if row.get(kind) != Some("Text") {
            continue;
        }
        let Some(id) = row.get(id).and_then(|s| s.parse::<u32>().ok()).filter(|&id| id > 0) else { continue };
        let Some(title) = row.get(title).filter(|title| !title.trim().is_empty()) else { continue };
        if seen.insert(id) {
            let names = row.get(author).unwrap_or_default();
            let display_author = names.split(';').next().unwrap_or_default().trim();
            // Date ranges are a separate comma-delimited part of the first name.
            let mut parts = display_author.split(", ");
            let last = parts.next().unwrap_or_default();
            let author = match parts.next().filter(|part| !part.starts_with(|c: char| c.is_ascii_digit())) {
                Some(first) => format!("{first} {last}"),
                None => last.into(),
            };
            titles.push(Title::new(id, title, &author));
        }
    }
    // Gutenberg's accession order makes canonical editions precede many reissues.
    titles.sort_unstable_by_key(|title| title.id);
    Ok(titles)
}

fn cache_catalog(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let parent = path.parent().ok_or_else(|| io::Error::other("Missing catalog cache folder"))?;
    fs::create_dir_all(parent)?;
    let mut temp = tempfile::NamedTempFile::new_in(parent)?;
    temp.write_all(bytes)?;
    temp.as_file().sync_all()?;
    temp.persist(path)?;
    Ok(())
}

fn agent() -> &'static Agent {
    static AGENT: OnceLock<Agent> = OnceLock::new();
    AGENT.get_or_init(|| {
        Agent::config_builder()
            .max_redirects(0)
            .http_status_as_error(false)
            .timeout_connect(Some(Duration::from_secs(7)))
            .timeout_global(Some(Duration::from_secs(45)))
            .user_agent(concat!("MonterreyDesktop/", env!("CARGO_PKG_VERSION")))
            .build()
            .into()
    })
}

fn download_catalog() -> io::Result<Vec<u8>> {
    let mut response = agent().get(CATALOG_URL).call().map_err(io::Error::other)?;
    if !response.status().is_success() {
        return Err(io::Error::other("The Project Gutenberg catalog is unavailable"));
    }
    let mut data = Vec::new();
    response.body_mut().as_reader().take(CATALOG_LIMIT + 1).read_to_end(&mut data)?;
    if data.len() as u64 > CATALOG_LIMIT {
        return Err(io::Error::other("The Project Gutenberg catalog exceeds its size limit"));
    }
    Ok(data)
}

fn download_book(id: u32, target: &mut File) -> Result<(), (u16, String)> {
    // These are generated file URLs, not catalog-page links. Prefer EPUB 3.
    for version in ["-images-3.epub", "-images.epub"] {
        let url = format!("https://www.gutenberg.org/cache/epub/{id}/pg{id}{version}");
        let mut reply = agent()
            .get(&url)
            .call()
            .map_err(|_| (503, "Could not reach Project Gutenberg. Check your connection and try again.".into()))?;
        if matches!(reply.status().as_u16(), 404 | 410) {
            continue;
        }
        if !reply.status().is_success() {
            return Err((502, "Project Gutenberg could not serve this EPUB right now. Try again later.".into()));
        }
        if reply
            .headers()
            .get("content-length")
            .and_then(|n| n.to_str().ok())
            .and_then(|n| n.parse::<u64>().ok())
            .is_some_and(|n| n > BOOK_LIMIT)
        {
            return Err((413, "This EPUB is larger than the 128 MiB download limit.".into()));
        }
        let mut source = reply.body_mut().as_reader().take(BOOK_LIMIT + 1);
        let mut buf = [0; 32 * 1024];
        let mut size = 0;
        loop {
            let n = source.read(&mut buf).map_err(|_| (503, "The EPUB download was interrupted. Try again.".into()))?;
            if n == 0 {
                return Ok(());
            }
            size += n as u64;
            if size > BOOK_LIMIT {
                return Err((413, "This EPUB is larger than the 128 MiB download limit.".into()));
            }
            target.write_all(&buf[..n]).map_err(disk_error)?;
        }
    }
    Err((404, "Project Gutenberg does not offer an EPUB for this title.".into()))
}

fn disk_error(error: io::Error) -> (u16, String) {
    (507, format!("Could not save this EPUB on this computer. {error}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::SystemTime;

    use crate::{Core, Request};

    const HEADER: &str = "Text#,Type,Title,Authors\r\n";

    #[test]
    fn csv_search_uses_titles_and_ranks_exact_editions_first() {
        let text = format!(
            "{HEADER}4,Sound,Jane Eyre,Reader\r\n3,Text,\"Illustrated Jane Eyre\r\nWith Notes\",\"Brontë, Charlotte, 1816-1855\"\r\n2,Text,Jane Eyre,\"Brontë, Charlotte\"\r\n1,Text,An unrelated title,Jane Eyre\r\n"
        );
        let titles = read_catalog(text.as_bytes()).unwrap();
        let (matched, total) = search(&titles, &search_key("JANE-eyre"), 0);
        assert_eq!(total, 2);
        assert_eq!(matched.iter().map(|b| b.id).collect::<Vec<_>>(), [2, 3]);
        assert_eq!(matched[1].title, "Illustrated Jane Eyre With Notes");
        assert_eq!(matched[1].author, "Charlotte Brontë");
        assert_eq!(search(&titles, "jane eyre", 1).0[0].id, 3);
        assert!(read_catalog("Title,Author\nBook,Author".as_bytes()).is_err());
    }

    #[test]
    fn stale_catalog_survives_failed_refresh_and_retries_are_bounded() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("catalog.csv");
        let mut fixture = HEADER.to_string();
        for id in 1..=1100 {
            fixture.push_str(&format!("{id},Text,Test Book {id},Author\r\n"));
        }
        let catalog = Gutenberg::default();
        let (rows, failed) = catalog.catalog(&file, || Ok(fixture.into_bytes()));
        assert_eq!(rows.unwrap().len(), 1100);
        assert!(!failed && file.is_file());
        File::options().write(true).open(&file).unwrap().set_modified(SystemTime::now() - REFRESH * 2).unwrap();
        let offline = Gutenberg::default();
        let (rows, failed) = offline.catalog(&file, || Err(io::Error::other("offline")));
        assert_eq!(rows.unwrap().len(), 1100);
        assert!(failed);
        let (rows, _) = offline.catalog(&file, || panic!("should not hammer the upstream"));
        assert_eq!(rows.unwrap().len(), 1100);
    }

    #[test]
    fn download_is_registered_and_reuses_same_epub_after_restart() {
        let dir = tempfile::tempdir().unwrap();
        let profile = dir.path().join("profile");
        let artifacts = dir.path().join("cache");
        let file = include_bytes!("../tests/fixtures/epub3.epub");
        let store = Store::open(profile.clone(), artifacts.clone());
        let g = Gutenberg::default();
        assert!(g.acquire(&store, 84, |out| out.write_all(b"not a book").map_err(disk_error)).is_err());
        assert!(fs::read_dir(books_dir(&store)).unwrap().next().is_none());
        let id = g.acquire(&store, 84, |out| out.write_all(file).map_err(disk_error)).unwrap();
        assert_eq!(store.books().len(), 1);
        let opened = store.book(&id).unwrap();
        assert!(opened.page_count > 0);
        assert_eq!(fs::read(&opened.path).unwrap(), file);
        drop(store);
        let reopened = Core::new(Store::open(profile, artifacts));
        let reused =
            Gutenberg::default().acquire(&reopened.store, 84, |_| panic!("offline copy must be used")).unwrap();
        assert_eq!(reused, id);
        assert_eq!(reopened.store.books().len(), 1);
        let path = format!("/api/books/{id}/pub/manifest.json");
        let response = reopened.handle(&Request { method: "GET", path: &path, query: "", body: &[] });
        assert_eq!(response.status, 200);
        let listing = g.listing(&reopened.store, "", 0);
        let listing: Value = serde_json::from_slice(&listing.body).unwrap();
        assert_eq!(listing["saved"][0]["id"], 84);
        assert_eq!(listing["saved"][0]["cached"], true);
    }
}
