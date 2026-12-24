//! Copies of books in a folder: as they are, as CBZ, and converted (B17.6, B17.8).
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

fn call(core: &Core, method: &str, path: &str, body: Value) -> (u16, Value) {
    let body = serde_json::to_vec(&body).unwrap();
    let response = core.handle(&Request { method, path, query: "", body: &body });
    (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
}

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures").join(name)
}

struct Desk {
    dir: tempfile::TempDir,
    core: Core,
    out: PathBuf,
}

impl Desk {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::new(Store::open(dir.path().join("data"), dir.path().join("cache")));
        let out = dir.path().join("drive");
        fs::create_dir(&out).unwrap();
        fs::create_dir_all(core.store.data_dir()).unwrap();
        core.set_copies_folder(out.to_str().unwrap()).unwrap();
        Self { dir, core, out }
    }

    /// Runs one job to its end, and gives each copy's state, file and message.
    fn copy(&self, ids: &[String], preset: &str, pattern: &str) -> Vec<(String, String, String)> {
        let request = json!({"books": ids, "preset": preset, "pattern": pattern});
        let (status, answer) = call(&self.core, "POST", "/api/local/copies", request);
        assert_eq!(status, 200, "{answer}");
        let started = Instant::now();
        loop {
            let (_, state) = call(&self.core, "GET", "/api/local/copies", Value::Null);
            if state["job"]["running"] == false {
                let text = |v: &Value| v.as_str().unwrap_or_default().replace('\\', "/");
                return state["job"]["items"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|i| (text(&i["state"]), text(&i["file"]), text(&i["message"])))
                    .collect();
            }
            assert!(started.elapsed() < Duration::from_secs(120), "{state}");
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    fn files(&self) -> Vec<String> {
        fn walk(root: &Path, dir: &Path, out: &mut Vec<String>) {
            for entry in fs::read_dir(dir).unwrap().flatten() {
                if entry.path().is_dir() {
                    walk(root, &entry.path(), out);
                } else {
                    out.push(entry.path().strip_prefix(root).unwrap().to_string_lossy().replace('\\', "/"));
                }
            }
        }
        let mut out = Vec::new();
        walk(&self.out, &self.out, &mut out);
        out.sort();
        out
    }
}

/// The pages of a book as the reader gets them.
fn pages(core: &Core, id: &str) -> Vec<(u64, u64)> {
    let (status, pages) = call(core, "GET", &format!("/api/books/{id}/pages"), Value::Null);
    assert_eq!(status, 200, "{pages}");
    let size = |page: &Value| (page["width"].as_u64().unwrap(), page["height"].as_u64().unwrap());
    pages["pages"].as_array().unwrap().iter().map(size).collect()
}

#[test]
fn comics_become_cbz_with_every_page() {
    let desk = Desk::new();
    let folder = desk.dir.path().join("Loose pages");
    fs::create_dir(&folder).unwrap();
    for (n, side) in [(1, 30), (2, 40), (10, 50)] {
        image::RgbImage::new(side, 60).save(folder.join(format!("{n}.png"))).unwrap();
    }
    fs::write(folder.join("notes.txt"), "not a page").unwrap();
    fs::write(folder.join("ComicInfo.xml"), "<ComicInfo><Title>Loose</Title><Writer>Ann</Writer></ComicInfo>").unwrap();
    let add = |path: &Path| desk.core.store.add_file(path, None).unwrap();
    let ids = [
        add(&fixture("solid.cbr")),
        add(&folder),
        add(&fixture("nested.cbz")),
        add(&fixture("comics/Issue 2.cb7")),
        add(&fixture("comics/Issue 10.cbt")),
    ];
    let before = fs::read(fixture("nested.cbz")).unwrap();

    let made = desk.copy(&ids, "cbz", "{title}");
    assert!(made.iter().all(|(state, file, _)| state == "saved" && file.ends_with(".cbz")), "{made:?}");
    // A CBZ stays the file it was, and nothing else is left behind.
    assert_eq!(fs::read(desk.out.join(&made[2].1)).unwrap(), before);
    assert_eq!(desk.files().len(), ids.len());

    let again = Core::new(Store::open(desk.dir.path().join("data2"), desk.dir.path().join("cache2")));
    let loose = again.store.add_file(&desk.out.join(&made[1].1), None).unwrap();
    assert_eq!(pages(&again, &loose), [(30, 60), (40, 60), (50, 60)]);
    let (_, detail) = call(&again, "GET", &format!("/api/books/{loose}"), Value::Null);
    assert_eq!((&detail["title"], &detail["authors"][0]), (&json!("Loose"), &json!("Ann")));
    let solid = again.store.add_file(&desk.out.join(&made[0].1), None).unwrap();
    assert_eq!(again.store.book(&solid).unwrap().pages.len(), desk.core.store.book(&ids[0]).unwrap().pages.len());

    // Saved again, they're already there.
    let made = desk.copy(&ids, "cbz", "{title}");
    assert!(made.iter().all(|(state, ..)| state == "there"), "{made:?}");
    assert_eq!(desk.files().len(), ids.len());
}

#[test]
fn one_issue_of_an_archive_is_a_cbz_of_its_own() {
    let desk = Desk::new();
    desk.core.store.add_file(&fixture("issues.cbr"), None).unwrap();
    let books = desk.core.store.books();
    assert!(books.len() > 1);
    let ids: Vec<String> = books.iter().map(|b| b.id.clone()).collect();
    let made = desk.copy(&ids, "same", "{series}/{title}");
    assert!(made.iter().all(|(state, file, _)| state == "saved" && file.ends_with(".cbz")), "{made:?}");
    assert_eq!(desk.files().len(), books.len());
    for (book, (_, file, _)) in books.iter().zip(&made) {
        let zip = zip::ZipArchive::new(fs::File::open(desk.out.join(file)).unwrap()).unwrap();
        let count = zip.file_names().filter_map(Result::ok).filter(|n| *n != "ComicInfo.xml").count();
        assert_eq!(count, book.pages.len());
    }
}

#[test]
fn copies_keep_other_files_and_say_what_failed() {
    let desk = Desk::new();
    let own = desk.dir.path().join("own.epub");
    fs::copy(fixture("epub3.epub"), &own).unwrap();
    let gone = desk.dir.path().join("gone.epub");
    fs::copy(fixture("typography.epub"), &gone).unwrap();
    let ids = [desk.core.store.add_file(&own, None).unwrap(), desk.core.store.add_file(&gone, None).unwrap()];
    fs::remove_file(&gone).unwrap();
    // Someone else's file has the name.
    fs::write(desk.out.join("Book.epub"), "mine").unwrap();
    let made = desk.copy(&ids, "same", "Book");
    assert_eq!((made[0].0.as_str(), made[0].1.as_str()), ("saved", "Book (2).epub"));
    assert_eq!(made[1].0, "failed");
    assert!(made[1].2.contains("missing"), "{}", made[1].2);
    assert_eq!(fs::read(desk.out.join("Book.epub")).unwrap(), b"mine");
    assert_eq!(fs::read(desk.out.join("Book (2).epub")).unwrap(), fs::read(&own).unwrap());
    assert_eq!(desk.copy(&ids[..1], "same", "Book")[0].0, "there");
    assert_eq!(desk.files(), ["Book (2).epub", "Book.epub"]);

    let (_, preview) = call(
        &desk.core,
        "POST",
        "/api/local/copies/preview",
        json!({"books": ids, "preset": "azw3", "pattern": "Kindle/{title}"}),
    );
    assert!(preview["names"][0].as_str().unwrap().ends_with(".azw3"), "{preview}");
    for bad in [json!({"books": []}), json!({"books": ids, "pattern": "a", "preset": "exe"})] {
        assert_eq!(call(&desk.core, "POST", "/api/local/copies", bad).0, 400);
    }
    // The drive was pulled out: its folder isn't made again.
    fs::remove_dir_all(&desk.out).unwrap();
    let request = json!({"books": ids, "preset": "same", "pattern": "x"});
    assert_eq!(call(&desk.core, "POST", "/api/local/copies", request).0, 409);
    assert!(!desk.out.exists());
}

/// With a Calibre on the PATH, as on the CI's Linux and in the cloud; skipped without.
#[test]
fn calibre_presets_make_books_that_pass_their_check() {
    let desk = Desk::new();
    if call(&desk.core, "GET", "/api/local/copies", Value::Null).1["calibre"] != true {
        eprintln!("skipped: no Calibre here");
        return;
    }
    let text = desk.dir.path().join("Harbour.txt");
    fs::write(&text, "The keeper wrote down the wind, the hour and the state of the sea.\n\n".repeat(40)).unwrap();
    let id = desk.core.store.add_file(&text, None).unwrap();
    for (preset, ext) in [("epub", "epub"), ("small-epub", "epub"), ("azw3", "azw3")] {
        let made = desk.copy(std::slice::from_ref(&id), preset, &format!("{preset}/{{title}}"));
        assert_eq!(made[0], ("saved".into(), format!("{preset}/Harbour.{ext}"), String::new()));
    }
    assert_eq!(desk.files().len(), 3);
}
