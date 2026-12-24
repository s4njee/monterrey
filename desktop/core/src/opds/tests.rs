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
fn real_catalogs_read_as_the_shared_cases_say() {
    let folder = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../design/opds");
    let list = folder.join("cases.json");
    let mut shared: Value = serde_json::from_slice(&fs::read(&list).unwrap()).unwrap();
    let update = std::env::var_os("UPDATE_OPDS_CASES").is_some();
    for case in shared["cases"].as_array_mut().unwrap() {
        let body = fs::read(folder.join(case["file"].as_str().unwrap())).unwrap();
        let url = base(case["url"].as_str().unwrap());
        let mut feed = parse(&body, case["type"].as_str().unwrap(), &url).unwrap();
        let read = serde_json::to_value(&feed).unwrap();
        if update {
            case["feed"] = read;
        } else {
            assert_eq!(read, case["feed"], "{}", case["name"]);
        }
        Keys::of(&url).hide_feed(&mut feed);
        assert!(!serde_json::to_string(&feed).unwrap().contains("example-key"), "{}", case["name"]);
    }
    if update {
        fs::write(&list, serde_json::to_string_pretty(&shared).unwrap() + "\n").unwrap();
    }
}

#[test]
fn kavita_progress_shows_as_progress() {
    let entry = |title: &str, read: &str| {
        let feed = format!(
            r#"<feed xmlns="http://www.w3.org/2005/Atom" xmlns:p5="http://vaemendis.net/opds-pse/ns"><entry><title>{title}</title>
            <link rel="http://opds-spec.org/acquisition/open-access" type="application/x-cbz" href="/1.cbz" title="Sample%20Series%20001.cbz"/>
            <link rel="http://vaemendis.net/opds-pse/stream" type="image/jpeg" href="/p?n={{pageNumber}}" p5:count="8" {read}/></entry></feed>"#
        );
        parse(feed.as_bytes(), "", &base("http://nas.local/")).unwrap().entries.remove(0)
    };
    let resume = entry("Continue Reading from: ◑ Sample Series - Issue #1", r#"p5:lastRead="3""#);
    assert_eq!((resume.title.as_str(), resume.progress, resume.resume), ("Sample Series - Issue #1", Some(37), true));
    assert_eq!(resume.formats[0].label, "Sample Series 001.cbz");
    let unread = entry("⭘ Sample Series - Issue #2", "");
    assert_eq!((unread.title.as_str(), unread.progress, unread.resume), ("Sample Series - Issue #2", Some(0), false));
    assert_eq!(entry("Saga", "").progress, None);
}

#[test]
fn opds2_feeds_read_navigation_publications_and_groups() {
    let feed =
        parse(OPDS2.as_bytes(), "application/opds+json", &base("https://books.example.org/opds/v2/catalog")).unwrap();
    assert_eq!(feed.title, "Example Library");
    assert_eq!(feed.search.as_deref(), Some("https://books.example.org/opds/v2/search{?query}"));
    assert_eq!(feed.next.as_deref(), Some("https://books.example.org/opds/v2/catalog?page=2"));
    let titles: Vec<&str> = feed.navigation.iter().map(|l| l.title.as_str()).collect();
    assert_eq!(titles, ["Libraries"]);
    let moby = &feed.entries[0];
    assert_eq!(moby.title, "Moby-Dick");
    assert_eq!(moby.authors, ["Herman Melville", "Someone Else"]);
    assert_eq!(moby.summary, "A whale.");
    assert_eq!(moby.formats.iter().map(|f| f.kind.as_str()).collect::<Vec<_>>(), ["epub", "pdf"]);
    assert_eq!(moby.cover.as_deref(), Some("https://books.example.org/covers/1-small.jpg"));
    assert_eq!(feed.groups[0].title, "New this week");
    let persuasion = feed.groups[0].entries.iter().find(|e| e.title == "Persuasion").unwrap();
    assert_eq!(persuasion.authors, ["Jane Austen"]);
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
    bodies: Arc<Mutex<Vec<String>>>,
}

fn serve(route: Route) -> TestServer {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let seen = Arc::new(Mutex::new(Vec::new()));
    let down = Arc::new(AtomicBool::new(false));
    let bodies = Arc::new(Mutex::new(Vec::new()));
    let (log, off, sent) = (seen.clone(), down.clone(), bodies.clone());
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
            let mut length = 0;
            loop {
                let mut header = String::new();
                if reader.read_line(&mut header).unwrap_or(0) == 0 || header == "\r\n" {
                    break;
                }
                let Some((name, value)) = header.split_once(':') else { continue };
                if name.eq_ignore_ascii_case("authorization") {
                    auth = Some(value.trim().to_string());
                } else if name.eq_ignore_ascii_case("content-length") {
                    length = value.trim().parse().unwrap();
                }
            }
            // Closing with some of the request unread makes Windows drop the answer.
            let mut body = String::new();
            reader.by_ref().take(length).read_to_string(&mut body).unwrap();
            if !body.is_empty() {
                sent.lock().unwrap().push(body);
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
    TestServer { url, seen, down, bodies }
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

    // The server you're signed in to comes first, until its catalog is added.
    let mut own: Account = serde_json::from_value(json!({
        "url": "http://192.168.1.9:8080", "name": "Home", "username": "ada", "userId": 1, "deviceId": 2, "deviceName": "d",
    }))
    .unwrap();
    let first = |own: &Account| {
        let list: Value = serde_json::from_slice(&core.opds.listing(&core.store, Some(own)).body).unwrap();
        list["suggestions"][0].clone()
    };
    let suggested = first(&own);
    assert_eq!(
        (&suggested["name"], &suggested["url"], &suggested["login"]),
        (&json!("Home"), &json!("http://192.168.1.9:8080/opds/v1/"), &json!("ada"))
    );
    own.url = address.strip_suffix("/opds").unwrap_or(&address).to_string();
    assert_eq!(first(&own)["name"], SUGGESTIONS[0].name);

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
    assert!(core.opds.secret(&Opds::key(&id)).is_none());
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
    assert_eq!(opds.secret(&Opds::key("a1")).as_deref(), Some("pa55"));
    assert!(opds.keep_password("a1", None).is_none());
    assert!(opds.secret(&Opds::key("a1")).is_none());
}

// ---- Addresses that are secrets (B13.1) ---------------------------------------------------------

const EPUB: &[u8] = include_bytes!("../../tests/fixtures/epub3.epub");

/// Kavita's shape: the key is in every address, and other keys aren't found.
fn kavita(key: Arc<Mutex<String>>) -> TestServer {
    serve(Box::new(move |request| {
        let path = request.split_once('|').unwrap().0;
        let key = key.lock().unwrap().clone();
        let Some(rest) = path.strip_prefix(&format!("/api/opds/{key}")) else {
            if path == format!("/api/image/cover?id=1&apiKey={key}") {
                return (200, vec![("Content-Type", "image/jpeg".into())], Vec::new());
            }
            return (404, Vec::new(), Vec::new());
        };
        let feed = |body: String| (200, vec![("Content-Type", "application/atom+xml".into())], body.into_bytes());
        match rest {
            "" => feed(format!(
                r#"<feed xmlns="http://www.w3.org/2005/Atom"><title>Kavita</title>
                <link rel="search" type="application/atom+xml" href="/api/opds/{key}/series?query={{searchTerms}}"/>
                <entry><id>1</id><title>All series</title>
                <link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="/api/opds/{key}/series"/></entry></feed>"#
            )),
            _ if rest.starts_with("/series") => feed(format!(
                r#"<feed xmlns="http://www.w3.org/2005/Atom"><title>Series</title><entry><id>/api/opds/{key}/1</id><title>Persuasion</title>
                <link rel="http://opds-spec.org/image" type="image/jpeg" href="/api/image/cover?id=1&amp;apiKey={key}"/>
                <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="/api/opds/{key}/download/1.epub"/></entry></feed>"#
            )),
            "/download/1.epub" => (200, vec![("Content-Type", "application/epub+zip".into())], EPUB.to_vec()),
            _ => (404, Vec::new(), Vec::new()),
        }
    }))
}

/// Every file under `dir` that has `text` in it.
fn files_with(dir: &Path, text: &str) -> Vec<PathBuf> {
    let mut found = Vec::new();
    for entry in fs::read_dir(dir).into_iter().flatten().flatten() {
        let path = entry.path();
        if path.is_dir() {
            found.extend(files_with(&path, text));
        } else if fs::read(&path).unwrap().windows(text.len()).any(|w| w == text.as_bytes()) {
            found.push(path);
        }
    }
    found
}

const KEY: &str = "7c1f9a52-old";
const NEW_KEY: &str = "e04b77d3-new";

#[test]
fn a_key_in_the_address_stays_in_the_keychain_and_can_change() {
    let key = Arc::new(Mutex::new(KEY.to_string()));
    let server = kavita(key.clone());
    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("profile"), dir.path().join("cache")));
    let address = format!("{}/api/opds/{KEY}", server.url);
    let (status, added) = call(&core, "POST", "/api/local/catalogs", "", json!({ "url": address, "name": "Comics" }));
    assert_eq!(status, 200, "{added}");
    let id = added["id"].as_str().unwrap().to_string();
    let path = format!("/api/local/catalogs/{id}");

    let (status, home) = call(&core, "GET", &format!("{path}/page"), "", Value::Null);
    assert_eq!((status, &home["home"]), (200, &json!(true)), "{home}");
    let shelf = home["navigation"][0]["href"].as_str().unwrap().to_string();
    let (_, series) = call(&core, "GET", &format!("{path}/page"), &query(&[("url", &shelf)]), Value::Null);
    let entry = &series["entries"][0];
    assert_eq!(entry["title"], "Persuasion", "{series}");
    let (_, found) = call(&core, "GET", &format!("{path}/search"), &query(&[("q", "austen")]), Value::Null);
    assert_eq!(found["entries"][0]["title"], "Persuasion", "{found}");
    let read = json!({ "href": entry["formats"][0]["href"], "kind": "epub", "title": "Persuasion" });
    let (status, book) = call(&core, "POST", &format!("{path}/read"), "", read.clone());
    assert_eq!(status, 200, "{book}");
    let cover = query(&[("url", entry["cover"].as_str().unwrap())]);
    core.handle(&Request { method: "GET", path: &format!("{path}/cover"), query: &cover, body: &[] });
    assert!(server.seen.lock().unwrap().iter().any(|(p, _)| p == &format!("/api/image/cover?id=1&apiKey={KEY}")));

    // Nothing the page gets, nothing on disk and nothing in a backup has the key.
    let (_, list) = call(&core, "GET", "/api/local/catalogs", "", Value::Null);
    for shown in [&added, &home, &series, &found, &list] {
        assert!(!shown.to_string().contains(KEY), "{shown}");
    }
    assert_eq!(list["catalogs"][0]["address"], server.url.trim_start_matches("http://"));
    assert_eq!(files_with(dir.path(), KEY), Vec::<PathBuf>::new());
    let backup = tempfile::NamedTempFile::new().unwrap();
    core.store.export_backup(backup.reopen().unwrap()).unwrap();
    let mut zip = zip::ZipArchive::new(backup.reopen().unwrap()).unwrap();
    let mut state = String::new();
    zip.by_name("state.json").unwrap().read_to_string(&mut state).unwrap();
    assert!(state.contains("Comics") && !state.contains(KEY));

    // A new key: the old address stops, and the new one keeps the name and the download.
    *key.lock().unwrap() = NEW_KEY.to_string();
    let (status, gone) = call(&core, "GET", &format!("{path}/page"), "", Value::Null);
    assert_eq!(status, 404, "{gone}");
    let wrong = json!({ "url": format!("{}/api/opds/mistyped", server.url) });
    assert_eq!(call(&core, "POST", &format!("{path}/address"), "", wrong).0, 404, "a wrong key changes nothing");
    let moved = json!({ "url": format!("{}/api/opds/{NEW_KEY}", server.url) });
    let (status, changed) = call(&core, "POST", &format!("{path}/address"), "", moved);
    assert_eq!(status, 200, "{changed}");
    let (status, home) = call(&core, "GET", &format!("{path}/page"), &query(&[("url", &shelf)]), Value::Null);
    assert_eq!(status, 200, "links from before the change still work: {home}");
    assert_eq!(home["catalog"]["name"], "Comics");
    let downloads = |s: &TestServer| s.seen.lock().unwrap().iter().filter(|(p, _)| p.contains("/download/")).count();
    let before = downloads(&server);
    let (_, again) = call(&core, "POST", &format!("{path}/read"), "", read);
    assert_eq!((again["id"].clone(), downloads(&server)), (book["id"].clone(), before), "it isn't downloaded again");
    assert_eq!(files_with(dir.path(), NEW_KEY), Vec::<PathBuf>::new());
}

/// Secrets that outlive one `Core`, as the keychain does.
#[derive(Clone, Default)]
struct SharedSecrets(Arc<crate::MemorySecrets>);

impl Secrets for SharedSecrets {
    fn get(&self, key: &str) -> Option<String> {
        self.0.get(key)
    }
    fn set(&self, key: &str, secret: &str) -> Result<(), String> {
        self.0.set(key, secret)
    }
    fn delete(&self, key: &str) {
        self.0.delete(key);
    }
}

#[test]
fn addresses_saved_before_move_to_the_keychain() {
    let server = kavita(Arc::new(Mutex::new(KEY.to_string())));
    let dir = tempfile::tempdir().unwrap();
    let profile = dir.path().join("profile");
    fs::create_dir_all(&profile).unwrap();
    let old = json!({ "catalogs": [
        { "id": "a1", "name": "Comics", "url": format!("{}/api/opds/{KEY}", server.url), "addedAt": 1 },
        { "id": "b2", "name": "Project Gutenberg", "url": "https://www.gutenberg.org/ebooks.opds/", "addedAt": 2 },
    ]});
    fs::write(profile.join("state.json"), old.to_string()).unwrap();
    fs::write(profile.join("state.json.bak"), old.to_string()).unwrap();
    let pages = dir.path().join("cache").join("opds-pages").join("a1");
    fs::create_dir_all(&pages).unwrap();
    fs::write(pages.join("1.json"), format!("{{\"url\":\"{KEY}\"}}")).unwrap();
    let open =
        |secrets: Box<dyn Secrets>| Core::with_secrets(Store::open(profile.clone(), dir.path().join("cache")), secrets);

    // Without a keychain the catalog has to keep working, so nothing moves.
    let core = open(Box::new(NoKeychain));
    assert!(!core.addresses_moved);
    assert_eq!(call(&core, "GET", "/api/local/catalogs/a1/page", "", Value::Null).0, 200);
    drop(core);

    let secrets = SharedSecrets::default();
    let core = open(Box::new(secrets.clone()));
    assert!(core.addresses_moved);
    assert_eq!(files_with(dir.path(), KEY), Vec::<PathBuf>::new());
    let saved = core.store.catalogs();
    assert_eq!((saved[0].url.clone(), saved[0].private), (format!("{}/", server.url), true));
    assert_eq!((saved[1].url.as_str(), saved[1].private), ("https://www.gutenberg.org/ebooks.opds/", false));
    drop(core);

    let core = open(Box::new(secrets));
    assert!(!core.addresses_moved, "only once");
    assert_eq!(call(&core, "GET", "/api/local/catalogs/a1/page", "", Value::Null).0, 200);
    drop(core);

    // The keychain lost it: the catalog stays and asks for its address.
    let core = open(Box::<crate::MemorySecrets>::default());
    let (status, lost) = call(&core, "GET", "/api/local/catalogs/a1/page", "", Value::Null);
    assert_eq!((status, &lost["address"]), (403, &json!(true)), "{lost}");
    let again = json!({ "url": format!("{}/api/opds/{KEY}", server.url) });
    assert_eq!(call(&core, "POST", "/api/local/catalogs/a1/address", "", again).0, 200);
    assert_eq!(call(&core, "GET", "/api/local/catalogs/a1/page", "", Value::Null).0, 200);
}

// ---- Signing in (B13.6) -------------------------------------------------------------------------

const SHELF: &str = r#"<feed xmlns="http://www.w3.org/2005/Atom"><title>Shelf</title></feed>"#;

fn shelf() -> (u16, Vec<(&'static str, String)>, Vec<u8>) {
    (200, vec![("Content-Type", "application/atom+xml".into())], SHELF.into())
}

fn fresh_core() -> (tempfile::TempDir, Core) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(dir.path().join("profile"), dir.path().join("cache")));
    (dir, core)
}

#[test]
fn digest_never_sends_the_password_and_survives_a_new_nonce() {
    let nonce = Arc::new(Mutex::new("n1".to_string()));
    let current = nonce.clone();
    let server = serve(Box::new(move |request| {
        let (path, auth) = request.split_once('|').unwrap();
        let nonce = current.lock().unwrap().clone();
        let field = |name: &str| {
            auth.split([' ', ','])
                .find_map(|p| p.strip_prefix(&format!("{name}=")))
                .unwrap_or_default()
                .trim_matches('"')
        };
        let md5 = |text: String| hex(&<md5::Md5 as md5::Digest>::digest(text));
        let expected = md5(format!(
            "{}:{nonce}:{}:{}:auth:{}",
            md5("reader:calibre:pa55".into()),
            field("nc"),
            field("cnonce"),
            md5(format!("GET:{path}"))
        ));
        if auth.starts_with("Digest ") && field("uri") == path && field("response") == expected {
            return shelf();
        }
        let ask = format!("Digest realm=\"calibre\", nonce=\"{nonce}\", algorithm=\"MD5\", qop=\"auth\"");
        (401, vec![("WWW-Authenticate", ask)], Vec::new())
    }));
    let (_dir, core) = fresh_core();
    let address = format!("{}/opds", server.url);
    let wrong = json!({ "url": address, "user": "reader", "password": "nope" });
    let (status, refused) = call(&core, "POST", "/api/local/catalogs", "", wrong);
    assert_eq!((status, &refused["signIn"]["password"]), (403, &json!(true)), "{refused}");
    let right = json!({ "url": address, "user": "reader", "password": "pa55" });
    let (status, added) = call(&core, "POST", "/api/local/catalogs", "", right);
    assert_eq!(status, 200, "{added}");
    let page = format!("/api/local/catalogs/{}/page", added["id"].as_str().unwrap());
    assert_eq!(call(&core, "GET", &page, "", Value::Null).0, 200);
    let before = server.seen.lock().unwrap().len();
    assert_eq!(call(&core, "GET", &page, "", Value::Null).0, 200);
    assert_eq!(server.seen.lock().unwrap().len(), before + 1, "the nonce is used again without asking");
    *nonce.lock().unwrap() = "n2".into();
    assert_eq!(call(&core, "GET", &page, "", Value::Null).0, 200, "a nonce that ran out is replaced");
    assert!(server.seen.lock().unwrap().iter().flat_map(|(_, a)| a).all(|a| a.starts_with("Digest ")));
}

#[test]
fn tokens_sign_in_and_a_refused_one_keeps_the_old() {
    let server = serve(Box::new(|request| match request.split_once('|').unwrap().1 {
        "Bearer t0ken" => shelf(),
        _ => (401, vec![("WWW-Authenticate", "Bearer realm=\"x\"".into())], Vec::new()),
    }));
    let (_dir, core) = fresh_core();
    let address = format!("{}/opds", server.url);
    let (status, asked) = call(&core, "POST", "/api/local/catalogs", "", json!({ "url": address }));
    assert_eq!(status, 403);
    assert_eq!(asked["signIn"], json!({ "password": false, "token": true }));
    let (status, added) = call(&core, "POST", "/api/local/catalogs", "", json!({ "url": address, "token": "t0ken" }));
    assert_eq!(status, 200, "{added}");
    let path = format!("/api/local/catalogs/{}", added["id"].as_str().unwrap());
    assert_eq!(call(&core, "POST", &format!("{path}/sign-in"), "", json!({ "token": "other" })).0, 403);
    assert_eq!(call(&core, "GET", &format!("{path}/page"), "", Value::Null).0, 200);
    assert!(!serde_json::to_string(&core.store.catalogs()).unwrap().contains("t0ken"));
}

#[test]
fn an_authentication_document_swaps_the_password_for_a_token() {
    let expired = Arc::new(AtomicBool::new(false));
    let run_out = expired.clone();
    let server = serve(Box::new(move |request| {
        let (path, auth) = request.split_once('|').unwrap();
        let json =
            |status, body: Value, mime: &str| (status, vec![("Content-Type", mime.into())], body.to_string().into());
        match (path, auth) {
            ("/opds", "Bearer first") if !run_out.load(Ordering::SeqCst) => shelf(),
            ("/opds", "Bearer second") => shelf(),
            ("/token", _) => json(200, json!({ "access_token": "first", "refresh_token": "r1" }), "application/json"),
            ("/refresh", _) => json(200, json!({ "access_token": "second" }), "application/json"),
            _ => json(
                401,
                json!({ "id": "x", "title": "Town Library", "authentication": [{
                    "type": "http://opds-spec.org/auth/oauth/password",
                    "labels": { "login": "Library card", "password": "PIN" },
                    "links": [{ "rel": "authenticate", "href": "/token" }, { "rel": "refresh", "href": "/refresh" }] }] }),
                "application/opds-authentication+json",
            ),
        }
    }));
    let (_dir, core) = fresh_core();
    let address = format!("{}/opds", server.url);
    let (_, asked) = call(&core, "POST", "/api/local/catalogs", "", json!({ "url": address }));
    assert_eq!(asked["signIn"]["title"], "Town Library");
    assert_eq!(asked["signIn"]["loginLabel"], "Library card");
    let card = json!({ "url": address, "user": "1234", "password": "pa55" });
    let (status, added) = call(&core, "POST", "/api/local/catalogs", "", card);
    assert_eq!(status, 200, "{added}");
    let id = added["id"].as_str().unwrap();
    let kept = core.opds.secret(&Opds::key(id)).unwrap();
    assert!(kept.contains("first") && !kept.contains("pa55"), "the password isn't kept: {kept}");
    expired.store(true, Ordering::SeqCst);
    let page = format!("/api/local/catalogs/{id}/page");
    assert_eq!(call(&core, "GET", &page, "", Value::Null).0, 200, "a token that ran out is replaced");
    assert!(core.opds.secret(&Opds::key(id)).unwrap().contains("second"));
}

#[test]
fn a_basic_password_waits_until_the_catalog_asks() {
    let server = serve(Box::new(|request| match request.split_once('|').unwrap().1 {
        "" => (401, vec![("WWW-Authenticate", "Basic realm=\"x\"".into())], Vec::new()),
        _ => shelf(),
    }));
    let (_dir, core) = fresh_core();
    let body = json!({ "url": format!("{}/opds", server.url), "user": "a", "password": "b" });
    assert_eq!(call(&core, "POST", "/api/local/catalogs", "", body).0, 200);
    let seen: Vec<bool> = server.seen.lock().unwrap().iter().map(|(_, auth)| auth.is_some()).collect();
    assert_eq!(seen, [false, true]);
}

#[test]
fn a_comic_streams_a_page_at_a_time_and_keeps_its_place_when_downloaded() {
    let png = |shade: u8, width: u32| {
        let mut bytes = std::io::Cursor::new(Vec::new());
        image::RgbImage::from_pixel(width, 300, image::Rgb([shade; 3]))
            .write_to(&mut bytes, image::ImageFormat::Png)
            .unwrap();
        bytes.into_inner()
    };
    let mut archive = zip::ZipWriter::new(std::io::Cursor::new(Vec::new()));
    for n in 0..4u8 {
        archive.start_file(format!("p{n}.png"), zip::write::SimpleFileOptions::default()).unwrap();
        archive.write_all(&png(n, 200)).unwrap();
    }
    let archive = archive.finish().unwrap().into_inner();
    let server = serve(Box::new(move |request| {
        let path = request.split_once('|').unwrap().0;
        if path.contains("/file") {
            return (200, vec![("Content-Type", "application/vnd.comicbook+zip".into())], archive.clone());
        }
        if path.ends_with("guide.pdf") {
            return (200, vec![("Content-Type", "application/pdf".into())], b"%PDF-1.4\n%%EOF\n".to_vec());
        }
        let Some(n) = path.split("pageNumber=").nth(1).and_then(|n| n.split('&').next()?.parse::<u8>().ok()) else {
            return shelf();
        };
        (200, vec![("Content-Type", "image/png".into())], png(n, if n == 1 { 500 } else { 200 }))
    }));
    let (_dir, core) = fresh_core();
    let secret = "k3yk3yk3yk3yk3y9";
    let (_, added) = call(
        &core,
        "POST",
        "/api/local/catalogs",
        "",
        json!({ "url": format!("{}/api/opds/{secret}", server.url), "name": "Kavita" }),
    );
    let catalog = added["id"].as_str().unwrap();
    let link = |rest: &str| format!("{}/api/opds/__key0__/{rest}", server.url);
    let comic = json!({
        "title": "Saga", "authors": ["Ada"], "back": "https://example.org",
        "pages": { "href": link("image?chapterId=2&pageNumber={pageNumber}"), "count": 4, "lastRead": 2 },
        "format": { "kind": "cbz", "href": link("file"), "label": "CBZ" },
    });
    let open = format!("/api/local/catalogs/{catalog}/stream");
    let (status, opened) = call(&core, "POST", &open, "", comic.clone());
    assert_eq!(status, 200, "{opened}");
    let id = opened["id"].as_str().unwrap();
    let book = format!("/api/books/{id}");

    let (_, detail) = call(&core, "GET", &book, "", Value::Null);
    assert_eq!((&detail["title"], &detail["stream"]["canKeep"]), (&json!("Saga"), &json!(true)));
    assert_eq!(detail["stream"]["back"], format!("/catalogs?catalog={catalog}"), "only this app's own pages");
    let (_, pages) = call(&core, "GET", &format!("{book}/pages"), "", Value::Null);
    assert_eq!((pages["pages"].as_array().unwrap().len(), &pages["streamed"]), (4, &json!(true)));
    let progress = format!("{book}/progress");
    let (_, place) = call(&core, "GET", &progress, "", Value::Null);
    assert_eq!(place["locator"]["locations"]["position"], 3, "from where Kavita has it");

    let page = |n: u32, query: &str| {
        let path = format!("{book}/pages/{n}");
        core.handle(&Request { method: "GET", path: &path, query, body: &[] })
    };
    assert_eq!((page(1, "").status, page(1, "").mime.as_str()), (200, "image/png"));
    assert_eq!(page(1, "w=160").mime, "image/jpeg", "resized for a small window");
    assert_eq!(page(4, "").status, 404);
    let asked: Vec<String> = server.seen.lock().unwrap().iter().map(|(p, _)| p.clone()).collect();
    let asked: Vec<&String> = asked.iter().filter(|p| p.contains("pageNumber=")).collect();
    assert_eq!(asked.len(), 1, "a page is fetched once: {asked:?}");
    assert!(asked[0].contains(secret) && asked[0].contains("saveProgress=false"), "{asked:?}");
    let (_, sizes) = call(&core, "GET", &format!("/api/local/comics/{id}/geometry"), "", Value::Null);
    assert_eq!(sizes["sizes"], json!([null, [500, 300], null, null]));

    let at = json!({ "href": "page-2", "type": "image/png", "locations": { "position": 2 } });
    let turned = json!({ "locator": at, "totalProgression": 0.5, "updatedAt": 1000 });
    assert_eq!(call(&core, "PUT", &progress, "", turned).0, 200);
    let view = json!({ "layout": "spread", "direction": "rtl", "fit": "page", "zoom": 1.0 });
    let view_path = format!("/api/local/comics/{id}/view");
    assert_eq!(call(&core, "PUT", &view_path, "", view).0, 204);
    assert_eq!(call(&core, "POST", &open, "", comic.clone()).1["id"], id, "opened again, it is the same comic");
    assert_eq!(call(&core, "GET", &progress, "", Value::Null).1["locator"]["locations"]["position"], 2);
    let (_, library) = call(&core, "GET", "/api/books", "", Value::Null);
    assert_eq!(library["total"], 0, "a streamed comic isn't in the library");
    assert!(!serde_json::to_string(&core.store.streams()).unwrap().contains(secret));

    server.down.store(true, Ordering::SeqCst);
    assert_eq!((page(1, "").status, page(3, "").status), (200, 503), "read pages stay, others say why");
    server.down.store(false, Ordering::SeqCst);

    let (status, kept) = call(&core, "POST", &format!("/api/local/streams/{id}/keep"), "", Value::Null);
    assert_eq!(status, 200, "{kept}");
    let kept = kept["id"].as_str().unwrap();
    let (_, place) = call(&core, "GET", &format!("/api/books/{kept}/progress"), "", Value::Null);
    assert_eq!((&place["locator"]["href"], &place["locator"]["locations"]["position"]), (&json!("p1.png"), &json!(2)));
    let (_, view) = call(&core, "GET", &format!("/api/local/comics/{kept}/view"), "", Value::Null);
    assert_eq!(view["direction"], "rtl");

    // A PDF's pages aren't counted yet when it has just been downloaded.
    let mut guide = comic;
    guide["pages"]["href"] = json!(link("image?chapterId=3&pageNumber={pageNumber}"));
    guide["format"] = json!({ "kind": "pdf", "href": link("guide.pdf"), "label": "PDF" });
    let (_, opened) = call(&core, "POST", &open, "", guide);
    let keep = format!("/api/local/streams/{}/keep", opened["id"].as_str().unwrap());
    let (status, kept) = call(&core, "POST", &keep, "", Value::Null);
    assert_eq!(status, 200, "{kept}");
    let kept = format!("/api/books/{}/progress", kept["id"].as_str().unwrap());
    let (_, place) = call(&core, "GET", &kept, "", Value::Null);
    assert_eq!(
        (&place["locator"]["href"], &place["locator"]["locations"]["position"]),
        (&json!("publication.pdf"), &json!(3))
    );

    assert_eq!(call(&core, "DELETE", &format!("/api/local/catalogs/{catalog}"), "", Value::Null).0, 200);
    assert_eq!(call(&core, "GET", &book, "", Value::Null).0, 404);
}

#[test]
fn a_place_goes_to_kavita_and_comes_back_when_asked() {
    let book = include_bytes!("../../tests/fixtures/epub3.epub").to_vec();
    let read = Arc::new(Mutex::new(2));
    let theirs = read.clone();
    let json =
        |value: Value| (200, vec![("Content-Type", "application/json".to_string())], value.to_string().into_bytes());
    let kavita = serve(Box::new(move |request| {
        let (path, auth) = request.split_once('|').unwrap();
        if path.contains("/download/") {
            return (200, vec![("Content-Type", "application/epub+zip".into())], book.clone());
        }
        if path.starts_with("/kavita/api/Plugin/authenticate?apiKey=k3yk3yk3yk3yk3y9&") {
            return json(json!({ "token": "t0ken" }));
        }
        if path.starts_with("/kavita/api/Reader") && auth != "Bearer t0ken" {
            return (401, Vec::new(), Vec::new());
        }
        match path {
            "/kavita/api/Reader/chapter-info?chapterId=7" => {
                json(json!({ "pages": 3, "libraryId": 1, "seriesId": 5, "volumeId": 6 }))
            }
            "/kavita/api/Reader/get-progress?chapterId=7" => {
                json(json!({ "pageNum": *theirs.lock().unwrap(), "lastModifiedUtc": "2026-12-23T20:27:50.8119456" }))
            }
            "/kavita/api/Reader/progress" => json(json!(true)),
            _ => shelf(),
        }
    }));
    let (_dir, core) = fresh_core();
    let address = format!("{}/kavita/api/opds/k3yk3yk3yk3yk3y9", kavita.url);
    let (_, added) = call(&core, "POST", "/api/local/catalogs", "", json!({ "url": address, "name": "Kavita" }));
    let catalog = added["id"].as_str().unwrap();
    let href = format!("{}/kavita/api/opds/__key0__/series/5/volume/6/chapter/7/download/a.epub", kavita.url);
    let get = json!({ "href": href, "kind": "epub", "title": "A" });
    let (status, got) = call(&core, "POST", &format!("/api/local/catalogs/{catalog}/read"), "", get);
    assert_eq!(status, 200, "{got}");
    let id = got["id"].as_str().unwrap();
    assert_eq!(call(&core, "GET", &format!("/api/books/{id}"), "", Value::Null).1["kavita"], "Kavita");
    assert!(
        !serde_json::to_string(&core.store.origin(id)).unwrap().contains("k3yk3y"),
        "the key stays in the keychain"
    );

    // Theirs is shown, as a place that can be taken here. Nothing here moved.
    let place = format!("/api/local/kavita-place/{id}");
    let (status, places) = call(&core, "GET", &place, "", Value::Null);
    assert_eq!(status, 200, "{places}");
    let spine = core.store.book(id).unwrap().spine;
    let count = spine.len() as u64;
    let at = 2 * count / 3;
    assert_eq!((&places["here"], &places["unit"]), (&Value::Null, &json!("part")));
    assert_eq!((&places["theirs"]["part"], &places["theirs"]["at"]), (&json!(at + 1), &json!("2026-12-23T20:27:50Z")));
    assert_eq!(places["theirs"]["locator"]["href"], spine[at as usize].href);
    assert_eq!(call(&core, "POST", &place, "", Value::Null).0, 502, "nothing to send yet");
    assert!(kavita.bodies.lock().unwrap().is_empty());

    // Ours goes there: the part it's in, then all of it once finished.
    let locator = json!({ "href": spine[0].href, "locations": { "position": 1, "progression": 0.4 } });
    let progress = json!({ "locator": locator, "totalProgression": 0.1 });
    assert_eq!(call(&core, "PUT", &format!("/api/books/{id}/progress"), "", progress).0, 200);
    assert_eq!(call(&core, "POST", &place, "", Value::Null).0, 200);
    call(&core, "PUT", &format!("/api/books/{id}/state"), "", json!({ "status": "finished" }));
    assert_eq!(call(&core, "POST", &place, "", Value::Null).0, 200);
    let sent: Vec<Value> = kavita.bodies.lock().unwrap().iter().map(|b| serde_json::from_str(b).unwrap()).collect();
    let body = |read: u64| json!({ "libraryId": 1, "seriesId": 5, "volumeId": 6, "chapterId": 7, "pageNum": read });
    assert_eq!(sent, [body(0), body(3)]);

    // A finished book there is finished here.
    *read.lock().unwrap() = 3;
    assert_eq!(call(&core, "GET", &place, "", Value::Null).1["theirs"]["finished"], true);

    // Without its catalog it is only a book.
    call(&core, "DELETE", &format!("/api/local/catalogs/{catalog}"), "", Value::Null);
    assert_eq!(call(&core, "GET", &format!("/api/books/{id}"), "", Value::Null).1["kavita"], Value::Null);
    assert_eq!(call(&core, "GET", &place, "", Value::Null).0, 404);
}
