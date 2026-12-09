use std::io::{BufRead, BufReader};
use std::net::TcpListener;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;

use super::*;
use crate::{Core, Request};

fn base(url: &str) -> Url {
    Url::parse(url).unwrap()
}

const GUTENBERG_ROOT: &str = r#"<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:opensearch="http://a9.com/-/spec/opensearch/1.1/">
<id>http://www.gutenberg.org/ebooks.opds/</id>
<title>Project Gutenberg</title>
<link rel="search" type="application/opensearchdescription+xml" href="https://www.gutenberg.org/catalog/osd-books.xml"/>
<link rel="self" type="application/atom+xml;profile=opds-catalog" href="/ebooks.opds/"/>
<entry>
<id>https://www.gutenberg.org/ebooks/search.opds/?sort_order=downloads</id>
<title>Popular</title>
<content type="text">Our most popular books.</content>
<link type="application/atom+xml;profile=opds-catalog" rel="subsection" href="/ebooks/search.opds/?sort_order=downloads"/>
</entry>
<entry>
<id>https://www.gutenberg.org/ebooks/105.opds</id>
<title>Persuasion</title>
<content type="text">Jane Austen</content>
<link type="application/atom+xml;profile=opds-catalog" rel="subsection" href="/ebooks/105.opds"/>
<link type="image/png" rel="http://opds-spec.org/image/thumbnail" href="data:image/png;base64,iVBORw0KGgo="/>
</entry>
</feed>"#;

const GUTENBERG_BOOK: &str = r#"<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
<title>Persuasion by Jane Austen</title>
<entry>
<title>Persuasion</title>
<content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Summary:
Anne Elliot meets Wentworth again &amp; things change.</p><p>Downloads: 22173</p></div></content>
<id>urn:gutenberg:105:2</id>
<author><name>Austen, Jane</name></author>
<link type="application/epub+zip" rel="http://opds-spec.org/acquisition" title="EPUB (older e-readers, no images)" length="360795" href="https://www.gutenberg.org/ebooks/105.epub.noimages"/>
<link type="application/x-mobipocket-ebook" rel="http://opds-spec.org/acquisition" title="Kindle (no images)" href="https://www.gutenberg.org/ebooks/105.kindle.noimages"/>
<link type="application/epub+zip" rel="http://opds-spec.org/acquisition" title="EPUB3 (E-readers incl. Send-to-Kindle)" length="466265" href="https://www.gutenberg.org/ebooks/105.epub3.images"/>
<link type="application/epub+zip" rel="http://opds-spec.org/acquisition" title="EPUB (older e-readers)" href="https://www.gutenberg.org/ebooks/105.epub.images"/>
<link type="image/jpeg" rel="http://opds-spec.org/image" href="https://www.gutenberg.org/cache/epub/105/pg105.cover.medium.jpg"/>
<link type="image/jpeg" rel="http://opds-spec.org/image/thumbnail" href="https://www.gutenberg.org/cache/epub/105/pg105.cover.small.jpg"/>
<link type="application/atom+xml;profile=opds-catalog" rel="related" href="/ebooks/author/68.opds" title="By Austen, Jane…"/>
</entry>
</feed>"#;

/// Kavita's shape: an API key in the path, comic archives, page streaming.
const KAVITA_SERIES: &str = r#"<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:pse="http://vaemendis.net/opds-pse/ns" xmlns:opensearch="http://a9.com/-/spec/opensearch/1.1/">
<title>Saga</title>
<opensearch:totalResults>54</opensearch:totalResults>
<link rel="search" type="application/atom+xml" href="/api/opds/KEY/series?query={searchTerms}"/>
<link rel="next" type="application/atom+xml;profile=opds-catalog;kind=navigation" href="/api/opds/KEY/series/3?pageNumber=2"/>
<entry>
<id>17</id>
<title>Saga #1</title>
<summary type="html">&lt;p&gt;When two soldiers from &lt;b&gt;opposite sides&lt;/b&gt; fall in love.&lt;/p&gt;</summary>
<author><name>Brian K. Vaughan</name></author>
<link rel="http://opds-spec.org/image" type="image/jpeg" href="/api/image/chapter-cover?chapterId=17&amp;apiKey=KEY"/>
<link rel="http://opds-spec.org/acquisition/open-access" type="application/vnd.comicbook+zip" title="Saga 001 (2012).cbz" length="52428800" href="/api/opds/KEY/series/3/volume/4/chapter/17/download/Saga%20001%20(2012).cbz"/>
<link rel="http://vaemendis.net/opds-pse/stream" type="image/jpeg" pse:count="44" href="/api/opds/KEY/image?libraryId=1&amp;seriesId=3&amp;volumeId=4&amp;chapterId=17&amp;pageNumber={pageNumber}"/>
</entry>
</feed>"#;

const OPDS2: &str = r#"{
  "metadata": {"title": "Example Library", "numberOfItems": 2},
  "links": [
    {"rel": "self", "href": "/opds/v2/catalog", "type": "application/opds+json"},
    {"rel": "search", "href": "/opds/v2/search{?query}", "type": "application/opds+json", "templated": true},
    {"rel": ["next"], "href": "/opds/v2/catalog?page=2", "type": "application/opds+json"}
  ],
  "navigation": [
    {"href": "/opds/v2/libraries", "title": "Libraries", "type": "application/opds+json"}
  ],
  "publications": [
    {
      "metadata": {"identifier": "urn:isbn:1", "title": {"en": "Moby-Dick", "fr": "Moby Dick"},
                   "author": [{"name": "Herman Melville"}, "Someone Else"], "description": "<p>A whale.</p>"},
      "links": [
        {"rel": "http://opds-spec.org/acquisition", "href": "/books/1.pdf", "type": "application/pdf"},
        {"rel": "http://opds-spec.org/acquisition", "href": "/books/1.epub", "type": "application/epub+zip"}
      ],
      "images": [{"href": "/covers/1-big.jpg", "type": "image/jpeg", "width": 1400},
                 {"href": "/covers/1-small.jpg", "type": "image/jpeg", "width": 300}]
    }
  ],
  "groups": [
    {"metadata": {"title": "New this week"}, "links": [{"rel": "self", "href": "/opds/v2/new"}],
     "publications": [
       {"metadata": {"title": "Persuasion", "author": "Jane Austen"},
        "links": [{"rel": "http://opds-spec.org/acquisition/open-access", "href": "/books/2.epub", "type": "application/epub+zip"}]}
     ]}
  ]
}"#;

#[test]
fn gutenberg_pages_split_places_from_books() {
    let feed =
        parse(GUTENBERG_ROOT.as_bytes(), "application/atom+xml", &base("https://www.gutenberg.org/ebooks.opds/"))
            .unwrap();
    assert_eq!(feed.title, "Project Gutenberg");
    assert_eq!(feed.search.as_deref(), Some("https://www.gutenberg.org/catalog/osd-books.xml"));
    // Both are subsections with no cover or author: they're places to go.
    assert_eq!(feed.navigation.len(), 2);
    assert_eq!(feed.navigation[0].title, "Popular");
    assert_eq!(feed.navigation[0].href, "https://www.gutenberg.org/ebooks/search.opds/?sort_order=downloads");
    assert_eq!(feed.navigation[0].about, "Our most popular books.");
    assert_eq!(feed.navigation[1].about, "Jane Austen");
    assert!(feed.entries.is_empty(), "data: thumbnails are not covers");
}

#[test]
fn gutenberg_book_prefers_the_epub3_with_images() {
    let feed = parse(GUTENBERG_BOOK.as_bytes(), "", &base("https://www.gutenberg.org/ebooks/105.opds")).unwrap();
    let book = &feed.entries[0];
    assert_eq!(book.title, "Persuasion");
    assert_eq!(book.authors, ["Jane Austen"]);
    assert_eq!(book.summary, "Summary: Anne Elliot meets Wentworth again & things change.\nDownloads: 22173");
    let hrefs: Vec<&str> = book.formats.iter().map(|f| f.href.rsplit('/').next().unwrap()).collect();
    assert_eq!(hrefs, ["105.epub3.images", "105.epub.images", "105.epub.noimages"]);
    assert_eq!(book.formats[0].size, Some(466265));
    assert_eq!(book.other_formats, ["Kindle (no images)"]);
    assert_eq!(book.cover.as_deref(), Some("https://www.gutenberg.org/cache/epub/105/pg105.cover.medium.jpg"));
    assert_eq!(book.related[0].href, "https://www.gutenberg.org/ebooks/author/68.opds");
}

#[test]
fn kavita_comics_have_archives_page_streams_and_search_templates() {
    let url = base("http://192.168.1.20:5000/api/opds/KEY/series/3");
    let feed = parse(KAVITA_SERIES.as_bytes(), "application/atom+xml", &url).unwrap();
    assert_eq!(feed.total, Some(54));
    assert_eq!(feed.search.as_deref(), Some("http://192.168.1.20:5000/api/opds/KEY/series?query={searchTerms}"));
    assert_eq!(feed.next.as_deref(), Some("http://192.168.1.20:5000/api/opds/KEY/series/3?pageNumber=2"));
    let issue = &feed.entries[0];
    assert_eq!(issue.summary, "When two soldiers from opposite sides fall in love.");
    assert_eq!(issue.formats[0].kind, "cbz");
    assert_eq!(issue.formats[0].label, "Saga 001 (2012).cbz");
    let pages = issue.pages.as_ref().unwrap();
    assert_eq!(pages.count, 44);
    assert!(pages.href.ends_with("chapterId=17&pageNumber={pageNumber}"), "{}", pages.href);
    assert_eq!(
        issue.cover.as_deref(),
        Some("http://192.168.1.20:5000/api/image/chapter-cover?chapterId=17&apiKey=KEY")
    );
}

#[test]
fn opds2_feeds_read_navigation_publications_and_groups() {
    let feed =
        parse(OPDS2.as_bytes(), "application/opds+json", &base("https://books.example.org/opds/v2/catalog")).unwrap();
    assert_eq!(feed.title, "Example Library");
    assert_eq!(feed.search.as_deref(), Some("https://books.example.org/opds/v2/search{?query}"));
    assert_eq!(feed.next.as_deref(), Some("https://books.example.org/opds/v2/catalog?page=2"));
    let titles: Vec<&str> = feed.navigation.iter().map(|l| l.title.as_str()).collect();
    assert_eq!(titles, ["Libraries", "New this week"]);
    let moby = &feed.entries[0];
    assert_eq!(moby.title, "Moby-Dick");
    assert_eq!(moby.authors, ["Herman Melville", "Someone Else"]);
    assert_eq!(moby.summary, "A whale.");
    assert_eq!(moby.formats.iter().map(|f| f.kind.as_str()).collect::<Vec<_>>(), ["epub", "pdf"]);
    assert_eq!(moby.cover.as_deref(), Some("https://books.example.org/covers/1-small.jpg"));
    assert_eq!(feed.entries[1].title, "Persuasion");
    assert_eq!(feed.entries[1].authors, ["Jane Austen"]);
}

#[test]
fn other_documents_are_not_catalogs() {
    let url = base("https://example.org/");
    assert!(parse(b"<!DOCTYPE html><html><body>Sign in</body></html>", "text/html", &url).is_err());
    assert!(parse(b"{\"error\": \"nope\"}", "application/json", &url).is_err());
    assert!(parse(b"", "", &url).is_err());
}

#[test]
fn search_templates_are_filled() {
    assert_eq!(
        fill("https://pg.org/search.opds/?query={searchTerms}&start={startPage?}", "jane eyre").unwrap(),
        "https://pg.org/search.opds/?query=jane%20eyre&start="
    );
    assert_eq!(fill("https://x.org/search{?query}", "a&b").unwrap(), "https://x.org/search?query=a%26b");
    assert_eq!(fill("https://x.org/s?lang=en{?query,page}", "dune").unwrap(), "https://x.org/s?lang=en&query=dune");
    assert_eq!(fill("https://x.org/s?q=%7BsearchTerms%7D&n={count}", "x").unwrap(), "https://x.org/s?q=x&n=25");
    assert!(fill("https://x.org/s?page={startPage}", "x").is_none(), "no place for the words");
}

#[test]
fn opensearch_descriptions_prefer_the_catalog_template() {
    let osd = r#"<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
        <Url type="text/html" template="https://x.org/search?q={searchTerms}"/>
        <Url type="application/atom+xml" template="https://x.org/feed?q={searchTerms}"/>
        <Url type="application/atom+xml;profile=opds-catalog" template="/opds/search?q={searchTerms}"/>
    </OpenSearchDescription>"#;
    assert_eq!(opensearch_template(osd).unwrap(), "/opds/search?q={searchTerms}");
    assert!(opensearch_template("<OpenSearchDescription/>").is_none());
}

#[test]
fn catalog_addresses_follow_the_server_rules() {
    assert_eq!(catalog_address("books.example.org/opds").unwrap().as_str(), "https://books.example.org/opds");
    assert_eq!(
        catalog_address("192.168.1.20:5000/api/opds/KEY").unwrap().as_str(),
        "http://192.168.1.20:5000/api/opds/KEY"
    );
    assert_eq!(catalog_address("http://nas.local:25600/opds/v1.2/catalog").unwrap().scheme(), "http");
    assert!(catalog_address("http://books.example.org/opds").unwrap_err().contains("https"));
    assert!(catalog_address("https://me:secret@books.example.org/opds").unwrap_err().contains("own fields"));
    assert!(catalog_address("ftp://books.example.org").is_err());
    assert!(catalog_address("not an address").is_err());
}

#[test]
fn names_and_file_names() {
    assert_eq!(display_name("Austen, Jane"), "Jane Austen");
    assert_eq!(display_name("Brontë, Charlotte, 1816-1855"), "Charlotte Brontë");
    assert_eq!(display_name("Le Guin, Ursula K."), "Le Guin, Ursula K.");
    assert_eq!(display_name("Plato"), "Plato");
    assert_eq!(file_name(Some("Saga 001 (2012).cbz"), "Saga #1", "cbz"), "Saga 001 (2012).cbz");
    assert_eq!(file_name(None, "What: a/b?", "epub"), "What a b.epub");
    assert_eq!(file_name(Some("..."), "", "pdf"), "Book.pdf");
}

// ---- Against a small HTTP server ----------------------------------------------------------------

/// Each request's path and Authorization header.
type Seen = Arc<Mutex<Vec<(String, Option<String>)>>>;
type Route = Box<dyn Fn(&str) -> (u16, Vec<(&'static str, String)>, Vec<u8>) + Send + Sync>;

struct TestServer {
    url: String,
    seen: Seen,
    down: Arc<AtomicBool>,
}

fn serve(route: Route) -> TestServer {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let seen = Arc::new(Mutex::new(Vec::new()));
    let down = Arc::new(AtomicBool::new(false));
    let (log, off) = (seen.clone(), down.clone());
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            if off.load(Ordering::SeqCst) {
                continue; // Dropped without an answer, like a server that's gone.
            }
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            let path = line.split_whitespace().nth(1).unwrap_or("/").to_string();
            let mut auth = None;
            loop {
                let mut header = String::new();
                if reader.read_line(&mut header).unwrap_or(0) == 0 || header == "\r\n" {
                    break;
                }
                if let Some((name, value)) = header.split_once(':')
                    && name.eq_ignore_ascii_case("authorization")
                {
                    auth = Some(value.trim().to_string());
                }
            }
            log.lock().unwrap().push((path.clone(), auth.clone()));
            let (status, headers, body) = route(&format!("{path}|{}", auth.unwrap_or_default()));
            let mut head = format!("HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n", body.len());
            for (name, value) in headers {
                head.push_str(&format!("{name}: {value}\r\n"));
            }
            head.push_str("\r\n");
            let _ = stream.write_all(head.as_bytes());
            let _ = stream.write_all(&body);
        }
    });
    TestServer { url, seen, down }
}

fn call(core: &Core, method: &str, path: &str, query: &str, body: Value) -> (u16, Value) {
    let body = if body.is_null() { Vec::new() } else { serde_json::to_vec(&body).unwrap() };
    let response = core.handle(&Request { method, path, query, body: &body });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

fn query(pairs: &[(&str, &str)]) -> String {
    url::form_urlencoded::Serializer::new(String::new()).extend_pairs(pairs).finish()
}

#[test]
fn signed_in_catalogs_browse_download_and_work_offline() {
    let book = include_bytes!("../../tests/fixtures/epub3.epub").to_vec();
    // Covers live on another origin: it must never see the password.
    let images = serve(Box::new(|_| (200, vec![("Content-Type", "image/jpeg".into())], Vec::new())));
    let image_url = images.url.clone();
    let expected = format!("Basic {}", base64::engine::general_purpose::STANDARD.encode("reader:pa55"));
    let catalog = serve(Box::new(move |request| {
        let (path, auth) = request.split_once('|').unwrap();
        if auth != expected {
            return (401, vec![("WWW-Authenticate", "Basic realm=\"x\"".into())], Vec::new());
        }
        let atom = |body: String| (200, vec![("Content-Type", "application/atom+xml".into())], body.into_bytes());
        match path {
            "/opds" => atom(format!(
                r#"<feed xmlns="http://www.w3.org/2005/Atom"><title>Home Shelf</title>
                <link rel="search" type="application/atom+xml" href="/opds/search?q={{searchTerms}}"/>
                <entry><title>Persuasion</title><author><name>Jane Austen</name></author>
                <link rel="http://opds-spec.org/image" type="image/jpeg" href="{image_url}/cover.jpg"/>
                <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="/get/1"/></entry></feed>"#
            )),
            "/opds/search?q=austen" => atom(
                r#"<feed xmlns="http://www.w3.org/2005/Atom"><title>Results</title>
                <entry><title>Emma</title><author><name>Jane Austen</name></author>
                <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="/get/2"/></entry></feed>"#
                    .into(),
            ),
            "/get/1" => (302, vec![("Location", "/files/persuasion".into())], Vec::new()),
            "/files/persuasion" => (
                200,
                vec![
                    ("Content-Type", "application/epub+zip".into()),
                    ("Content-Disposition", "attachment; filename=\"Persuasion - Jane Austen.epub\"".into()),
                ],
                book.clone(),
            ),
            "/get/2" => (200, vec![("Content-Type", "application/epub+zip".into())], b"<html>not a book</html>".to_vec()),
            _ => (404, Vec::new(), Vec::new()),
        }
    }));

    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("profile"), dir.path().join("cache")));
    let address = format!("{}/opds", catalog.url);

    // Without a password the catalog says so, and nothing is saved.
    let (status, error) = call(&core, "POST", "/api/local/catalogs", "", json!({ "url": address }));
    assert_eq!(status, 403, "{error}");
    let (status, added) =
        call(&core, "POST", "/api/local/catalogs", "", json!({ "url": address, "user": "reader", "password": "pa55" }));
    assert_eq!(status, 200, "{added}");
    assert_eq!(added["name"], "Home Shelf");
    let id = added["id"].as_str().unwrap().to_string();
    let (_, list) = call(&core, "GET", "/api/local/catalogs", "", Value::Null);
    assert_eq!(list["catalogs"][0]["user"], "reader");
    assert!(
        !serde_json::to_string(&core.store.catalogs()).unwrap().contains("pa55"),
        "the password stays in the keychain"
    );
    assert_eq!(list["suggestions"].as_array().unwrap().len(), SUGGESTIONS.len());

    let (status, page) = call(&core, "GET", &format!("/api/local/catalogs/{id}/page"), "", Value::Null);
    assert_eq!(status, 200, "{page}");
    assert_eq!(page["home"], true);
    let entry = &page["entries"][0];
    assert_eq!(entry["title"], "Persuasion");

    // The cover request goes to the other origin without the password.
    let cover = entry["cover"].as_str().unwrap();
    let response = core.handle(&Request {
        method: "GET",
        path: &format!("/api/local/catalogs/{id}/cover"),
        query: &query(&[("url", cover)]),
        body: &[],
    });
    assert_eq!(response.status, 404, "an empty image is no cover");
    assert_eq!(images.seen.lock().unwrap().as_slice(), [("/cover.jpg".to_string(), None)]);

    let (status, results) =
        call(&core, "GET", &format!("/api/local/catalogs/{id}/search"), &query(&[("q", "austen")]), Value::Null);
    assert_eq!(status, 200, "{results}");
    assert_eq!(results["entries"][0]["title"], "Emma");

    // Download: the redirect is followed and the server's file name is kept.
    let format = &entry["formats"][0];
    let read = json!({ "href": format["href"], "kind": format["kind"], "title": "Persuasion" });
    let (status, opened) = call(&core, "POST", &format!("/api/local/catalogs/{id}/read"), "", read.clone());
    assert_eq!(status, 200, "{opened}");
    let book_id = opened["id"].as_str().unwrap();
    let saved = core.store.book(book_id).unwrap();
    assert_eq!(saved.path.file_name().unwrap(), "Persuasion - Jane Austen.epub");
    assert!(saved.path.starts_with(dir.path().join("profile").canonicalize().unwrap()));
    let downloads = catalog.seen.lock().unwrap().iter().filter(|(p, _)| p == "/files/persuasion").count();
    let (_, again) = call(&core, "POST", &format!("/api/local/catalogs/{id}/read"), "", read);
    assert_eq!(again["id"], opened["id"]);
    assert_eq!(
        catalog.seen.lock().unwrap().iter().filter(|(p, _)| p == "/files/persuasion").count(),
        downloads,
        "the second read uses the saved copy"
    );

    // Something that isn't an EPUB never reaches the library.
    let bad = json!({ "href": format!("{}/get/2", catalog.url), "kind": "epub", "title": "Emma" });
    let (status, error) = call(&core, "POST", &format!("/api/local/catalogs/{id}/read"), "", bad);
    assert_eq!(status, 502, "{error}");
    assert_eq!(core.store.books().len(), 1);

    // Offline: the last copy of the page, marked as such.
    catalog.down.store(true, Ordering::SeqCst);
    let (status, offline) = call(&core, "GET", &format!("/api/local/catalogs/{id}/page"), "", Value::Null);
    assert_eq!(status, 200, "{offline}");
    assert_eq!(offline["offline"], true);
    assert_eq!(offline["entries"][0]["title"], "Persuasion");
    let (status, _) =
        call(&core, "GET", &format!("/api/local/catalogs/{id}/search"), &query(&[("q", "dune")]), Value::Null);
    assert_eq!(status, 503);

    // Removing forgets the password and the saved pages.
    let (status, list) = call(&core, "DELETE", &format!("/api/local/catalogs/{id}"), "", Value::Null);
    assert_eq!(status, 200);
    assert!(list["catalogs"].as_array().unwrap().is_empty());
    assert!(core.opds.password(&id).is_none());
    assert!(!pages_dir(&core.store).join(&id).exists());
}

/// A keychain that can't keep anything, like Linux without a Secret Service.
struct NoKeychain;

impl Secrets for NoKeychain {
    fn get(&self, _: &str) -> Option<String> {
        None
    }
    fn set(&self, _: &str, _: &str) -> Result<(), String> {
        Err("no keychain".into())
    }
    fn delete(&self, _: &str) {}
}

#[test]
fn without_a_keychain_the_password_lasts_until_quit() {
    let opds = Opds::new(Arc::new(NoKeychain));
    let warning = opds.keep_password("a1", Some("pa55")).unwrap();
    assert!(warning.contains("until you quit"), "{warning}");
    assert_eq!(opds.password("a1").as_deref(), Some("pa55"));
    assert!(opds.keep_password("a1", None).is_none());
    assert!(opds.password("a1").is_none());
}
