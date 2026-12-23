//! Kindle, FB2 and text files opened as EPUBs (B11.4, B11.5).

use std::fs;
use std::path::Path;

use monterrey_core::{Core, Request, Store};

const EPUB: &[u8] = include_bytes!("fixtures/epub3.epub");

/// Enough of a MOBI for the check before Calibre. `drm` is its encryption.
fn kindle(drm: u8, text: &str) -> Vec<u8> {
    let mut b = vec![0u8; 86];
    b[60..68].copy_from_slice(b"BOOKMOBI");
    b[77] = 1;
    b[81] = 86;
    let mut first = [0u8; 16];
    first[13] = drm;
    b.extend(first);
    b.extend(text.as_bytes());
    b
}

fn store(dir: &Path) -> Store {
    Store::open(dir.join("profile"), dir.join("cache"))
}

#[test]
fn text_opens_with_chapters_and_keeps_its_record() {
    let dir = tempfile::tempdir().unwrap();
    let store = store(dir.path());
    let tale = dir.path().join("My Tale.txt");
    fs::write(&tale, "CHAPTER I\n\nOnce.\n\nCHAPTER II\n\nThe end.").unwrap();
    let id = store.add_file(&tale, None).unwrap();
    let book = store.book(&id).unwrap();
    assert_eq!((book.title.as_str(), book.toc.len(), book.kind.format()), ("My Tale", 2, "epub"));
    assert_eq!(book.toc[1].title, "CHAPTER II");
    assert!(book.identifiers.is_empty(), "{:?}", book.identifiers);
    assert_eq!(store.add_file(&tale, None).unwrap(), id);

    let empty = dir.path().join("empty.md");
    fs::write(&empty, "\n").unwrap();
    assert_eq!(store.add_file(&empty, None).unwrap_err(), "The file has no text.");
}

#[test]
fn a_folder_lists_kindle_books_but_not_notes_or_copies() {
    let dir = tempfile::tempdir().unwrap();
    let books = dir.path().join("books");
    fs::create_dir(&books).unwrap();
    fs::write(books.join("README.md"), "# Not a book").unwrap();
    fs::write(books.join("One.epub"), EPUB).unwrap();
    fs::write(books.join("One.mobi"), kindle(0, "the same")).unwrap();
    fs::write(books.join("Two.azw3"), kindle(0, "another")).unwrap();
    fs::write(books.join("Locked.azw3"), kindle(2, "")).unwrap();
    fs::write(books.join("Broken.mobi"), "hello").unwrap();

    let store = store(dir.path());
    store.set_ebook_convert(Some(dir.path().join("ebook-convert")));
    let failed = |report: &monterrey_core::store::ScanReport| {
        let mut all: Vec<_> = report
            .failed
            .iter()
            .map(|(p, e)| (p.file_name().unwrap().to_string_lossy().into_owned(), e.clone()))
            .collect();
        all.sort();
        all
    };
    let report = store.add_folder(&books).unwrap();
    let why = failed(&report);
    assert_eq!(report.added, 1, "{why:?}");
    assert_eq!(why.iter().map(|(n, _)| n.as_str()).collect::<Vec<_>>(), ["Broken.mobi", "Locked.azw3", "Two.azw3"]);
    assert!(why[0].1.contains("isn’t a readable Kindle"), "{why:?}");
    assert!(why[1].1.contains("DRM"), "{why:?}");
    assert!(why[2].1.contains("need Calibre"), "{why:?}");

    // Calibre is installed: the next scan reads the book.
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let sample = dir.path().join("sample.epub");
        fs::write(&sample, EPUB).unwrap();
        let program = dir.path().join("ebook-convert");
        let script = |body: &str| {
            fs::write(&program, format!("#!/bin/sh\n{body}\n")).unwrap();
            fs::set_permissions(&program, fs::Permissions::from_mode(0o755)).unwrap();
        };
        script("echo working; echo 'ValueError: no' >&2; exit 1");
        assert!(failed(&store.scan_folder(&books))[2].1.ends_with("ValueError: no"));
        // Calibre 7.6 on Python 3.12 (Ubuntu 24.04) fails at EPUB 3, whatever the book.
        script(&format!(
            "case \"$*\" in *--epub-version=3*) echo upgrade_to_epub3; exit 1;; esac\ncp '{}' \"$2\"",
            sample.display()
        ));
        // The same process doesn't try a book again that Calibre refused; a new one does.
        assert!(failed(&store.scan_folder(&books))[2].1.ends_with("ValueError: no"));
        let store = Store::open(dir.path().join("profile"), dir.path().join("cache"));
        store.set_ebook_convert(Some(program));
        let report = store.scan_folder(&books);
        assert_eq!((report.added, report.failed.len()), (1, 2), "{:?}", report.failed);
        assert!(store.books().iter().any(|b| b.path.ends_with("Two.azw3") && b.page_count > 0));
    }
}

// B11.6: a Calibre library brings its series, tags, ratings and covers.
#[test]
fn a_calibre_library_brings_its_details() {
    let shared: serde_json::Value =
        serde_json::from_str(include_str!("../../../design/calibre-metadata.json")).unwrap();
    let opf = shared["cases"][0]["opf"].as_str().unwrap();
    let dir = tempfile::tempdir().unwrap();
    let books = dir.path().join("Calibre");
    let one = books.join("Ada Marsh/The Second Paper Garden (12)");
    let two = books.join("Ada Marsh/Untitled (13)");
    fs::create_dir_all(&one).unwrap();
    fs::create_dir_all(&two).unwrap();
    fs::write(one.join("Second.epub"), EPUB).unwrap();
    fs::write(one.join("Second.mobi"), kindle(0, "the same book")).unwrap();
    fs::write(two.join("Paper.pdf"), include_bytes!("fixtures/untitled.pdf")).unwrap();
    // A folder with only a cover isn't a comic of one page.
    let bare = books.join("Ada Marsh/Only a cover (14)");
    fs::create_dir_all(&bare).unwrap();
    fs::write(bare.join("cover.jpg"), "picture").unwrap();
    for at in [&one, &two, &bare] {
        fs::write(at.join("metadata.opf"), opf).unwrap();
    }
    let store = store(dir.path());
    let report = store.add_folder(&books).unwrap();
    assert_eq!((report.added, report.failed.len()), (2, 0), "{:?}", report.failed);
    for book in store.books() {
        assert_eq!((book.title.as_str(), book.series.as_str()), ("The Second Paper Garden", "The Paper Garden"));
        assert_eq!((book.series_index, book.year), (Some(2.0), Some(1994)));
        assert_eq!((book.authors.len(), book.credits.genres.len()), (2, 2));
    }
    assert_eq!(store.scan_folder(&books).failed.len(), 0);

    // What the reading history file is made from (B11.8).
    let core = Core::new(store);
    let get = |query| {
        let r = core.handle(&Request { method: "GET", path: "/api/me/history", query, body: b"" });
        serde_json::from_slice::<serde_json::Value>(&r.body).unwrap()
    };
    let mine = get("");
    assert_eq!(mine.as_array().unwrap().len(), 2);
    assert_eq!((&mine[0]["rating"], &mine[0]["isbns"][0]), (&4.into(), &"9780000000019".into()));
    assert_eq!(get("of=all").as_array().unwrap().len(), 2);
}
