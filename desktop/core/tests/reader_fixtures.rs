//! Offline fixtures shipped with the checkout. Missing files fail compilation.

use std::fs;
use std::io::{Cursor, Read, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use monterrey_core::model::Kind;
use monterrey_core::{Core, Request, Response, Store};
use serde_json::{Value, json};

const EPUB2: &[u8] = include_bytes!("fixtures/epub2-ncx-only.epub");
const EPUB3: &[u8] = include_bytes!("fixtures/epub3.epub");
const FIDELITY: &[u8] = include_bytes!("fixtures/epub3-fidelity.epub");
const FIXED: &[u8] = include_bytes!("fixtures/fixed-layout.epub");
const LEGACY_FIXED: &[u8] = include_bytes!("fixtures/fixed-layout-epub2.epub");
const SCRIPTED: &[u8] = include_bytes!("fixtures/scripted.epub");
const GUIDE: &[u8] = include_bytes!("fixtures/field-guide.pdf");
const SCAN: &[u8] = include_bytes!("fixtures/rotated-scan.pdf");
const LOCKED: &[u8] = include_bytes!("../../spike/pdf/testdata/locked.pdf");
const CBZ: &[u8] = include_bytes!("fixtures/nested.cbz");
const IMAGE_FORMATS: &[u8] = include_bytes!("fixtures/image-formats.cbz");
const CBR: &[u8] = include_bytes!("fixtures/ordinary.cbr");
const SOLID_CBR: &[u8] = include_bytes!("fixtures/solid.cbr");
const ISSUES_CBR: &[u8] = include_bytes!("fixtures/issues.cbr");
const LOW_LIMIT: &[u8] = include_bytes!("fixtures/low-limit.cbz");

struct Profile(PathBuf);

impl Profile {
    fn new() -> Self {
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let index = NEXT.fetch_add(1, Ordering::Relaxed);
        let root = std::env::temp_dir().join(format!("monterrey-reader-fixtures-{}-{index}", std::process::id()));
        fs::create_dir(&root).unwrap();
        Self(root)
    }

    fn open(&self) -> Core {
        Core::new(Store::open(self.0.join("data"), self.0.join("cache")))
    }

    fn write(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let path = self.0.join(name);
        fs::write(&path, bytes).unwrap();
        path
    }
}

impl Drop for Profile {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn request(path: &str) -> Request<'_> {
    Request { method: "GET", path, query: "", body: b"" }
}

fn get(core: &Core, path: &str) -> Response {
    core.handle(&request(path))
}

fn get_json(core: &Core, path: &str) -> Value {
    let response = get(core, path);
    assert_eq!(response.status, 200, "{path}");
    serde_json::from_slice(&response.body).expect(path)
}

#[test]
fn marks_survive_restart_and_removal_for_each_format() {
    let profile = Profile::new();
    let call = |core: &Core, method: &str, path: &str, body: Value| {
        core.handle(&Request { method, path, query: "", body: &serde_json::to_vec(&body).unwrap() })
    };
    for (name, bytes, href, kind) in [
        ("epub3.epub", EPUB3, "OEBPS/ch1.xhtml", "application/xhtml+xml"),
        ("nested.cbz", CBZ, "publication.cbz", "application/vnd.comicbook+zip"),
        ("solid.cbr", SOLID_CBR, "publication.cbr", "application/vnd.comicbook-rar"),
        ("field-guide.pdf", GUIDE, "publication.pdf", "application/pdf"),
    ] {
        let core = profile.open();
        let id = core.store.add_file(&profile.write(name, bytes), None).unwrap();
        if name.ends_with(".pdf") {
            let job = call(&core, "POST", "/api/local/pdf/claim", json!({"prefer": id}));
            let job: Value = serde_json::from_slice(&job.body).unwrap();
            assert_eq!(
                call(
                    &core,
                    "POST",
                    "/api/local/pdf/complete",
                    json!({"token": job["token"], "result": {
                        "status": "ready", "pages": [{"width": 432, "height": 648}, {"width": 432, "height": 648}]
                    }})
                )
                .status,
                204
            );
        }
        let path = format!("/api/books/{id}/marks");
        let mark = format!("{path}/first");
        assert_eq!(get_json(&core, &path), json!([]));
        let locator = json!({"href": href, "type": kind, "locations": {"position": 2}});
        let saved = json!({"kind": "bookmark", "locator": locator, "note": " Here ", "createdAt": 5, "updatedAt": 5});
        let with = |key: &str, value: Value| {
            let mut body = saved.clone();
            body[key] = value;
            body
        };
        for refused in
            [with("locator", json!({})), with("kind", json!("quote")), with("note", json!("x".repeat(16001)))]
        {
            assert_eq!(call(&core, "PUT", &mark, refused).status, 400, "{name}");
        }
        let mut empty = with("kind", json!("pageNote"));
        empty["note"] = json!("  ");
        assert_eq!(call(&core, "PUT", &mark, empty).status, 400, "{name}: a page note needs its text");
        assert_eq!(call(&core, "PUT", &format!("{path}/a%20b"), saved.clone()).status, 400);
        if !name.ends_with(".epub") {
            let past = json!({"href": href, "type": kind, "locations": {"position": 900}});
            assert_eq!(call(&core, "PUT", &mark, with("locator", past)).status, 400, "{name}");
        }
        assert_eq!(call(&core, "PUT", &mark, saved.clone()).status, 200, "{name}");
        assert_eq!(call(&core, "PUT", &mark, with("updatedAt", json!(4))).status, 200, "an older change loses");
        drop(core);
        let core = profile.open();
        let marks = get_json(&core, &path);
        assert_eq!(marks.as_array().unwrap().len(), 1, "{name}");
        assert_eq!((&marks[0]["id"], &marks[0]["updatedAt"]), (&json!("first"), &json!(5)));
        assert_eq!(
            marks[0]["value"],
            json!({"kind": "bookmark", "deleted": false, "locator": locator, "note": "Here", "createdAt": 5})
        );
        let gone = json!({"kind": "bookmark", "deleted": true, "updatedAt": 6});
        assert_eq!(call(&core, "PUT", &mark, gone).status, 200);
        drop(core);
        let marks = get_json(&profile.open(), &path);
        assert_eq!(marks[0]["value"], json!({"kind": "bookmark", "deleted": true}), "removals sync too");
    }
}

#[test]
fn opens_reflowable_fixed_layout_and_scripted_epubs() {
    let profile = Profile::new();
    let core = profile.open();
    let fixtures = [
        ("epub2.epub", EPUB2, "An EPUB 2 Fixture", "Chapter 1", "OEBPS/ch1.xhtml"),
        ("epub3.epub", EPUB3, "An EPUB 3 Fixture", "Chapter 1", "OEBPS/ch1.xhtml"),
        ("fixed-layout.epub", FIXED, "A Fixed Layout Fixture", "Cover", "OEBPS/p1.xhtml"),
        ("scripted.epub", SCRIPTED, "Scripted Fixture", "Fixture chapter", "OEBPS/chapter.xhtml"),
    ];
    for (name, bytes, title, first_toc, first_resource) in fixtures {
        let id = core.store.add_file(&profile.write(name, bytes), None).expect(name);
        let book = get_json(&core, &format!("/api/books/{id}"));
        assert_eq!(book["format"], "epub", "{name}");
        assert_eq!(book["title"], title, "{name}");
        assert_eq!(book["contents"][0]["title"], first_toc, "{name}");
        let publication = format!("/api/books/{id}/pub");
        let manifest = get_json(&core, &format!("{publication}/manifest.json"));
        assert_eq!(manifest["readingOrder"][0]["href"], first_resource, "{name}");
        let positions = get_json(&core, &format!("{publication}/~readium/positions.json"));
        assert_eq!(positions["total"], book["pageCount"], "{name}");
        let first = get(&core, &format!("{publication}/{first_resource}"));
        assert_eq!(first.status, 200, "{name}");
        let xhtml = String::from_utf8(first.body).unwrap();
        if name == "fixed-layout.epub" {
            assert_eq!(book["layout"], "fixed");
            assert_eq!(book["minutesLeft"], 0);
            assert!(xhtml.contains("width=600, height=800"));
            assert_eq!(get(&core, &format!("{publication}/OEBPS/images/p1.jpg")).status, 200);
        } else {
            assert!(book.get("layout").is_none());
            if name == "scripted.epub" {
                assert!(xhtml.contains("https://reader-fixture.invalid/pixel.png"));
                assert!(xhtml.contains("src=\"label.js\""));
                assert_eq!(get(&core, &format!("{publication}/OEBPS/label.js")).status, 200);
            }
        }
    }
}

#[test]
fn fidelity_fixture_exposes_mathml_svg_and_authored_navigation() {
    let profile = Profile::new();
    let core = profile.open();
    let book = core.store.add_file(&profile.write("fidelity.epub", FIDELITY), None).unwrap();
    let root = format!("/api/books/{book}/pub");
    let manifest = get_json(&core, &format!("{root}/manifest.json"));
    assert_eq!(manifest["readingOrder"][0]["properties"]["contains"], json!(["mathml", "svg"]));
    let composition = get(&core, &format!("{root}/OEBPS/composition.xhtml"));
    assert_eq!(composition.status, 200);
    let text = std::str::from_utf8(&composition.body).unwrap();
    for markup in ["<mfrac", "<use href=\"#circle\"", "src=\"plate.svg\"", "notes.xhtml#local-note", "dir=\"rtl\""] {
        assert!(text.contains(markup), "missing {markup}");
    }
    let svg = get(&core, &format!("{root}/OEBPS/plate.svg"));
    assert_eq!(svg.status, 200);
    assert_eq!(svg.mime, "image/svg+xml");
    assert_eq!(get(&core, &format!("{root}/OEBPS/vertical.xhtml")).status, 200);
}

#[test]
fn fixed_epub_payloads_match_the_server() {
    let profile = Profile::new();
    let core = profile.open();
    for (name, input, manifest, positions, page_count) in [
        (
            "fixed-layout.epub",
            FIXED,
            include_str!("fixtures/fixed-layout.rwpm.json"),
            include_str!("fixtures/fixed-layout.positions.json"),
            3,
        ),
        (
            "fixed-layout-epub2.epub",
            LEGACY_FIXED,
            include_str!("fixtures/fixed-layout-epub2.rwpm.json"),
            include_str!("fixtures/fixed-layout-epub2.positions.json"),
            2,
        ),
    ] {
        let id = core.store.add_file(&profile.write(name, input), None).unwrap();
        let path = format!("/api/books/{id}");
        let detail = get_json(&core, &path);
        assert_eq!(detail["layout"], "fixed");
        assert_eq!(detail["pageCount"], page_count);
        let manifest_path = format!("{path}/pub/manifest.json");
        let mut actual = get_json(&core, &manifest_path);
        let self_link = actual["links"].as_array_mut().unwrap().iter_mut().find(|l| l["rel"] == "self").unwrap();
        assert_eq!(self_link["href"], manifest_path);
        self_link["href"] = "manifest.json".into();
        assert_eq!(actual, serde_json::from_str::<Value>(manifest).unwrap(), "{name} manifest");
        assert_eq!(
            get_json(&core, &format!("{path}/pub/~readium/positions.json")),
            serde_json::from_str::<Value>(positions).unwrap(),
            "{name} positions",
        );
    }
}

#[test]
fn fixed_epub_counts_one_position_per_linear_page_and_checks_legacy_sidecars() {
    let profile = Profile::new();
    let core = profile.open();
    // Store a large XHTML page without deflate so it would have multiple
    // reflowable positions. Also use a declared alias for the rendition vocab.
    let modern = repack_epub(
        FIXED,
        |name, data| match name {
            "OEBPS/content.opf" => Some(
                String::from_utf8(data)
                    .unwrap()
                    .replace("prefix=\"rendition:", "prefix=\"fx:")
                    .replace("property=\"rendition:layout", "property=\"fx:layout")
                    .replace("idref=\"p3\"", "idref=\"p3\" linear=\"no\"")
                    .into_bytes(),
            ),
            "OEBPS/p2.xhtml" => Some(
                String::from_utf8(data)
                    .unwrap()
                    .replace("</body>", &format!("<!-- {} --></body>", "x".repeat(3072)))
                    .into_bytes(),
            ),
            _ => Some(data),
        },
        &[],
    );
    let id = core.store.add_file(&profile.write("aliased.epub", &modern), None).unwrap();
    let path = format!("/api/books/{id}");
    let detail = get_json(&core, &path);
    assert_eq!(detail["layout"], "fixed");
    assert_eq!(detail["pageCount"], 2);
    let positions = get_json(&core, &format!("{path}/pub/~readium/positions.json"));
    assert_eq!(positions["positions"][1]["href"], "OEBPS/p2.xhtml");
    assert_eq!(positions["positions"][1]["locations"]["position"], 2);

    const APPLE: &str = "META-INF/com.apple.ibooks.display-options.xml";
    const KOBO: &str = "META-INF/com.kobobooks.display-options.xml";
    let turned_on =
        b"<display_options><platform><option name='fixed-layout'>true</option></platform></display_options>";
    let turned_off =
        b"<display_options><platform><option name='fixed-layout'>false</option></platform></display_options>";
    for (file, input, apple, fixed) in [
        ("kobo.epub", LEGACY_FIXED, None, true),
        ("kobo-fallback.epub", LEGACY_FIXED, Some(b"<broken>".as_slice()), true),
        ("apple-takes-priority.epub", LEGACY_FIXED, Some(turned_off.as_slice()), false),
        ("epub3-ignores-sidecars.epub", EPUB3, None, false),
    ] {
        let bytes = repack_epub(
            input,
            |name, data| if name == APPLE { apple.map(<[u8]>::to_vec) } else { Some(data) },
            &[(KOBO, turned_on)],
        );
        let id = core.store.add_file(&profile.write(file, &bytes), None).unwrap();
        assert_eq!(get_json(&core, &format!("/api/books/{id}"))["layout"] == "fixed", fixed, "{file}");
    }
}

fn repack_epub(input: &[u8], edit: impl Fn(&str, Vec<u8>) -> Option<Vec<u8>>, extra: &[(&str, &[u8])]) -> Vec<u8> {
    let mut archive = zip::ZipArchive::new(Cursor::new(input)).unwrap();
    let mut writer = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let stored = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
    for i in 0..archive.len() {
        let mut file = archive.by_index(i).unwrap();
        let mut data = Vec::new();
        file.read_to_end(&mut data).unwrap();
        let name = file.name().unwrap();
        if let Some(data) = edit(&name, data) {
            writer.start_file(name, stored).unwrap();
            writer.write_all(&data).unwrap();
        }
    }
    for &(name, data) in extra {
        writer.start_file(name, stored).unwrap();
        writer.write_all(data).unwrap();
    }
    writer.finish().unwrap().into_inner()
}

#[test]
fn opening_an_old_fixed_epub_record_keeps_its_bookmark_and_folder() {
    let profile = Profile::new();
    let core = profile.open();
    let source = profile.write("fixed-layout.epub", FIXED);
    let id = core.store.add_file(&source, Some(&profile.0)).unwrap();
    let path = format!("/api/books/{id}");
    let response = core.handle(&Request {
        method: "PUT",
        path: &format!("{path}/progress"),
        query: "",
        body: br#"{"locator":{"href":"OEBPS/p2.xhtml","type":"application/xhtml+xml","locations":{"position":8,"progression":0.9}},"totalProgression":0.75}"#,
    });
    assert!(response.status < 300);
    drop(core);

    let library = profile.0.join("data/library.json");
    let mut saved: Value = serde_json::from_slice(&fs::read(&library).unwrap()).unwrap();
    let old = saved["books"][&id].as_object_mut().unwrap();
    old.remove("fixedLayout");
    old.insert("extractVersion".into(), 1.into());
    old.insert("pageCount".into(), 12.into());
    fs::write(&library, serde_json::to_vec(&saved).unwrap()).unwrap();

    let core = profile.open();
    let detail = get_json(&core, &path);
    assert_eq!(detail["layout"], "fixed");
    assert_eq!(detail["pageCount"], 3);
    assert_eq!(detail["state"]["locator"]["href"], "OEBPS/p2.xhtml");
    assert_eq!(detail["state"]["locator"]["locations"]["position"], 2);
    assert_eq!(detail["contents"][1]["state"], "current");
    drop(core);

    let core = profile.open();
    let upgraded = core.store.book(&id).unwrap();
    assert!(upgraded.fixed_layout);
    assert_eq!(upgraded.folder.as_deref(), Some(profile.0.as_path()));
    // The API reconciles a legacy locator without rewriting the user's saved state.
    assert_eq!(get_json(&core, &format!("{path}/progress"))["locator"]["locations"]["position"], 8);
}

#[test]
fn reads_nested_cbz_and_both_rar_layouts_in_natural_order() {
    let profile = Profile::new();
    let core = profile.open();
    for (name, bytes, kind) in
        [("nested.cbz", CBZ, Kind::Cbz), ("ordinary.cbr", CBR, Kind::Cbr), ("solid.cbr", SOLID_CBR, Kind::Cbr)]
    {
        let file = profile.write(name, bytes);
        let id = core.store.add_file(&file, None).expect(name);
        let book = core.store.book(&id).unwrap();
        assert_eq!(book.kind, kind, "{name}");
        if kind == Kind::Cbr {
            let archive = unrar::Archive::new(&file).open_for_listing().expect(name);
            assert_eq!(archive.is_solid(), name == "solid.cbr", "{name}");
        }
        assert_eq!(book.title, "Fixture Series #2: A Generated Issue", "{name}");
        assert_eq!(book.series, "Fixture Series", "{name}");
        assert!(book.has_cover, "{name}");
        let pages = get_json(&core, &format!("/api/books/{id}/pages"));
        assert_eq!(pages["readingDirection"], "rtl", "{name}");
        let pages = pages["pages"].as_array().unwrap();
        assert_eq!(pages.len(), 2, "{name}");
        // Read page 2 first to exercise a cold solid RAR with a non-sequential request.
        for (index, leaf, width) in [(1, "10.png", 96), (0, "2.png", 48)] {
            assert!(pages[index]["href"].as_str().unwrap().ends_with(leaf), "{name}");
            if kind == Kind::Cbr {
                assert_eq!(extraction_wait(&core, &format!("/api/local/cbr/{id}/{index}"))["state"], "ready", "{name}");
            }
            let response = get(&core, pages[index]["url"].as_str().unwrap());
            assert_eq!((response.status, response.mime.as_str()), (200, "image/png"), "{name}");
            let image = image::load_from_memory(&response.body).expect(name);
            assert_eq!((image.width(), image.height()), (width, 64), "{name}");
        }
    }
}

#[test]
fn a_comic_with_the_wrong_ending_opens_as_what_it_is() {
    let profile = Profile::new();
    let core = profile.open();
    for (name, bytes, kind) in [("Zip.cbr", CBZ, Kind::Cbz), ("Rar.cbz", CBR, Kind::Cbr)] {
        let file = profile.write(name, bytes);
        let id = core.store.add_file(&file, None).unwrap();
        let book = core.store.book(&id).unwrap();
        assert_eq!(book.kind, kind, "{name}");
        assert!(book.has_cover && book.page_count > 0, "{name}");
        // Unchanged, it's left alone; the record survives a restart.
        assert_eq!(core.store.add_file(&file, None).unwrap(), id);
        assert_eq!(profile.open().store.book(&id).unwrap().kind, kind, "{name}");
    }
}

#[test]
fn an_oversized_picture_fails_alone_and_the_comic_is_still_listed() {
    // A PNG header that says 9,000 × 9,000, then a page within the limits.
    let mut huge = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR".to_vec();
    huge.extend([9000u32.to_be_bytes(), 9000u32.to_be_bytes()].concat());
    huge.extend([8, 2, 0, 0, 0, 0, 0, 0, 0]);
    let mut page = Vec::new();
    image::RgbImage::new(64, 96).write_to(&mut Cursor::new(&mut page), image::ImageFormat::Png).unwrap();
    let mut writer = zip::ZipWriter::new(Cursor::new(Vec::new()));
    for (name, bytes) in [("1.png", &huge), ("2.png", &page)] {
        writer.start_file(name, zip::write::SimpleFileOptions::default()).unwrap();
        writer.write_all(bytes).unwrap();
    }
    let profile = Profile::new();
    let core = profile.open();
    let file = profile.write("Posters.cbz", &writer.finish().unwrap().into_inner());
    let id = core.store.add_file(&file, None).unwrap();
    assert_eq!(core.store.book(&id).unwrap().page_count, 2);
    assert_ne!(get(&core, &format!("/api/books/{id}/pages/0")).status, 200);
    assert_eq!(get(&core, &format!("/api/books/{id}/pages/1")).status, 200);
}

#[test]
fn a_cbr_of_issue_folders_reads_each_issue_on_its_own() {
    let profile = Profile::new();
    let core = profile.open();
    let file = profile.write("Thor v1 (2004).cbr", ISSUES_CBR);
    let first = core.store.add_file(&file, None).unwrap();
    let mut books: Vec<_> = core.store.books().into_iter().filter(|b| b.path == file.canonicalize().unwrap()).collect();
    books.sort_by(|a, b| a.title.cmp(&b.title));
    let titles: Vec<_> = books.iter().map(|b| (b.title.as_str(), b.page_count, b.month)).collect();
    assert_eq!(titles, [("Thor v1 #1", 2, Some(8)), ("Thor v1 #2", 1, Some(9))]);
    assert_eq!(first, books[0].id);
    assert!(books.iter().all(|b| b.has_cover));

    // The second issue's one page, extracted from the solid archive on its own.
    let id = &books[1].id;
    let pages = get_json(&core, &format!("/api/books/{id}/pages"));
    let pages = pages["pages"].as_array().unwrap();
    assert_eq!(pages.len(), 1);
    assert_eq!(extraction_wait(&core, &format!("/api/local/cbr/{id}/0"))["state"], "ready");
    let response = get(&core, pages[0]["url"].as_str().unwrap());
    assert_eq!(response.status, 200);
    assert_eq!(
        image::load_from_memory(&response.body).unwrap().width(),
        100,
        "the second issue's page, not the first's"
    );
}

#[test]
fn serves_original_comic_pages_for_every_advertised_image_type() {
    let profile = Profile::new();
    let core = profile.open();
    let id = core.store.add_file(&profile.write("image-formats.cbz", IMAGE_FORMATS), None).unwrap();
    let manifest = get_json(&core, &format!("/api/books/{id}/pages"));
    assert_eq!(manifest["readingDirection"], "rtl");
    let pages = manifest["pages"].as_array().unwrap();
    let expected = [
        ("2.png", "image/png"),
        ("10.jpg", "image/jpeg"),
        ("11.jpeg", "image/jpeg"),
        ("12.gif", "image/gif"),
        ("13.webp", "image/webp"),
        ("14.avif", "image/avif"),
        ("15.bmp", "image/bmp"),
    ];
    assert_eq!(pages.len(), expected.len());
    for (page, (filename, mime)) in pages.iter().zip(expected) {
        assert_eq!(page["href"], format!("Story/Pages/{filename}"));
        assert_eq!(page["width"], 96);
        assert_eq!(page["height"], 176);
        let response = get(&core, page["url"].as_str().unwrap());
        assert_eq!((response.status, response.mime.as_str()), (200, mime), "{filename}");
        assert!(!response.body.is_empty(), "{filename}");
    }
}

fn extraction_wait(core: &Core, endpoint: &str) -> Value {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        let status = get_json(core, endpoint);
        if matches!(status["state"].as_str(), Some("ready" | "failed" | "cancelled")) {
            return status;
        }
        assert!(Instant::now() < deadline, "extraction did not settle: {status:?}");
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn failed_cbr_page_retries_the_archive_instead_of_reusing_the_failure() {
    for fault in ["truncated", "corrupt"] {
        let profile = Profile::new();
        let core = profile.open();
        let file = profile.write(&format!("{fault}.cbr"), CBR);
        let id = core.store.add_file(&file, None).unwrap();
        let endpoint = format!("/api/local/cbr/{id}/1");
        let page = format!("/api/books/{id}/pages/1");
        // Both copies start as valid imports. Damage the file on disk after
        // indexing so this is a page failure, not an import error.
        let mut damaged = CBR.to_vec();
        if fault == "truncated" {
            damaged.truncate(128);
        } else {
            // A byte in the packed image body of the first archive entry, not
            // in its RAR5 header. This page is second in reading order.
            damaged[128] ^= 0xff;
        }
        fs::write(&file, damaged).unwrap();
        let failed = extraction_wait(&core, &endpoint);
        assert_eq!(failed["state"], "failed");
        assert!(
            failed["message"].as_str().is_some_and(|m| m.contains("CBR") && !m.contains("UnRAR error")),
            "{failed}"
        );
        assert_eq!(get(&core, &page).status, 422);

        fs::write(&file, CBR).unwrap();
        assert_eq!(get_json(&core, &endpoint)["state"], "failed");
        let body = serde_json::to_vec(&serde_json::json!({"action": "retry", "attempt": failed["attempt"]})).unwrap();
        let response = core.handle(&Request { method: "POST", path: &endpoint, query: "", body: &body });
        assert_eq!(response.status, 200);
        let recovered = extraction_wait(&core, &endpoint);
        assert_eq!(recovered["state"], "ready", "{recovered}");
        assert_ne!(recovered["attempt"], failed["attempt"]);
        let response = get(&core, &page);
        assert_eq!(response.status, 200);
        assert_eq!(image::load_from_memory(&response.body).unwrap().width(), 96);
        // The same retry request arriving twice must not replace the fresh job.
        let again = core.handle(&Request { method: "POST", path: &endpoint, query: "", body: &body });
        assert_eq!(serde_json::from_slice::<Value>(&again.body).unwrap()["attempt"], recovered["attempt"]);
    }
}

#[test]
fn opening_an_interrupted_cbr_does_not_serve_stale_page_files() {
    let profile = Profile::new();
    let id = {
        let core = profile.open();
        let file = profile.write("interrupted.cbr", SOLID_CBR);
        core.store.add_file(&file, None).unwrap()
    };
    let cache = profile.0.join("cache/rar").join(&id);
    fs::create_dir_all(cache.join("partial")).unwrap();
    fs::write(cache.join("partial/partial-page"), b"uncommitted from a prior process").unwrap();
    fs::write(cache.join("1"), b"invalid old numbered cache page").unwrap();

    let core = profile.open();
    let endpoint = format!("/api/local/cbr/{id}/1");
    let status = extraction_wait(&core, &endpoint);
    assert_eq!(status["state"], "ready");
    let response = get(&core, &format!("/api/books/{id}/pages/1"));
    assert_eq!(response.status, 200);
    assert_eq!(image::load_from_memory(&response.body).unwrap().width(), 96);
    let deadline = Instant::now() + Duration::from_secs(4);
    while !cache.join("complete-v2").is_file() {
        assert!(Instant::now() < deadline, "the restarted extraction never completed");
        std::thread::sleep(Duration::from_millis(10));
    }
    assert!(!cache.join("partial").exists());
}

#[test]
fn cache_cleanup_follows_committed_library_removals_and_replacements() {
    let profile = Profile::new();
    let library = profile.0.join("shelf");
    fs::create_dir(&library).unwrap();
    // As the library stores it: canonical, which on Windows is a \\?\ path.
    let library = library.canonicalize().unwrap();
    let pdf = library.join("guide.pdf");
    let comic = library.join("comic.cbr");
    fs::write(&pdf, GUIDE).unwrap();
    fs::write(&comic, CBR).unwrap();
    let (pdf_id, comic_id) = {
        let core = profile.open();
        core.store.add_folder(&library).unwrap();
        let pdf_id = core.store.add_file(&pdf, None).unwrap();
        let comic_id = core.store.add_file(&comic, None).unwrap();
        core.store.link_server_id(&comic_id, "linked-cbr").unwrap();
        let response = core.handle(&Request {
            method: "PUT",
            path: "/api/books/linked-cbr/progress",
            query: "",
            body: br#"{"totalProgression":0.5,"locator":{"href":"Issue/pages/2.png","locations":{"position":1}}}"#,
        });
        assert_eq!(response.status, 200);
        (pdf_id, comic_id)
    };
    let cache = profile.0.join("cache");
    let keys = [
        format!("pages/{pdf_id}/old-pdf.jpg"),
        format!("pages/{comic_id}/old-local.jpg"),
        "pages/linked-cbr/old-server-key.jpg".into(),
        format!("rar/{comic_id}/0"),
    ];
    for key in &keys {
        let file = cache.join(key);
        fs::create_dir_all(file.parent().unwrap()).unwrap();
        fs::write(file, b"derived data").unwrap();
    }
    let core = profile.open();
    for key in &keys {
        assert!(cache.join(key).exists(), "live entry missing before removal: {key}");
    }

    // Replacing a PDF in place commits a new book identity and removes the old
    // variant directory, but leaves the replacement bytes alone.
    fs::write(&pdf, SCAN).unwrap();
    let replacement = core.store.add_file(&pdf, Some(&library)).unwrap();
    assert_ne!(replacement, pdf_id);
    assert!(!cache.join(&keys[0]).exists());
    assert_eq!(fs::read(&pdf).unwrap(), SCAN);

    core.store.remove_folder(&library).unwrap();
    assert!(core.store.books().is_empty());
    for key in &keys {
        assert!(!cache.join(key).exists(), "derived entry survived removal: {key}");
    }
    assert_eq!(fs::read(&comic).unwrap(), CBR);
    assert_eq!(fs::read(&pdf).unwrap(), SCAN);
    assert_eq!(core.store.state("linked-cbr").progress.unwrap().total_progression, 0.5);
}

#[test]
fn serves_pdf_fixtures_to_the_inspector_byte_for_byte() {
    let profile = Profile::new();
    let core = profile.open();
    for (name, bytes) in [("guide.pdf", GUIDE), ("rotated-scan.pdf", SCAN), ("locked.pdf", LOCKED)] {
        let id = core.store.add_file(&profile.write(name, bytes), None).expect(name);
        assert_eq!(core.store.book(&id).unwrap().kind, Kind::Pdf, "{name}");
        let path = format!("/api/books/{id}");
        assert_eq!(get_json(&core, &path)["pdfImport"]["state"], "pending", "{name}");
        let response =
            core.handle_with_range(&request(&format!("{path}/file")), Some(&format!("bytes=0-{}", bytes.len() - 1)));
        assert_eq!((response.status, response.mime.as_str()), (206, "application/pdf"), "{name}");
        assert_eq!(response.body, bytes, "{name}");
        assert_eq!(get(&core, &format!("{path}/pages/0")).status, 404, "{name}");
    }
}

#[test]
fn rejects_wrong_signatures_and_truncated_archives() {
    let profile = Profile::new();
    let core = profile.open();
    for (extension, good) in [("epub", EPUB3), ("cbz", CBZ), ("cbr", SOLID_CBR)] {
        let truncated = profile.write(&format!("truncated.{extension}"), &good[..16]);
        assert!(core.store.add_file(&truncated, None).is_err(), "{extension}");
    }
    for extension in ["epub", "cbz", "cbr", "pdf"] {
        let corrupt = profile.write(&format!("corrupt.{extension}"), b"This is plain fixture text.\n");
        assert!(core.store.add_file(&corrupt, None).is_err(), "{extension}");
    }
    assert!(core.store.books().is_empty());
}

#[test]
fn parsers_handle_truncated_and_boundary_inputs() {
    use monterrey_core::{comic::ComicInfo, epub::Epub, pdf::byte_range, util::percent_decode};

    let profile = Profile::new();
    for len in (0..EPUB3.len()).step_by(11) {
        let file = profile.write("prefix.epub", &EPUB3[..len]);
        let _ = Epub::open(&file);
    }

    let xml = "<ComicInfo><Title>椿 &amp; Oak</Title><Series>Fixtures</Series></ComicInfo>";
    for len in (0..xml.len()).filter(|&n| xml.is_char_boundary(n)) {
        let _ = ComicInfo::parse(&xml[..len]);
    }
    assert_eq!(ComicInfo::parse(xml).title, "椿 & Oak");

    for start in [0, 1, (1 << 20) - 1, 1 << 20, u64::MAX - 1, u64::MAX] {
        for end in [0, 1, (1 << 20) - 1, 1 << 20, u64::MAX] {
            for size in [0, 1, 1 << 20, u64::MAX] {
                let value = format!("bytes={start}-{end}");
                if let Some((from, to)) = byte_range(&value, size) {
                    assert_eq!(from, start);
                    assert!(from < to && to <= size && to - from <= (1 << 20));
                }
            }
        }
    }

    for byte in 0..=255 {
        let value = format!("%{byte:02x}");
        assert_eq!(percent_decode(&value), String::from_utf8_lossy(&[byte]));
    }
    for invalid in ["%", "%A", "%GG", "%é", "%A😀"] {
        assert_eq!(percent_decode(invalid), invalid);
    }
}

#[test]
fn ships_small_inputs_for_configurable_limit_tests() {
    let mut archive = zip::ZipArchive::new(Cursor::new(LOW_LIMIT)).unwrap();
    assert_eq!(archive.len(), 9);
    let mut first_page = Vec::new();
    archive.by_name("1.png").unwrap().read_to_end(&mut first_page).unwrap();
    let size = imagesize::blob_size(&first_page).unwrap();
    assert_eq!((size.width, size.height), (65, 65));
}
