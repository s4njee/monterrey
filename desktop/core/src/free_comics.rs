//! Free comics to keep (backlog B9.5): the shelves in design/free-comics.json, checked
//! by hand and built in. A download is one published file that must match its size and
//! checksum, or the pages of an episode at the addresses in the site's own API
//! documentation. Nothing is searched or scraped, and a site is asked only when the
//! reader opens the Manga page or downloads from it. The server does the same
//! (server/internal/freecomics), with the same replies.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

use md5::{Digest, Md5};
use regex::Regex;
use serde::Deserialize;
use serde_json::{Value, json};
use url::Url;

use crate::api::Response;
use crate::gutenberg_cover::{self, Covers, Lookup};
use crate::store::Store;

const LIST: &str = include_str!("../../../design/free-comics.json");
const FRESH: Duration = Duration::from_secs(60 * 60);
const RETRY: Duration = Duration::from_secs(60);
const INDEX_LIMIT: u64 = 1 << 20;
const PAGE_LIMIT: u64 = 40 << 20;
const EPISODE_LIMIT: u64 = 400 << 20;
const PARALLEL: usize = 3;

const UNREACHABLE: &str = "The site that offers this couldn't be reached. Try again later.";
const CHANGED: &str = "The file on the site isn't the one that was checked, so it wasn't kept.";
const NOT_SAVED: &str = "The comic couldn't be saved on this computer.";

#[derive(Clone, Deserialize)]
struct Licence {
    name: String,
    url: String,
}

#[derive(Deserialize)]
struct Shelf {
    id: String,
    title: String,
    #[serde(default)]
    author: String,
    about: String,
    page: String,
    source: String,
    licence: Licence,
    /// On a series that is still published: the folder with its episodes.json and pages.
    #[serde(default)]
    episodes: String,
    #[serde(default)]
    items: Vec<Item>,
}

#[derive(Clone, Default, Deserialize)]
struct Item {
    id: String,
    title: String,
    author: String,
    #[serde(default)]
    year: u32,
    #[serde(default)]
    number: u32,
    page: String,
    /// The name it is saved under, which is also how it's found again.
    file: String,
    // A published file, checked by hand.
    #[serde(default)]
    url: String,
    #[serde(default)]
    size: u64,
    #[serde(default)]
    md5: String,
    // Or an episode: its folder's name, and its last page.
    #[serde(skip)]
    folder: String,
    #[serde(skip)]
    last: u32,
}

fn shelves() -> &'static [Shelf] {
    static SHELVES: OnceLock<Vec<Shelf>> = OnceLock::new();
    #[derive(Deserialize)]
    struct List {
        shelves: Vec<Shelf>,
    }
    // The list is checked by the tests below, so a parse failure can't ship.
    SHELVES.get_or_init(|| serde_json::from_str::<List>(LIST).map(|list| list.shelves).unwrap_or_default())
}

impl Item {
    /// Where the site's API documentation says a page is; no page is the cover.
    fn page_url(&self, shelf: &Shelf, size: &str, page: Option<u32>, ext: &str) -> String {
        let page = page.map(|n| format!("P{n:02}")).unwrap_or_default();
        format!(
            "{}{}/{size}/en_Pepper-and-Carrot_by-David-Revoy_E{:02}{page}.{ext}",
            shelf.episodes, self.folder, self.number
        )
    }

    fn cover_url(&self, shelf: &Shelf) -> String {
        match self.page.split_once("/details/") {
            Some((_, name)) if self.folder.is_empty() => format!("https://archive.org/services/img/{name}"),
            _ => self.page_url(shelf, "low-res", None, "jpg"),
        }
    }
}

/// Reads the site's index of complete episodes, oldest first
/// (peppercarrot.com/en/documentation/130_API.html). An entry that isn't as documented
/// is left out.
fn parse_episodes(shelf: &Shelf, data: &[u8]) -> Option<Vec<Item>> {
    #[derive(Deserialize)]
    struct Episode {
        name: String,
        total_pages: u32,
        #[serde(default)]
        translated_languages: Vec<String>,
    }
    static NAME: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^ep([0-9]{2,3})_([A-Za-z0-9-]+)$").unwrap());
    let items: Vec<Item> = serde_json::from_slice::<Vec<Episode>>(data)
        .ok()?
        .into_iter()
        .filter(|e| (1..=200).contains(&e.total_pages) && e.translated_languages.iter().any(|l| l == "en"))
        .filter_map(|e| {
            let parts = NAME.captures(&e.name)?;
            let number: u32 = parts[1].parse().ok()?;
            let title = parts[2].replace('-', " ");
            Some(Item {
                id: format!("{}-{number}", shelf.id),
                author: shelf.author.clone(),
                number,
                page: shelf.page.clone(),
                file: format!("{} {number:02} - {title}.cbz", shelf.title),
                title,
                last: e.total_pages,
                folder: e.name.clone(),
                ..Item::default()
            })
        })
        .collect();
    (!items.is_empty()).then_some(items)
}

enum Problem {
    /// The page isn't there, as opposed to a site that isn't answering.
    Gone,
    Told(&'static str),
}

impl From<io::Error> for Problem {
    fn from(_: io::Error) -> Self {
        Self::Told(NOT_SAVED)
    }
}

type Body = Box<dyn Read + Send>;
type Fetch = dyn Fn(&str) -> Result<Body, Problem> + Send + Sync;

#[derive(Default)]
struct Index {
    items: Vec<Item>,
    next: Option<Instant>,
    failed: bool,
}

#[derive(Default)]
struct Jobs {
    running: HashSet<String>,
    failed: HashMap<String, &'static str>,
    /// Files that have arrived and aren't in the library yet.
    arrived: Vec<PathBuf>,
}

pub(crate) struct FreeComics {
    covers: Covers,
    fetch: Arc<Fetch>,
    index: Mutex<Index>,
    jobs: Arc<Mutex<Jobs>>,
}

impl Default for FreeComics {
    fn default() -> Self {
        Self::with(Arc::new(fetch))
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|error| error.into_inner())
}

fn folder(store: &Store) -> PathBuf {
    // Durable downloads, not something the cache may evict.
    store.data_dir().join("free-comics")
}

impl FreeComics {
    fn with(fetch: Arc<Fetch>) -> Self {
        Self { covers: Covers::new("comic-covers"), fetch, index: Mutex::default(), jobs: Arc::default() }
    }

    /// A shelf's comics, and whether the newest couldn't be looked up. A series' index
    /// is read at most once an hour, and the last one that worked is kept.
    fn items(&self, shelf: &Shelf) -> (Vec<Item>, bool) {
        if shelf.episodes.is_empty() {
            return (shelf.items.clone(), false);
        }
        let mut index = lock(&self.index);
        if index.next.is_none_or(|next| Instant::now() >= next) {
            let found = self
                .read(&format!("{}episodes.json", shelf.episodes), INDEX_LIMIT)
                .ok()
                .and_then(|data| parse_episodes(shelf, &data));
            index.failed = found.is_none();
            index.next = Some(Instant::now() + if index.failed { RETRY } else { FRESH });
            if let Some(items) = found {
                index.items = items;
            }
        }
        (index.items.clone(), index.failed)
    }

    fn read(&self, url: &str, limit: u64) -> Result<Vec<u8>, Problem> {
        read(self.fetch.as_ref(), url, limit)
    }

    fn find(&self, id: &str) -> Result<(&'static Shelf, Item), Response> {
        for shelf in shelves() {
            if !shelf.episodes.is_empty() && !id.starts_with(&format!("{}-", shelf.id)) {
                continue;
            }
            let (items, failed) = self.items(shelf);
            if let Some(item) = items.into_iter().find(|item| item.id == id) {
                return Ok((shelf, item));
            }
            if failed {
                return Err(Response::error(502, UNREACHABLE).no_store());
            }
        }
        Err(Response::error(404, "That comic isn't on the Manga page.").no_store())
    }

    pub(crate) fn listing(&self, store: &Store) -> Response {
        // One look at the jobs: a download that ends after it shows as downloading until the
        // next listing, not as a comic that was never asked for.
        let (arrived, running, failed) = {
            let mut jobs = lock(&self.jobs);
            (std::mem::take(&mut jobs.arrived), jobs.running.clone(), jobs.failed.clone())
        };
        for path in arrived {
            let _ = register(store, &path);
        }
        let have: HashMap<String, String> = folder(store)
            .canonicalize()
            .map(|folder| store.books_in_directory(&folder))
            .unwrap_or_default()
            .into_iter()
            .filter_map(|book| Some((book.path.file_name()?.to_str()?.to_string(), book.presented().id)))
            .collect();
        let follows = store.manga().comics;
        let shelves: Vec<Value> = shelves()
            .iter()
            .map(|shelf| {
                let (items, unavailable) = self.items(shelf);
                let seen = follows.iter().find(|f| f.id == shelf.id).map(|f| f.seen);
                let mut items: Vec<Value> = items
                    .iter()
                    .map(|item| {
                        let book = have.get(&item.file);
                        let mut card = json!({
                            "id": item.id, "title": item.title, "author": item.author, "page": item.page,
                            "new": book.is_none() && seen.is_some_and(|seen| item.number > seen),
                        });
                        for (key, number) in
                            [("year", item.year.into()), ("number", item.number.into()), ("size", item.size)]
                        {
                            if number != 0 {
                                card[key] = json!(number);
                            }
                        }
                        if let Some(id) = book {
                            card["bookId"] = json!(id);
                        } else if running.contains(&item.id) {
                            card["state"] = json!("downloading");
                        } else if let Some(error) = failed.get(&item.id) {
                            card["state"] = json!("failed");
                            card["error"] = json!(error);
                        }
                        card
                    })
                    .collect();
                if !shelf.episodes.is_empty() {
                    items.reverse(); // the newest issue first
                }
                json!({
                    "id": shelf.id, "title": shelf.title, "about": shelf.about, "page": shelf.page,
                    "source": shelf.source, "licence": { "name": shelf.licence.name, "url": shelf.licence.url },
                    "followable": !shelf.episodes.is_empty(), "followed": seen.is_some(),
                    "unavailable": unavailable, "items": items,
                })
            })
            .collect();
        Response::json(&json!({ "canDownload": true, "shelves": shelves })).no_store()
    }

    /// Follows a series that is still published. Its issues so far count as seen, so
    /// only later ones are new; following again marks those seen too.
    pub(crate) fn follow(&self, store: &Store, body: &Value) -> Response {
        let id = body["id"].as_str().unwrap_or_default();
        let Some(shelf) = shelves().iter().find(|shelf| shelf.id == id && !shelf.episodes.is_empty()) else {
            return Response::error(404, "That series isn't on the Manga page.").no_store();
        };
        let seen = if body["follow"].as_bool().unwrap_or(true) {
            // Without the list every issue would look new later.
            let (items, _) = self.items(shelf);
            let Some(last) = items.last() else { return Response::error(502, UNREACHABLE).no_store() };
            Some(last.number)
        } else {
            None
        };
        match store.follow_comics(id, seen) {
            Ok(()) => self.listing(store),
            Err(error) => Response::error(500, &error).no_store(),
        }
    }

    pub(crate) fn cover(&self, store: &Store, id: &str) -> Response {
        let Ok((shelf, item)) = self.find(id) else {
            return Response::error(404, "Cover not found.").no_store();
        };
        let key = Md5::digest(item.id.as_bytes());
        let key = u64::from_be_bytes(key[..8].try_into().unwrap_or_default());
        self.covers.get(&store.cache, key, || -> Lookup { gutenberg_cover::download(&item.cover_url(shelf), false) })
    }

    /// Starts a download and answers at once: some are 300 MB. The page asks for the
    /// listing until the comic is in it.
    pub(crate) fn download(&self, store: &Store, body: &Value) -> Response {
        let (shelf, item) = match self.find(body["id"].as_str().unwrap_or_default()) {
            Ok(found) => found,
            Err(response) => return response,
        };
        let path = folder(store).join(&item.file);
        // Kept from before, but no longer in the library.
        if path.symlink_metadata().is_ok_and(|meta| meta.is_file()) && register(store, &path).is_ok() {
            return Response { status: 202, ..Response::no_content() }.no_store();
        }
        let mut jobs = lock(&self.jobs);
        if !jobs.running.contains(&item.id) {
            if jobs.running.len() >= PARALLEL {
                return Response::error(429, "Several comics are downloading. Try again when one finishes.").no_store();
            }
            jobs.failed.remove(&item.id);
            jobs.running.insert(item.id.clone());
            let (fetch, done) = (self.fetch.clone(), self.jobs.clone());
            std::thread::spawn(move || {
                let result = save(fetch.as_ref(), shelf, &item, &path);
                let mut jobs = lock(&done);
                jobs.running.remove(&item.id);
                match result {
                    Ok(()) => jobs.arrived.push(path),
                    Err(Problem::Told(why)) => {
                        jobs.failed.insert(item.id, why);
                    }
                    Err(Problem::Gone) => {
                        jobs.failed.insert(item.id, UNREACHABLE);
                    }
                }
            });
        }
        Response { status: 202, ..Response::no_content() }.no_store()
    }
}

/// The page the Manga page may send the reader to: a shelf's licence or its source.
pub fn link(shelf: &str, licence: bool) -> Option<&'static str> {
    let shelf = shelves().iter().find(|known| known.id == shelf)?;
    Some(if licence { &shelf.licence.url } else { &shelf.page })
}

fn register(store: &Store, path: &Path) -> Result<(), String> {
    let id = store.add_file(path, None)?;
    store.set_hidden(&id, false)
}

/// Downloads a comic and puts it at `path` once it is whole.
fn save(fetch: &Fetch, shelf: &Shelf, item: &Item, path: &Path) -> Result<(), Problem> {
    let folder = path.parent().ok_or(Problem::Told(NOT_SAVED))?;
    fs::create_dir_all(folder)?;
    let temp = || tempfile::Builder::new().prefix(".comic-").tempfile_in(folder);
    let mut whole = temp()?;
    if !item.folder.is_empty() {
        episode(fetch, shelf, item, whole.as_file_mut())?;
    } else if item.file.ends_with(".cbz") {
        let mut raw = temp()?;
        file(fetch, item, raw.as_file_mut())?;
        label(shelf, item, raw.as_file(), whole.as_file_mut())?;
    } else {
        file(fetch, item, whole.as_file_mut())?;
    }
    whole.as_file().sync_all()?;
    whole.persist(path).map_err(|error| error.error)?;
    Ok(())
}

fn read(fetch: &Fetch, url: &str, limit: u64) -> Result<Vec<u8>, Problem> {
    let mut data = Vec::new();
    fetch(url)?.take(limit + 1).read_to_end(&mut data).map_err(|_| Problem::Told(UNREACHABLE))?;
    if data.len() as u64 > limit { Err(Problem::Told(CHANGED)) } else { Ok(data) }
}

fn file(fetch: &Fetch, item: &Item, out: &mut File) -> Result<(), Problem> {
    let mut body = fetch(&item.url)?.take(item.size + 1);
    let (mut sum, mut size, mut buf) = (Md5::new(), 0, vec![0; 64 << 10]);
    loop {
        let n = body.read(&mut buf).map_err(|_| Problem::Told(UNREACHABLE))?;
        if n == 0 {
            break;
        }
        size += n as u64;
        sum.update(&buf[..n]);
        out.write_all(&buf[..n])?;
    }
    if size != item.size || format!("{:x}", sum.finalize()) != item.md5 {
        return Err(Problem::Told(CHANGED));
    }
    Ok(())
}

fn zipped(_: zip::result::ZipError) -> Problem {
    Problem::Told(NOT_SAVED)
}

/// Copies the archive's pages, without macOS's own files, and adds ComicInfo.xml.
fn label(shelf: &Shelf, item: &Item, from: &File, to: &mut File) -> Result<(), Problem> {
    let mut pages = zip::ZipArchive::new(from).map_err(|_| Problem::Told(CHANGED))?;
    let mut out = zip::ZipWriter::new(to);
    for n in 0..pages.len() {
        let page = pages.by_index_raw(n).map_err(|_| Problem::Told(CHANGED))?;
        let name = page.name().map_err(|_| Problem::Told(CHANGED))?;
        if name.starts_with("__MACOSX/") || name.to_ascii_lowercase().ends_with("comicinfo.xml") {
            continue;
        }
        out.raw_copy_file(page).map_err(zipped)?;
    }
    finish(shelf, item, out)
}

/// Fetches the cover and each page in turn, one request at a time.
fn episode(fetch: &Fetch, shelf: &Shelf, item: &Item, to: &mut File) -> Result<(), Problem> {
    let mut out = zip::ZipWriter::new(to);
    let stored = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
    let mut total = 0;
    for n in 0..=item.last + 1 {
        let get = |ext| read(fetch, &item.page_url(shelf, "hi-res", n.checked_sub(1), ext), PAGE_LIMIT);
        let (data, ext) = match get("jpg") {
            Err(Problem::Gone) => (get("gif"), "gif"),
            found => (found, "jpg"),
        };
        let data = match data {
            // A missing page would leave a hole in the story.
            Err(Problem::Gone) => return Err(Problem::Told(CHANGED)),
            data => data?,
        };
        let size = imagesize::blob_size(&data).map_err(|_| Problem::Told(CHANGED))?;
        if size.height * 10 < size.width {
            continue; // a blank strip that spaces the pages out on the site
        }
        total += data.len() as u64;
        if total > EPISODE_LIMIT {
            return Err(Problem::Told(CHANGED));
        }
        out.start_file(format!("{n:03}.{ext}"), stored).map_err(zipped)?;
        out.write_all(&data)?;
    }
    finish(shelf, item, out)
}

/// Adds the comic's details. The licence asks for the author, the source and the
/// licence to stay with the work, so they go in its description.
fn finish(shelf: &Shelf, item: &Item, mut out: zip::ZipWriter<&mut File>) -> Result<(), Problem> {
    let mut info = String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ComicInfo>\n");
    let mut add = |name: &str, value: &str| {
        if !value.is_empty() && value != "0" {
            info.push_str(&format!("  <{name}>{}</{name}>\n", quick_xml::escape::escape(value)));
        }
    };
    add("Title", &item.title);
    add("Series", if item.folder.is_empty() { "" } else { &shelf.title });
    add("Number", &item.number.to_string());
    add(
        "Summary",
        &format!("By {}. From {}. Licence: {} ({}).", item.author, shelf.source, shelf.licence.name, shelf.licence.url),
    );
    add("Year", &item.year.to_string());
    add("Writer", &item.author);
    add("Web", &item.page);
    add("LanguageISO", "en");
    add("Manga", "No");
    info.push_str("</ComicInfo>\n");
    out.start_file("ComicInfo.xml", zip::write::SimpleFileOptions::default()).map_err(zipped)?;
    out.write_all(info.as_bytes())?;
    out.finish().map_err(zipped)?;
    Ok(())
}

/// Whether a redirect stays with the site: the Internet Archive answers from its own
/// storage servers (ia800000.us.archive.org).
fn same_site(to: &Url, from: &Url) -> bool {
    let site = from.host_str().unwrap_or_default().trim_start_matches("www.");
    let host = to.host_str().unwrap_or_default();
    to.scheme() == "https" && !site.is_empty() && (host == site || host.ends_with(&format!(".{site}")))
}

fn fetch(address: &str) -> Result<Body, Problem> {
    static AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    let agent = AGENT.get_or_init(|| {
        ureq::Agent::config_builder()
            .max_redirects(0)
            .http_status_as_error(false)
            .timeout_connect(Some(Duration::from_secs(7)))
            .timeout_recv_response(Some(Duration::from_secs(30)))
            .timeout_global(Some(Duration::from_secs(60 * 60)))
            .user_agent(concat!("MonterreyDesktop/", env!("CARGO_PKG_VERSION")))
            .build()
            .into()
    });
    let down = || Problem::Told(UNREACHABLE);
    let first = Url::parse(address).map_err(|_| down())?;
    let mut url = first.clone();
    for _ in 0..5 {
        let response = agent.get(url.as_str()).call().map_err(|_| down())?;
        match response.status().as_u16() {
            200 => return Ok(Box::new(response.into_body().into_reader())),
            404 => return Err(Problem::Gone),
            301 | 302 | 303 | 307 | 308 => {
                let to = response.headers().get("location").and_then(|to| to.to_str().ok()).ok_or_else(down)?;
                url = url.join(to).ok().filter(|to| same_site(to, &first)).ok_or_else(down)?;
            }
            _ => return Err(down()),
        }
    }
    Err(down())
}

#[cfg(test)]
mod tests {
    use super::*;

    type Files = Arc<Mutex<HashMap<String, Vec<u8>>>>;

    fn site(files: &Files) -> FreeComics {
        let files = files.clone();
        FreeComics::with(Arc::new(move |url: &str| {
            let data = lock(&files).get(url).cloned().ok_or(Problem::Gone)?;
            Ok(Box::new(io::Cursor::new(data)) as Body)
        }))
    }

    fn page(width: u32, height: u32, shade: u8) -> Vec<u8> {
        let mut bytes = Vec::new();
        let pixels = vec![shade; (width * height * 3) as usize];
        image::codecs::jpeg::JpegEncoder::new(&mut bytes)
            .encode(&pixels, width, height, image::ExtendedColorType::Rgb8)
            .unwrap();
        bytes
    }

    fn body(response: &Response) -> Value {
        assert_eq!(response.status, 200);
        serde_json::from_slice(&response.body).unwrap()
    }

    fn wait(comics: &FreeComics, store: &Store, shelf: usize, item: usize) -> Value {
        for _ in 0..500 {
            let card = body(&comics.listing(store))["shelves"][shelf]["items"][item].clone();
            if card["state"] != "downloading" {
                return card;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        panic!("the download didn't finish");
    }

    const EPISODES: &str = "https://www.peppercarrot.com/0_sources/";

    fn index(files: &Files, count: u32) {
        let list: Vec<Value> = (1..=count)
            .map(|n| json!({"name": format!("ep{n:02}_Story-{n}"), "total_pages": 2, "translated_languages": ["en"]}))
            .collect();
        lock(files).insert(format!("{EPISODES}episodes.json"), serde_json::to_vec(&list).unwrap());
    }

    #[test]
    fn the_built_in_list_is_complete() {
        assert_eq!(shelves().len(), 2);
        for shelf in shelves() {
            assert!(shelf.licence.url.starts_with("https://creativecommons.org/"), "{}", shelf.id);
            assert!(shelf.episodes.is_empty() != shelf.items.is_empty(), "{}", shelf.id);
            assert_eq!(link(&shelf.id, true), Some(shelf.licence.url.as_str()));
            assert!(link(&shelf.id, false).unwrap().starts_with("https://"));
            for item in &shelf.items {
                assert!(item.url.starts_with("https://archive.org/download/"), "{}", item.id);
                assert!(item.md5.len() == 32 && item.size > 0 && item.year < 1931, "{}", item.id);
                assert!(item.file.contains(&format!("({})", item.year)), "{}", item.file);
                assert!(item.cover_url(shelf).starts_with("https://archive.org/services/img/"), "{}", item.id);
            }
        }
    }

    #[test]
    fn redirects_stay_with_the_site() {
        let from = Url::parse("https://archive.org/download/a/b.pdf").unwrap();
        let ok = |to: &str| same_site(&Url::parse(to).unwrap(), &from);
        assert!(ok("https://ia800.us.archive.org/1/b.pdf"));
        assert!(!ok("http://ia800.us.archive.org/1/b.pdf"));
        assert!(!ok("https://notarchive.org/b.pdf") && !ok("https://archive.org.example/b.pdf"));
    }

    #[test]
    fn an_episode_is_kept_whole_with_its_licence_and_later_ones_are_new() {
        let tmp = tempfile::tempdir().unwrap();
        let store = Store::open(tmp.path().join("data"), tmp.path().join("cache"));
        let files = Files::default();
        index(&files, 1);
        let comics = site(&files);
        let first = format!("{EPISODES}ep01_Story-1/hi-res/en_Pepper-and-Carrot_by-David-Revoy_E01");
        lock(&files).insert(format!("{first}.jpg"), page(60, 80, 10));
        lock(&files).insert(format!("{first}P00.jpg"), page(60, 20, 60));
        lock(&files).insert(format!("{first}P02.jpg"), page(60, 2, 90)); // a blank strip

        // A page is missing: nothing is kept.
        let start = json!({ "id": "pepper-and-carrot-1" });
        assert_eq!(comics.download(&store, &start).status, 202);
        let card = wait(&comics, &store, 0, 0);
        assert_eq!((card["state"].as_str(), card["bookId"].as_str()), (Some("failed"), None));
        assert_eq!(fs::read_dir(folder(&store)).unwrap().count(), 0);

        lock(&files).insert(format!("{first}P01.jpg"), page(60, 90, 120));
        assert_eq!(comics.download(&store, &start).status, 202);
        let card = wait(&comics, &store, 0, 0);
        let book = store.book(card["bookId"].as_str().unwrap()).unwrap();
        assert_eq!(book.series, "Pepper&Carrot");
        assert!(book.description.contains("David Revoy") && book.description.contains("CC BY 4.0"), "{card}");
        assert_eq!(book.page_count, 3);

        // Taken out of the library and asked for again: the kept file comes back.
        store.set_hidden(&book.id, true).unwrap();
        lock(&files).retain(|url, _| url.ends_with("episodes.json"));
        assert_eq!(comics.download(&store, &start).status, 202);
        assert!(wait(&comics, &store, 0, 0)["bookId"].is_string());

        assert_eq!(comics.follow(&store, &json!({ "id": "early-comics", "follow": true })).status, 404);
        let follow = json!({ "id": "pepper-and-carrot", "follow": true });
        assert_eq!(body(&comics.follow(&store, &follow))["shelves"][0]["followed"], true);
        index(&files, 2);
        let later = site(&files); // an hour later
        let shelf = body(&later.listing(&store))["shelves"][0].clone();
        assert_eq!((&shelf["items"][0]["number"], &shelf["items"][0]["new"]), (&json!(2), &json!(true)));
        assert_eq!(shelf["items"][1]["new"], false);
        assert_eq!(body(&later.follow(&store, &follow))["shelves"][0]["items"][0]["new"], false, "marked seen");

        lock(&files).clear();
        let down = site(&files);
        let shelves = body(&down.listing(&store))["shelves"].clone();
        assert_eq!((&shelves[0]["unavailable"], &shelves[0]["followed"]), (&json!(true), &json!(true)));
        assert!(!shelves[1]["items"].as_array().unwrap().is_empty());
    }

    #[test]
    fn a_download_that_ends_during_a_listing_still_shows_as_downloading() {
        let tmp = tempfile::tempdir().unwrap();
        let store = Store::open(tmp.path().join("data"), tmp.path().join("cache"));
        let files = Files::default();
        index(&files, 1);
        let jobs: Arc<Mutex<Jobs>> = Arc::default();
        let (site, during) = (site(&files).fetch, jobs.clone());
        let mut comics = FreeComics::with(Arc::new(move |url: &str| {
            // The listing asks for the episodes after it has looked for arrived files.
            lock(&during).running.clear();
            site(url)
        }));
        comics.jobs = jobs;
        lock(&comics.jobs).running.insert("pepper-and-carrot-1".into());
        let card = body(&comics.listing(&store))["shelves"][0]["items"][0].clone();
        assert_eq!(card["state"], "downloading", "{card}");
        assert!(lock(&comics.jobs).running.is_empty(), "it ended during the listing");
    }

    #[test]
    fn a_file_is_kept_only_when_it_is_the_one_that_was_checked() {
        let mut zip = zip::ZipWriter::new(io::Cursor::new(Vec::new()));
        for (name, data) in [("__MACOSX/._1.jpeg", b"x".to_vec()), ("1.jpeg", page(40, 60, 5))] {
            zip.start_file(name, zip::write::SimpleFileOptions::default()).unwrap();
            zip.write_all(&data).unwrap();
        }
        let data = zip.finish().unwrap().into_inner();
        let shelf = &shelves()[1];
        let mut item = shelf.items[0].clone();
        (item.size, item.md5) = (data.len() as u64, format!("{:x}", Md5::digest(&data)));
        let files = Files::default();
        lock(&files).insert(item.url.clone(), data);
        let comics = site(&files);
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("kept.cbz");
        assert!(save(comics.fetch.as_ref(), shelf, &item, &path).is_ok());
        let kept = zip::ZipArchive::new(File::open(&path).unwrap()).unwrap();
        assert_eq!(kept.file_names().map(Result::unwrap).collect::<Vec<_>>(), ["1.jpeg", "ComicInfo.xml"]);
        fs::remove_file(&path).unwrap();
        item.md5 = "0".repeat(32);
        assert!(matches!(save(comics.fetch.as_ref(), shelf, &item, &path), Err(Problem::Told(CHANGED))));
        assert_eq!(fs::read_dir(tmp.path()).unwrap().count(), 0, "nothing left behind");
    }
}
