//! What Monterrey keeps on this computer, where, and how much room it takes (B17.3).
//! Settings names each part and says what backups and sync include.

use std::fs;
use std::path::{Path, PathBuf};

use serde_json::{Value, json};

use crate::api::{Core, Response};
use crate::book_text;
use crate::file_details::ORIGINALS;

/// Derived files that can be cleared, with their folders and files in the cache folder.
const CACHES: [(&str, &[&str]); 3] = [
    ("pages", &["rar", "pages", "opds-pages"]),
    ("web-covers", &["server-covers", "gutenberg-covers", "manga-covers", "comic-covers", "opds-covers"]),
    ("gutenberg-catalog", &["gutenberg-catalog.csv"]),
];

/// The parts of the data folder with a line of their own; the rest is counted together.
const DATA: [(&str, &[&str]); 9] = [
    (
        "library",
        &[
            "library.json",
            "library.json.bak",
            "state.json",
            "state.json.bak",
            "server.json",
            "server.json.bak",
            "servers.json",
            "servers.json.bak",
            "windows.json",
            "windows.json.bak",
            "updates.json",
        ],
    ),
    ("notes", &["quotes.sqlite3", "quotes.sqlite3-wal", "quotes.sqlite3-shm", "quotes.sqlite3-journal"]),
    ("text", &book_text::FILES),
    ("covers", &["covers"]),
    ("books", &["gutenberg", "catalogs", "free-comics", "news", "news.json"]),
    ("downloads", &["downloads"]),
    (ORIGINALS, &[ORIGINALS]),
    ("converted", &["converted"]),
    ("reading", &["reading-fonts", "dictionaries"]),
];

/// Bytes in a file or a folder. Links are never followed, so nothing outside is counted.
fn size(path: &Path) -> u64 {
    let Ok(meta) = path.symlink_metadata() else { return 0 };
    if meta.is_file() {
        return meta.len();
    }
    if !meta.is_dir() {
        return 0;
    }
    fs::read_dir(path).map_or(0, |entries| entries.flatten().map(|entry| size(&entry.path())).sum())
}

fn sizes(root: &Path, names: &[&str]) -> u64 {
    names.iter().map(|name| size(&root.join(name))).sum()
}

/// One folder or file of its own can be shown; several share the folder they're in.
fn place(root: &Path, names: &[&str]) -> PathBuf {
    if let [only] = names { root.join(only) } else { root.to_path_buf() }
}

impl Core {
    pub(crate) fn storage(&self) -> Response {
        let (data, cache) = (self.store.data_dir(), self.store.cache_dir());
        let (_, budget, _) = self.store.cache_usage();
        let mut items: Vec<Value> = Vec::new();
        let mut known = 0;
        for (id, names) in DATA {
            let bytes = sizes(data, names);
            known += bytes;
            items.push(json!({"id": id, "path": place(data, names), "bytes": bytes}));
        }
        // Whatever else is there: the engine for AI Upscale, the log and, on Linux and Windows,
        // the web view's own storage, which holds the appearance and typography settings.
        let rest = if cache.starts_with(data) { size(cache) } else { 0 };
        let other = size(data).saturating_sub(known + rest);
        items.push(json!({"id": "other", "path": data, "bytes": other}));
        for (id, names) in CACHES {
            items.push(json!({"id": id, "path": place(cache, names), "bytes": sizes(cache, names), "cache": true}));
        }
        Response::json(&json!({
            "data": data,
            "cache": cache,
            "items": items,
            // Pages and covers share it: the least recently used go first.
            "cacheLimit": budget,
            "downloadLimit": self.server.storage_limit(),
        }))
        .no_store()
    }

    /// Clears one cache, or deletes the index for searching inside books, which turns that
    /// off. Books, notes and downloads can't be named here.
    pub(crate) fn clear_storage(&self, id: &str) -> Response {
        if id == "text" {
            return match self.text.delete() {
                Ok(()) => self.storage(),
                Err(why) => Response::error(507, &format!("The search index couldn’t be deleted: {why}")),
            };
        }
        if id == ORIGINALS {
            let path = self.store.data_dir().join(ORIGINALS);
            return match fs::remove_dir_all(&path) {
                Err(why) if path.exists() => Response::error(507, &format!("They couldn’t all be deleted: {why}")),
                _ => self.storage(),
            };
        }
        let Some((_, names)) = CACHES.into_iter().find(|(cache, _)| *cache == id) else {
            return Response::error(404, "Only a cache can be cleared.");
        };
        let root = self.store.cache_dir();
        let mut cleared = self.store.cache.clear(names);
        for name in names.iter().filter(|name| matches!(**name, "opds-pages" | "gutenberg-catalog.csv")) {
            let path = root.join(name);
            let Ok(meta) = path.symlink_metadata() else { continue };
            let removed = if meta.is_dir() { fs::remove_dir_all(&path) } else { fs::remove_file(&path) };
            cleared &= removed.is_ok();
        }
        if cleared {
            self.storage()
        } else {
            Response::error(507, "Some of it is still in use or couldn't be removed. Close the comic and try again.")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Request, Store};

    fn call(core: &Core, method: &str, path: &str) -> (u16, Value) {
        let response = core.handle(&Request { method, path, query: "", body: b"" });
        (response.status, serde_json::from_slice(&response.body).unwrap_or(Value::Null))
    }

    fn bytes(report: &Value, id: &str) -> u64 {
        report["items"].as_array().unwrap().iter().find(|item| item["id"] == id).unwrap()["bytes"].as_u64().unwrap()
    }

    #[test]
    fn storage_is_counted_and_only_caches_clear() {
        let dir = tempfile::tempdir().unwrap();
        let (data, cache) = (dir.path().join("data"), dir.path().join("cache"));
        let write = |path: PathBuf, size: usize| {
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, vec![7; size]).unwrap();
        };
        write(data.join("gutenberg/books/1/a.epub"), 500);
        write(data.join("downloads/b.epub"), 40);
        write(data.join("monterrey.log"), 9);
        write(cache.join("server-covers/x-sm-1.jpg"), 30);
        write(cache.join("gutenberg-covers/35.jpg"), 20);
        write(cache.join("opds-pages/a1/1.jpg"), 60);
        write(cache.join("gutenberg-catalog.csv"), 70);
        write(cache.join("unrelated/keep.txt"), 5);
        let core = Core::new(Store::open(data.clone(), cache.clone()));

        let (status, report) = call(&core, "GET", "/api/local/storage");
        assert_eq!(status, 200);
        assert_eq!(bytes(&report, "books"), 500);
        assert_eq!(bytes(&report, "downloads"), 40);
        assert_eq!(bytes(&report, "other"), 9);
        assert_eq!(bytes(&report, "pages"), 60);
        assert_eq!(bytes(&report, "gutenberg-catalog"), 70);
        // The covers of server books that aren't there any more went when the core opened.
        assert_eq!(bytes(&report, "web-covers"), 20);
        assert_eq!(report["cacheLimit"], 2u64 << 30);

        for cache in ["pages", "web-covers", "gutenberg-catalog"] {
            let (status, report) = call(&core, "DELETE", &format!("/api/local/storage/{cache}"));
            assert_eq!((status, bytes(&report, cache)), (200, 0), "{cache}");
        }
        for kept in ["books", "downloads", "notes", "library", "other", "", "..", "unrelated"] {
            assert_eq!(call(&core, "DELETE", &format!("/api/local/storage/{kept}")).0, 404, "{kept}");
        }
        assert!(data.join("gutenberg/books/1/a.epub").is_file() && data.join("downloads/b.epub").is_file());
        assert!(cache.join("unrelated/keep.txt").is_file());
        assert_eq!(core.store.cache_usage().0, 0);
    }

    #[test]
    #[cfg(unix)]
    fn a_link_in_the_cache_is_neither_counted_nor_followed() {
        let dir = tempfile::tempdir().unwrap();
        let (cache, outside) = (dir.path().join("cache"), dir.path().join("books"));
        fs::create_dir_all(&cache).unwrap();
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join("mine.epub"), b"a book").unwrap();
        std::os::unix::fs::symlink(&outside, cache.join("opds-pages")).unwrap();
        let core = Core::new(Store::open(dir.path().join("data"), cache));
        assert_eq!(bytes(&call(&core, "GET", "/api/local/storage").1, "pages"), 0);
        call(&core, "DELETE", "/api/local/storage/pages");
        assert_eq!(fs::read(outside.join("mine.epub")).unwrap(), b"a book");
    }
}
