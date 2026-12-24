//! The local library and reading state, kept as two JSON files in the data folder:
//!
//! - `library.json`: folders and the books found in them (metadata, contents, pages);
//! - `state.json`: shelves, positions, bookmarks, highlights, collections and reading settings.
//!
//! Both are small, so each change rewrites the file (atomically, via a temporary
//! file). Book ids come from the file's fingerprint, so a moved or re-added file
//! keeps its place and highlights.

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::{fs, io};

use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::cache::Cache;
use crate::calibre;
use crate::catalog::{Overlay, Versioned};
use crate::comic;
use crate::comic_dates::{Hints, date_all};
use crate::comic_names;
use crate::convert::{self, Converter};
use crate::epub::{Epub, Meta};
use crate::images::{COVER_SIZES, resize_jpeg};
use crate::model::{Book, Kind, PageInfo};
use crate::mounts::Mounts;
use crate::notes::Target;
use crate::pdf::{self, ImportResult};
use crate::profile::{BLOCKED, Profile, ProfileFile};
use crate::quotes::Quotes;
use crate::series::Tagged;
use crate::util::{fingerprint, now_ms, sort_name, sort_title};

#[path = "backup.rs"]
mod backup;
#[path = "personal.rs"]
mod personal;

pub(crate) use personal::{List, ListEntry, UserItem, valid_id};

#[derive(Clone, Default, Serialize, Deserialize)]
struct LibraryFile {
    #[serde(default)]
    folders: Vec<PathBuf>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    folder_mounts: BTreeMap<PathBuf, PathBuf>,
    /// books, comics or manga, where the reader chose (B10.1).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    folder_kinds: BTreeMap<PathBuf, String>,
    #[serde(default)]
    books: BTreeMap<String, Book>,
    /// The ids of books whose files Monterrey changed (B17.7), by what each new file's
    /// fingerprint would make them, so a file that is moved or read again is still the same book.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    kept_ids: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    overlays: BTreeMap<String, Versioned<Option<Overlay>>>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    hidden: BTreeMap<String, Versioned<bool>>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    saved_searches: BTreeMap<String, Versioned<Option<String>>>,
}

#[derive(Debug, Default, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Progress {
    pub locator: Value,
    pub total_progression: f64,
    pub progress_updated_at: i64,
    /// Where it was read, for positions synced from another device ("iPad").
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub device_name: String,
}

#[derive(Default, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncItem {
    pub seq: i64,
    pub book_id: String,
    pub kind: String,
    pub id: String,
    pub updated_at: i64,
    pub value: Value,
}

#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Bookmark {
    locator: Value,
    created_at: i64,
}

#[derive(Default, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BookState {
    #[serde(default)]
    pub status: String,
    #[serde(default)]
    pub status_updated_at: i64,
    #[serde(default)]
    pub last_opened_at: Option<i64>,
    #[serde(default)]
    pub progress: Option<Progress>,
    #[serde(default)]
    pub highlights: BTreeMap<String, SyncItem>,
    /// Bookmarks and page notes (B4.2).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub marks: BTreeMap<String, SyncItem>,
    /// Bookmarks as they were kept before they synced; only read, from older profiles and
    /// backups, by `keep_bookmarks`.
    #[serde(default, skip_serializing)]
    bookmarks: BTreeMap<String, Bookmark>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub comic_view: Option<ComicView>,
    #[serde(default)]
    pub comic_view_updated_at: i64,
    #[serde(default, skip_serializing)]
    bookmark_deletions: BTreeMap<String, i64>,
    /// The review ("review/") and the times it was read ("reading/<id>") (B10.8).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub diary: BTreeMap<String, SyncItem>,
}

impl BookState {
    /// Turns the bookmarks of an older profile or backup into marks of `book`.
    fn keep_bookmarks(&mut self, book: &str) {
        let kept = std::mem::take(&mut self.bookmarks).into_iter().map(|(id, b)| {
            let value = serde_json::json!({"kind": "bookmark", "deleted": false, "locator": b.locator, "note": "",
                "createdAt": b.created_at});
            (id, b.created_at, value)
        });
        let removed = std::mem::take(&mut self.bookmark_deletions)
            .into_iter()
            .map(|(id, at)| (id, at, serde_json::json!({"kind": "bookmark", "deleted": true})));
        for (id, updated_at, value) in kept.chain(removed) {
            if self.marks.get(&id).is_none_or(|old| old.updated_at <= updated_at) {
                let item =
                    SyncItem { seq: 0, book_id: book.into(), kind: "mark".into(), id: id.clone(), updated_at, value };
                self.marks.insert(id, item);
            }
        }
    }
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ComicView {
    pub layout: String,
    pub direction: String,
    pub fit: String,
    pub zoom: f64,
    /// Behind the pages (B8.7): theme, black, white, paper or edge; missing in
    /// views saved before, which follow the reading theme.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub background: String,
    /// Hide plain white or black borders; the file is never changed.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub trim: bool,
    /// Pages after which the pairs move on by one (B8.8), in order.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub shifts: Vec<u32>,
    /// A wide page shown alone: whole, split or rotate.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub wide: String,
    /// A vertical strip's share of the width, in percent (B8.2).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub strip: Option<u8>,
    /// Brightness, contrast, sharpness and greyscale (B8.10).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub look: Option<PageLook>,
    /// Each tap moves to the next panel (B8.11).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub panels: bool,
}

/// For faded scans and e-ink: brightness and contrast in percent from -50 to 50,
/// sharpness from 0 (off) to 3 (strong).
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PageLook {
    pub brightness: i8,
    pub contrast: i8,
    pub sharpness: u8,
    pub greyscale: bool,
}

impl ComicView {
    pub(crate) fn valid(&self) -> bool {
        matches!(self.layout.as_str(), "auto" | "single" | "spread" | "scroll")
            && matches!(self.direction.as_str(), "book" | "ltr" | "rtl")
            && matches!(self.fit.as_str(), "page" | "width" | "height" | "original")
            && matches!(self.background.as_str(), "" | "theme" | "black" | "white" | "paper" | "edge")
            && matches!(self.wide.as_str(), "" | "whole" | "split" | "rotate")
            && matches!(self.strip, None | Some(60 | 75 | 100))
            && self.look.as_ref().is_none_or(|look| {
                (-50..=50).contains(&look.brightness) && (-50..=50).contains(&look.contrast) && look.sharpness <= 3
            })
            && self.shifts.len() <= 10_000
            && self.shifts.windows(2).all(|pair| pair[0] < pair[1])
            && (1.0..=4.0).contains(&self.zoom)
    }
}

#[derive(Default, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Settings {
    /// The reader settings (format v2: only values the reader chose).
    pub settings: Value,
    pub updated_at: i64,
}

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct StateFile {
    #[serde(default)]
    books: BTreeMap<String, BookState>,
    #[serde(default)]
    settings: Option<Settings>,
    /// Recent reading-speed samples (words per minute), newest last.
    #[serde(default)]
    speed_samples: Vec<f64>,
    /// Collection name -> book id -> when added.
    #[serde(default)]
    collections: BTreeMap<String, BTreeMap<String, i64>>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    collection_deletions: BTreeMap<String, BTreeMap<String, i64>>,
    #[serde(default, skip_serializing_if = "MangaState::is_empty")]
    manga: MangaState,
    /// OPDS catalogs the reader added (SA-1), oldest first. Passwords, and addresses with
    /// a key in them, are in the keychain.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    catalogs: Vec<crate::opds::SavedCatalog>,
    /// The KOReader sync server for books on this computer (B12.2).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    koreader: Option<crate::koreader::Account>,
    /// Comics read from a catalog without downloading them, last opened last (B13.4).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    streams: Vec<crate::opds::Stream>,
    /// The catalog each book downloaded from one came from (B13.8).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    origins: BTreeMap<String, crate::opds::Origin>,
    /// Saved filters, shelves, the order of collections and goals, by "kind/id" (B10.3, B10.5).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    items: BTreeMap<String, UserItem>,
    /// Reading lists kept on this computer (B10.6).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    lists: BTreeMap<String, List>,
    /// Time spent reading here (B10.9), by session.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    sessions: BTreeMap<String, personal::Session>,
    /// When each series was last looked at, so its books stop being new (B10.14).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    series_seen: BTreeMap<String, i64>,
    #[serde(default)]
    seq: i64,
}

/// The Manga page's choices, kept on this device only.
#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct MangaState {
    /// Where the reader is, as an ISO 3166 code ("" = not chosen, "ZZ" = elsewhere).
    #[serde(default)]
    pub(crate) country: String,
    /// Followed series by AniList id, oldest first.
    #[serde(default)]
    pub(crate) follows: Vec<u32>,
    /// Followed free comics that are still published (free_comics.rs).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) comics: Vec<ComicFollow>,
}

#[derive(Clone, Serialize, Deserialize)]
pub(crate) struct ComicFollow {
    pub(crate) id: String,
    /// The newest issue the reader knew of: later ones are marked new.
    pub(crate) seen: u32,
}

impl MangaState {
    fn is_empty(&self) -> bool {
        self.country.is_empty() && self.follows.is_empty() && self.comics.is_empty()
    }
}

pub struct Store {
    profile: Arc<Profile>,
    pub(crate) cache: Arc<Cache>,
    library: Mutex<LibraryFile>,
    folder_ops: Mutex<()>,
    state: Mutex<StateFile>,
    pub(crate) quotes: Quotes,
    pub(crate) converter: Arc<Converter>,
}

/// The outcome of scanning a folder.
#[derive(Default, Debug, Serialize)]
pub struct ScanReport {
    #[serde(skip)]
    pub folder: PathBuf,
    pub added: usize,
    pub updated: usize,
    pub removed: usize,
    pub failed: Vec<(PathBuf, String)>,
    pub unavailable: Option<String>,
}

pub(crate) struct FolderInfo {
    pub path: PathBuf,
    pub kind: String,
    pub books: usize,
    pub unavailable: Option<String>,
}

impl Store {
    pub fn open(data_dir: PathBuf, cache_dir: PathBuf) -> Self {
        Self::with_profile(Profile::new(data_dir), cache_dir)
    }

    /// Opens a profile without changing anything in it, also while the app has it open.
    pub fn open_to_read(data_dir: PathBuf, cache_dir: PathBuf) -> Self {
        Self::with_profile(Profile::to_read(data_dir), cache_dir)
    }

    fn with_profile(profile: Profile, cache_dir: PathBuf) -> Self {
        let profile = Arc::new(profile);
        let library: LibraryFile = profile.load(ProfileFile::Library);
        let mut state: StateFile = profile.load(ProfileFile::Reading);
        for (id, book) in &mut state.books {
            book.keep_bookmarks(id);
        }
        let quotes = Quotes::new(profile.dir());
        let changes = !profile.only_read();
        if changes && !profile.blocked() && !library.books.is_empty() {
            let _ = quotes.register(library.books.values());
        }
        let converter = Arc::new(Converter::new(profile.dir().join("converted")));
        let ids = library.books.keys().cloned().collect();
        let aliases = library.books.values().filter_map(|b| b.server_id.clone()).collect();
        let store = Self {
            cache: Arc::new(Cache::open(cache_dir, ids, aliases, changes && !profile.blocked())),
            profile,
            library: Mutex::new(library),
            folder_ops: Mutex::default(),
            state: Mutex::new(state),
            quotes,
            converter,
        };
        if changes && !store.profile.blocked() {
            store.keep_searches();
            let _ = store.adopt_notes(&store.books());
            store.converter.sweep(&store.books().into_iter().map(|b| b.fingerprint).collect());
        }
        store
    }

    /// Calibre's `ebook-convert`, for one that isn't found by itself.
    pub fn set_ebook_convert(&self, program: Option<PathBuf>) {
        self.converter.set_program(program);
    }

    /// The EPUB to read a book from: its file, or the one made of it.
    pub(crate) fn readable(&self, book: &Book) -> Result<PathBuf, String> {
        self.converter.readable(&book.path, &book.fingerprint)
    }

    pub fn cache_dir(&self) -> &Path {
        self.cache.root()
    }

    /// Managed bytes, byte cap, and whether a solid archive writer is active.
    pub fn cache_usage(&self) -> (u64, u64, bool) {
        self.cache.usage()
    }

    pub fn data_dir(&self) -> &Path {
        self.profile.dir()
    }

    pub fn profile(&self) -> &Arc<Profile> {
        &self.profile
    }

    pub fn restore_profile(&self, file: ProfileFile) -> Result<(), String> {
        match file {
            ProfileFile::Library => self.profile.restore::<LibraryFile>(file),
            ProfileFile::Reading => self.profile.restore::<StateFile>(file),
            _ => Err("This file does not belong to the library.".into()),
        }
    }

    pub fn cover_path(&self, id: &str, size: &str) -> PathBuf {
        self.data_dir().join("covers").join(format!("{id}-{size}.jpg"))
    }

    // --- library ------------------------------------------------------------

    /// A book by its local id, or by the server id it's linked to.
    pub fn book(&self, id: &str) -> Option<Book> {
        let lib = self.library.lock().ok()?;
        lib.books.get(id).or_else(|| lib.books.values().find(|b| b.server_id.as_deref() == Some(id))).cloned()
    }

    pub(crate) fn display_book(&self, mut book: Book) -> Option<Book> {
        let library = self.library.lock().ok()?;
        let shown = decorate(&library, &mut book);
        if let Some(folder) = book.folder.clone().filter(|_| shown && book.kind.is_comic()) {
            read_as(&mut book, &folder_kind(&library, &folder));
        }
        shown.then_some(book)
    }

    pub(crate) fn display_books(&self) -> Vec<Book> {
        let library = self.library.lock().unwrap_or_else(|e| e.into_inner());
        let kinds: BTreeMap<&PathBuf, String> = library.folders.iter().map(|f| (f, folder_kind(&library, f))).collect();
        library
            .books
            .values()
            .cloned()
            .filter_map(|mut book| {
                let shown = decorate(&library, &mut book);
                if let Some(kind) = book.folder.as_ref().and_then(|folder| kinds.get(folder)) {
                    read_as(&mut book, kind);
                }
                shown.then_some(book)
            })
            .collect()
    }

    pub(crate) fn books_in_directory(&self, path: &Path) -> Vec<Book> {
        let library = self.library.lock().unwrap_or_else(|e| e.into_inner());
        library
            .books
            .values()
            .filter(|book| book.path.parent() == Some(path))
            .cloned()
            .filter_map(|mut book| decorate(&library, &mut book).then_some(book))
            .collect()
    }

    /// Whether the file with this fingerprint is one that Monterrey changed.
    pub(crate) fn keeps_id(&self, fingerprint: &str) -> bool {
        self.library.lock().is_ok_and(|lib| fingerprint.get(..20).is_some_and(|own| lib.kept_ids.contains_key(own)))
    }

    /// Before the book's file is replaced by one with another fingerprint: it stays this book.
    pub(crate) fn keep_id(&self, book: &Book, fingerprint: &str) -> Result<(), String> {
        let own = fingerprint.get(..20).ok_or("no fingerprint")?;
        let mut after = book.clone();
        after.fingerprint = fingerprint.into();
        self.quotes.move_words(book, &after)?;
        if own == book.id {
            return Ok(());
        }
        self.update_library(|library| {
            library.kept_ids.insert(own.into(), book.id.clone());
        })
    }

    pub(crate) fn overlay(&self, id: &str) -> Option<Overlay> {
        self.library.lock().ok()?.overlays.get(id)?.value.clone()
    }

    pub(crate) fn overlays(&self) -> BTreeMap<String, Versioned<Option<Overlay>>> {
        self.library.lock().unwrap_or_else(|e| e.into_inner()).overlays.clone()
    }

    fn update_library<T>(&self, update: impl FnOnce(&mut LibraryFile) -> T) -> Result<T, String> {
        let mut library = self.library.lock().map_err(|e| e.to_string())?;
        let mut next = library.clone();
        let ret = update(&mut next);
        self.profile.save(ProfileFile::Library, &next)?;
        *library = next;
        Ok(ret)
    }

    pub(crate) fn set_overlay(&self, id: &str, value: Option<Overlay>) -> Result<(), String> {
        self.update_library(|library| {
            library.overlays.insert(id.into(), Versioned { updated_at: now_ms(), value });
        })
    }

    pub(crate) fn forget_overlay(&self, id: &str) -> Result<(), String> {
        self.update_library(|library| {
            library.overlays.remove(id);
        })
    }

    pub(crate) fn save_overlay_cover(&self, data: &[u8]) -> Result<String, String> {
        let key = format!("edit-{}", &format!("{:x}", Sha256::digest(data))[..32]);
        if (!self.cover_path(&key, "md").is_file() || !self.cover_path(&key, "sm").is_file())
            && !self.write_covers(&key, data)
        {
            return Err("Could not save this cover. Choose a supported image and check available disk space.".into());
        }
        Ok(key)
    }

    pub(crate) fn set_hidden(&self, id: &str, hidden: bool) -> Result<(), String> {
        if !hidden && !self.library.lock().map_err(|e| e.to_string())?.hidden.get(id).is_some_and(|flag| flag.value) {
            return Ok(());
        }
        self.update_library(|library| {
            library.hidden.insert(id.into(), Versioned { updated_at: now_ms(), value: hidden });
        })
    }

    pub(crate) fn saved_searches(&self) -> BTreeMap<String, String> {
        self.library
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .saved_searches
            .iter()
            .filter_map(|(name, value)| value.value.as_ref().map(|query| (name.clone(), query.clone())))
            .collect()
    }

    pub(crate) fn set_saved_search(&self, name: String, value: Option<String>) -> Result<(), String> {
        self.update_library(|library| library.saved_searches.insert(name, Versioned { updated_at: now_ms(), value }))
            .map(|_| ())
    }

    /// Links a local book to its server id, and moves reading state saved under
    /// the local id to the server id (the newer value of each part wins).
    pub fn link_server_id(&self, local_id: &str, server_id: &str) -> Result<(), String> {
        let mut library = self.library.lock().map_err(|e| e.to_string())?;
        let mut state = self.state.lock().map_err(|e| e.to_string())?;
        if local_id != server_id {
            // Persist the destination before the library starts using it, but retain the
            // source until then. A failed save or restart never leaves the link without state.
            let mut merged = state.clone();
            if let Some(old) = merged.books.get(local_id).cloned() {
                let st = merged.books.entry(server_id.to_string()).or_default();
                if old.status_updated_at > st.status_updated_at {
                    st.status = old.status;
                    st.status_updated_at = old.status_updated_at;
                }
                if old.last_opened_at > st.last_opened_at {
                    st.last_opened_at = old.last_opened_at;
                }
                if let Some(p) = old.progress
                    && st.progress.as_ref().is_none_or(|q| p.progress_updated_at > q.progress_updated_at)
                {
                    st.progress = Some(p);
                }
                for (id, mut h) in old.highlights {
                    if st.highlights.get(&id).is_none_or(|x| h.updated_at > x.updated_at) {
                        h.book_id = server_id.to_string();
                        st.highlights.insert(id, h);
                    }
                }
                backup::merge_comic_view(st, old.comic_view, old.comic_view_updated_at);
                personal::merge_items(&mut st.marks, old.marks, Some(server_id));
                personal::merge_items(&mut st.diary, old.diary, Some(server_id));
            }
            personal::relabel(&mut merged, local_id, server_id);
            for members in merged.collections.values_mut() {
                if let Some(&at) = members.get(local_id) {
                    let e = members.entry(server_id.to_string()).or_insert(at);
                    *e = (*e).max(at);
                }
            }
            self.profile.save(ProfileFile::Reading, &merged)?;
            *state = merged;
        }
        if let Some(b) = library.books.get_mut(local_id) {
            let previous = b.server_id.replace(server_id.to_string());
            if let Err(error) = self.profile.save(ProfileFile::Library, &*library) {
                library.books.get_mut(local_id).unwrap().server_id = previous;
                return Err(error);
            }
        }
        if local_id != server_id {
            let mut migrated = state.clone();
            migrated.books.remove(local_id);
            for members in migrated.collections.values_mut() {
                members.remove(local_id);
            }
            // The link is already durable. If cleanup fails, leave both copies
            // and keep the persistent write notice from Profile::save.
            if self.profile.save(ProfileFile::Reading, &migrated).is_ok() {
                *state = migrated;
            }
        }
        Ok(())
    }

    pub fn books(&self) -> Vec<Book> {
        self.library.lock().map(|l| l.books.values().cloned().collect()).unwrap_or_default()
    }

    pub fn folders(&self) -> Vec<PathBuf> {
        self.library.lock().map(|l| l.folders.clone()).unwrap_or_default()
    }

    pub(crate) fn folder_inventory(&self) -> (Vec<FolderInfo>, usize, usize) {
        let lib = self.library.lock().unwrap_or_else(|e| e.into_inner());
        let mut snapshots = Vec::with_capacity(lib.folders.len());
        for path in &lib.folders {
            let mut count = 0;
            let mount = lib.folder_mounts.get(path).cloned();
            let mut legacy = Vec::new();
            for book in lib.books.values().filter(|book| book.path.starts_with(path)) {
                count += 1;
                if mount.is_none() {
                    legacy.push(book.path.clone());
                }
            }
            snapshots.push((path.clone(), folder_kind(&lib, path), count, mount, legacy));
        }
        let books = lib.books.len();
        let opened = lib.books.values().filter(|b| b.folder.is_none()).count();
        drop(lib);

        let mounts = Mounts::read();
        let folders = snapshots
            .into_iter()
            .map(|(path, kind, books, mount, legacy)| {
                let unavailable = check_source(&mounts, &path, mount.as_deref(), &legacy).err();
                FolderInfo { path, kind, books, unavailable }
            })
            .collect();
        (folders, books, opened)
    }

    /// Adds (or refreshes) one file and returns its book id.
    pub fn add_file(&self, path: &Path, folder: Option<&Path>) -> Result<String, String> {
        if self.profile.blocked() {
            return Err(BLOCKED.into());
        }
        let path = path.canonicalize().map_err(|e| format!("{}: {e}", path.display()))?;
        let meta = fs::metadata(&path).map_err(|e| e.to_string())?;
        let kind = if meta.is_dir() {
            Kind::ImageFolder
        } else {
            Kind::from_path(&path).ok_or(
                "Monterrey opens EPUB, PDF, CBZ, CBR, CB7 and CBT files, folders of images, Kindle and FB2 books, and text, Markdown and web pages.",
            )?
        };
        if !meta.is_file() && !meta.is_dir() {
            return Err("Choose a regular book file.".into());
        }
        let mtime = pdf::modified(&meta);
        // Calibre's details count with the format's version: newer ones are read again.
        let sidecar = calibre::version(&path) * calibre::STEPS;
        let version = kind.version_of(&path) + sidecar;

        // Unchanged since the last look: nothing to read.
        if kind != Kind::ImageFolder
            && let Ok(lib) = self.library.lock()
            && let Some(b) = lib.books.values().find(|b| b.path == path)
            && b.size == meta.len()
            && b.mtime == mtime
            && b.extract_version == version
            && (folder.is_none() || b.folder.as_deref() == folder)
        {
            return Ok(b.id.clone());
        }
        let kind = kind.inside(&path);
        let version = kind.version_of(&path) + sidecar;
        if kind == Kind::Pdf {
            pdf::check_header(&path, meta.len())?;
        }
        let mut image_folder =
            if kind == Kind::ImageFolder { Some(crate::comic_sources::scan_image_folder(&path)?) } else { None };
        let (fp, size) = if let Some((_, revision, total)) = &image_folder {
            (revision.clone(), *total)
        } else {
            (fingerprint(&path).map_err(|e| e.to_string())?, meta.len())
        };
        let id = if kind == Kind::ImageFolder {
            format!("images-{}", &format!("{:x}", Sha256::digest(path.as_os_str().as_encoded_bytes()))[..20])
        } else {
            let own = &fp[..20];
            let library = self.library.lock().map_err(|e| e.to_string())?;
            library.kept_ids.get(own).map_or(own, String::as_str).to_string()
        };
        // Same content elsewhere (moved or copied): keep the record, update the path.
        let known = self.library.lock().ok().and_then(|lib| lib.books.get(&id).cloned());
        if let Some(mut b) =
            known.filter(|b| kind != Kind::Pdf && b.kind == kind && b.fingerprint == fp && b.extract_version == version)
        {
            b.path = path.clone();
            b.mtime = mtime;
            if folder.is_some() {
                b.folder = folder.map(Path::to_path_buf);
            }
            self.put_book(b)?;
            return Ok(id);
        }

        let now = now_ms();
        let mut book = Book {
            id: id.clone(),
            path: path.clone(),
            kind,
            fingerprint: fp,
            size,
            mtime,
            added_at: now,
            updated_at: now,
            extract_version: version,
            part: String::new(),
            folder: folder.map(Path::to_path_buf),
            title: String::new(),
            sort_title: String::new(),
            subtitle: String::new(),
            authors: Vec::new(),
            series: String::new(),
            series_index: None,
            volume: None,
            chapter: None,
            special: false,
            tagged: Tagged::default(),
            credits: Default::default(),
            year: None,
            month: None,
            date_source: String::new(),
            language: String::new(),
            publisher: String::new(),
            description: String::new(),
            identifiers: Vec::new(),
            reading_direction: "ltr".into(),
            fixed_layout: false,
            page_count: 0,
            word_count: 0,
            has_cover: false,
            spine: Vec::new(),
            toc: Vec::new(),
            pages: Vec::new(),
            pdf_error: None,
            pdf_locked: false,
            pdf_cover_checked: false,
            pdf_title: None,
            remote: false,
            server_id: None,
            local_id: String::new(),
            series_id: String::new(),
            library_kind: String::new(),
            library_id: 0,
            remote_terms: BTreeMap::new(),
        };
        let calibre = calibre::beside(&path);
        let cover = match kind {
            Kind::Pdf => {
                book.title = pdf::filename(&path);
                book.sort_title = sort_title(&book.title);
                if let Some(calibre) = &calibre {
                    calibre.apply(&mut book);
                    let file = relative_path(&book);
                    book.place("books", &file);
                }
                self.register_pdf(book)?;
                self.take_rating(&id, calibre.as_ref());
                return Ok(id);
            }
            Kind::Epub => {
                let epub = Epub::open(&self.converter.readable(&path, &book.fingerprint)?)?;
                let m = &epub.meta;
                book.title = m.title.clone();
                book.sort_title = m.sort_title.clone();
                if m.title.starts_with(&book.fingerprint) {
                    // The EPUB made of it has no title, so its own file names it.
                    book.title = path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
                    book.sort_title = sort_title(&book.title);
                }
                book.subtitle = m.subtitle.clone();
                book.authors = m.authors.clone();
                book.year = m.year;
                book.language = m.language.clone();
                book.publisher = m.publisher.clone();
                book.description = m.description.clone();
                book.identifiers = m.identifiers.iter().filter(|id| !id.starts_with("urn:cafe:")).cloned().collect();
                apply_epub_layout(&mut book, m);
                if let Some(calibre) = &calibre {
                    calibre.apply(&mut book);
                }
                let file = relative_path(&book);
                book.place("books", &file);
                match &m.cover {
                    Some(href) => epub.read(href)?,
                    None => None,
                }
            }
            Kind::Cbz | Kind::Cbr | Kind::Cb7 | Kind::Cbt | Kind::ImageFolder => {
                let scanned =
                    if let Some((scanned, _, _)) = image_folder.take() { scanned } else { comic::scan(&path, kind)? };
                let issues =
                    if matches!(kind, Kind::Cbz | Kind::Cbr) { comic::issues(&scanned.pages) } else { Vec::new() };
                let dated: Vec<&comic::Issue> = issues.iter().filter(|i| !i.dir.is_empty()).collect();
                if dated.len() >= 2 {
                    let rtl = scanned.info.as_ref().is_some_and(comic::ComicInfo::right_to_left);
                    return self.put_issues(book, rtl, scanned.pages, issues);
                }
                // One dated issue folder names the comic better than the file does.
                comic_metadata(&mut book, scanned.info.as_ref(), dated.first().map(|i| i.name()));
                if let Some(calibre) = &calibre {
                    calibre.apply(&mut book);
                    let kind = if book.reading_direction == "rtl" { "manga" } else { "comics" };
                    let file = relative_path(&book);
                    book.place(kind, &file);
                }
                book.page_count = scanned.pages.len();
                book.pages = scanned.pages;
                scanned.cover
            }
        };
        if let Some(data) = calibre::cover(&path).filter(|_| calibre.is_some()).or(cover) {
            book.has_cover = self.write_covers(&id, &data);
        }
        if let Some(old) = self.book(&id) {
            book.added_at = old.added_at;
            book.server_id = old.server_id;
            if book.folder.is_none() {
                book.folder = old.folder;
            }
        }
        self.put_book(book)?;
        self.take_rating(&id, calibre.as_ref());
        Ok(id)
    }

    /// Takes Calibre's rating for a book its reader hasn't rated or reviewed. One they have
    /// since cleared stays cleared.
    fn take_rating(&self, id: &str, calibre: Option<&calibre::CalibreBook>) {
        let Some(rating) = calibre.map(|c| c.rating).filter(|r| *r > 0) else { return };
        let rated = |s: &BookState| s.diary.values().any(|item| item.kind == "review");
        if !self.state.lock().is_ok_and(|s| s.books.get(id).is_some_and(rated)) {
            let _ = self.put_diary(
                id,
                "review",
                "",
                now_ms(),
                serde_json::json!({"deleted": false, "rating": rating, "text": ""}),
            );
        }
    }

    /// Lists an archive of several issues as one book per issue folder, with ids from
    /// the file's fingerprint and the folder, as the server's are. Records for this
    /// file that aren't among them (the whole file, or issues since removed) go.
    fn put_issues(
        &self,
        file: Book,
        rtl: bool,
        pages: Vec<PageInfo>,
        issues: Vec<comic::Issue>,
    ) -> Result<String, String> {
        let firsts: Vec<String> = issues.iter().map(|issue| pages[issue.pages[0]].name.clone()).collect();
        let covers = comic::read_pages(&file.path, file.kind, &firsts)?;
        let mut books = Vec::with_capacity(issues.len());
        for issue in &issues {
            let mut book = file.clone();
            book.part.clone_from(&issue.dir);
            book.fingerprint = part_fingerprint(&file.fingerprint, &issue.dir);
            book.id = book.fingerprint[..20].to_string();
            comic_metadata(&mut book, None, (!issue.dir.is_empty()).then(|| issue.name()));
            if rtl {
                book.reading_direction = "rtl".into();
            }
            book.pages = issue.pages.iter().map(|&n| pages[n].clone()).collect();
            book.page_count = book.pages.len();
            if let Some(cover) = covers.get(&book.pages[0].name) {
                if let Ok(Some((width, height))) = crate::images::dimensions(cover) {
                    (book.pages[0].width, book.pages[0].height) = (width, height);
                }
                book.has_cover = self.write_covers(&book.id, cover);
            }
            books.push(book);
        }

        let mut lib = self.library.lock().map_err(|e| e.to_string())?;
        let ids: HashSet<String> = books.iter().map(|b| b.id.clone()).collect();
        let stale: Vec<String> =
            lib.books.values().filter(|b| b.path == file.path && !ids.contains(&b.id)).map(|b| b.id.clone()).collect();
        let removed: Vec<Book> = stale.iter().filter_map(|id| lib.books.remove(id)).collect();
        let mut previous = Vec::new();
        for mut book in books {
            if let Some(old) = lib.books.get(&book.id) {
                book.added_at = old.added_at;
                book.server_id.clone_from(&old.server_id);
                if book.folder.is_none() {
                    book.folder.clone_from(&old.folder);
                }
            }
            let id = book.id.clone();
            previous.push((id.clone(), lib.books.insert(id, book)));
        }
        if let Err(error) = self.profile.save(ProfileFile::Library, &*lib) {
            for (id, old) in previous {
                lib.books.remove(&id);
                if let Some(old) = old {
                    lib.books.insert(id, old);
                }
            }
            for old in removed {
                lib.books.insert(old.id.clone(), old);
            }
            return Err(error);
        }
        for id in &ids {
            self.cache.register(id);
            let _ = self.quotes.register(lib.books.get(id));
        }
        for old in removed {
            self.cache.forget(&old.id, old.server_id.as_deref());
        }
        Ok(issues
            .first()
            .map(|issue| part_fingerprint(&file.fingerprint, &issue.dir)[..20].to_string())
            .unwrap_or_default())
    }

    fn register_pdf(&self, mut book: Book) -> Result<(), String> {
        let mut lib = self.library.lock().map_err(|e| e.to_string())?;
        if !fs::metadata(&book.path).is_ok_and(|meta| pdf::still_current(&book, &meta)) {
            return Err("This PDF changed during import. Open the file again.".into());
        }
        let id = book.id.clone();
        if let Some(old) = lib.books.get(&id).filter(|old| old.kind == Kind::Pdf) {
            book.added_at = old.added_at;
            book.server_id.clone_from(&old.server_id);
            if book.folder.is_none() {
                book.folder.clone_from(&old.folder);
            }
            if old.mtime == book.mtime && old.size == book.size && old.extract_version == book.extract_version {
                book.page_count = old.page_count;
                book.pages.clone_from(&old.pages);
                book.pdf_error.clone_from(&old.pdf_error);
                book.pdf_locked = old.pdf_locked;
                book.pdf_cover_checked = old.pdf_cover_checked;
                book.has_cover = old.has_cover;
                book.pdf_title.clone_from(&old.pdf_title);
                if let Some(title) = &book.pdf_title {
                    book.title.clone_from(title);
                    book.sort_title = sort_title(title);
                }
            }
        }
        let replaced = lib.books.values().find(|old| old.id != id && old.path == book.path).map(|b| b.id.clone());
        let replaced_book = replaced.and_then(|id| lib.books.remove(&id));
        let previous = lib.books.insert(id.clone(), book);
        if let Err(error) = self.profile.save(ProfileFile::Library, &*lib) {
            lib.books.remove(&id);
            for old in previous.into_iter().chain(replaced_book) {
                lib.books.insert(old.id.clone(), old);
            }
            return Err(format!("Could not save the PDF to the library. {error}"));
        }
        self.cache.register(&id);
        let _ = self.quotes.register(lib.books.get(&id));
        if let Some(old) = replaced_book {
            self.cache.forget(&old.id, old.server_id.as_deref());
            if old.kind == Kind::Pdf {
                for (size, _) in COVER_SIZES {
                    let _ = fs::remove_file(self.cover_path(&old.id, size));
                }
            }
        }
        Ok(())
    }

    pub(crate) fn pdf_open_state(&self, id: &str) -> Option<(bool, Option<String>)> {
        let library = self.library.lock().ok()?;
        let book = library.books.get(id).filter(|book| book.kind == Kind::Pdf)?;
        Some((book.pdf_pending(), if book.pdf_locked() { None } else { book.pdf_error.clone() }))
    }

    pub(crate) fn pending_pdf(&self, preferred: Option<&str>) -> Option<Book> {
        let lib = self.library.lock().ok()?;
        preferred
            .and_then(|id| lib.books.get(id))
            .filter(|b| b.pdf_pending() || b.pdf_cover_pending())
            .or_else(|| lib.books.values().find(|b| b.pdf_pending()))
            .or_else(|| lib.books.values().find(|b| b.pdf_cover_pending()))
            .cloned()
    }

    pub(crate) fn finish_pdf(
        &self,
        id: &str,
        revision: &str,
        cover_only: bool,
        result: ImportResult,
    ) -> Result<bool, String> {
        self.update_pdf(id, |book| {
            if pdf::revision(book) != revision {
                return Ok(false);
            }
            if cover_only {
                if !book.pdf_cover_pending() {
                    return Ok(false);
                }
                let ImportResult::Cover { cover } = result else { return Err("Expected a PDF cover result.".into()) };
                if fs::metadata(&book.path).is_ok_and(|meta| pdf::still_current(book, &meta)) {
                    self.save_pdf_cover(book, cover.as_deref());
                } else {
                    book.pdf_cover_checked = true;
                }
                return Ok(true);
            }
            if !book.pdf_pending() {
                return Ok(false);
            }
            if !fs::metadata(&book.path).is_ok_and(|meta| pdf::still_current(book, &meta)) {
                book.pdf_error = Some("This PDF moved or changed during inspection. Open the file again.".into());
                return Ok(true);
            }
            match result {
                ImportResult::Ready { title, pages, cover } => {
                    if pages.is_empty() || pages.iter().any(|page| page.width == 0 || page.height == 0) {
                        return Err("The PDF has no readable page sizes.".into());
                    }
                    book.pdf_title = title.as_deref().and_then(pdf::embedded_title).map(str::to_string);
                    book.title = book.pdf_title.clone().unwrap_or_else(|| pdf::filename(&book.path));
                    book.sort_title = sort_title(&book.title);
                    if let Some(calibre) = calibre::beside(&book.path) {
                        calibre.apply(book);
                    }
                    book.page_count = pages.len();
                    book.pages = pages
                        .into_iter()
                        .map(|page| PageInfo { name: String::new(), width: page.width, height: page.height })
                        .collect();
                    self.save_pdf_cover(book, cover.as_deref());
                }
                ImportResult::Failed { message } => {
                    book.pdf_error = Some(message.chars().take(600).collect());
                }
                ImportResult::Locked => book.pdf_locked = true,
                ImportResult::Cover { .. } | ImportResult::Text { .. } => {
                    return Err("Expected a PDF inspection result.".into());
                }
            }
            book.updated_at = now_ms();
            Ok(true)
        })
    }

    fn save_pdf_cover(&self, book: &mut Book, cover: Option<&str>) {
        book.pdf_cover_checked = true;
        let beside = calibre::beside(&book.path).and_then(|_| calibre::cover(&book.path));
        if let Some(bytes) = beside.or_else(|| cover.and_then(pdf::cover_bytes)) {
            book.has_cover = self.write_covers(&book.id, &bytes);
            if book.has_cover {
                book.updated_at = now_ms();
            }
        }
    }

    pub(crate) fn retry_pdf(&self, id: &str) -> Result<String, String> {
        let book = self.book(id).filter(|b| b.kind == Kind::Pdf).ok_or("This PDF is no longer in the library.")?;
        let id = self.add_file(&book.path, book.folder.as_deref())?;
        self.update_pdf(&id, |book| Ok(book.pdf_error.take().is_some()))?;
        Ok(id)
    }

    fn update_pdf(&self, id: &str, update: impl FnOnce(&mut Book) -> Result<bool, String>) -> Result<bool, String> {
        let mut lib = self.library.lock().map_err(|e| e.to_string())?;
        let Some(old) = lib.books.get(id).filter(|b| b.kind == Kind::Pdf).cloned() else { return Ok(false) };
        let mut new = old.clone();
        if !update(&mut new)? {
            return Ok(false);
        }
        lib.books.insert(id.to_string(), new);
        if let Err(error) = self.profile.save(ProfileFile::Library, &*lib) {
            lib.books.insert(id.to_string(), old);
            return Err(format!("Could not save the PDF to the library. {error}"));
        }
        Ok(true)
    }

    fn write_covers(&self, id: &str, data: &[u8]) -> bool {
        let _ = fs::create_dir_all(self.data_dir().join("covers"));
        COVER_SIZES.iter().all(|(name, width)| match resize_jpeg(data, *width) {
            Ok(Some(jpeg)) => write_atomic(&self.cover_path(id, name), &jpeg).is_ok(),
            _ => false,
        })
    }

    fn put_book(&self, book: Book) -> Result<(), String> {
        let mut lib = self.library.lock().map_err(|e| e.to_string())?;
        let id = book.id.clone();
        // One record per file: drop older ids that pointed at this path (an earlier
        // version, or the issues of an archive that no longer has several).
        let replaced: Vec<String> =
            lib.books.values().filter(|old| old.id != id && old.path == book.path).map(|b| b.id.clone()).collect();
        let replaced: Vec<Book> = replaced.iter().filter_map(|other| lib.books.remove(other)).collect();
        let previous = lib.books.insert(id.clone(), book);
        if let Err(error) = self.profile.save(ProfileFile::Library, &*lib) {
            lib.books.remove(&id);
            for old in previous.into_iter().chain(replaced) {
                lib.books.insert(old.id.clone(), old);
            }
            return Err(error);
        }
        self.cache.register(&id);
        let _ = self.quotes.register(lib.books.get(&id));
        for old in replaced {
            self.cache.forget(&old.id, old.server_id.as_deref());
        }
        Ok(())
    }

    /// Update an old EPUB record when the reader opens it straight from a saved
    /// session. Never change identity, shelf membership or reading state.
    pub(crate) fn upgrade_epub_layout(&self, book: &mut Book, meta: &Meta) {
        apply_epub_layout(book, meta);
        let Ok(mut lib) = self.library.lock() else { return };
        let Some(old) = lib.books.get(&book.local_id).filter(|old| {
            old.extract_version < Kind::Epub.extract_version()
                && old.path == book.path
                && old.fingerprint == book.fingerprint
                && fs::metadata(&old.path).is_ok_and(|m| pdf::still_current(old, &m))
        }) else {
            return;
        };
        let mut updated = old.clone();
        apply_epub_layout(&mut updated, meta);
        let id = updated.id.clone();
        let previous = lib.books.insert(id.clone(), updated).expect("book exists");
        if let Err(error) = self.profile.save(ProfileFile::Library, &*lib) {
            lib.books.insert(id, previous);
            eprintln!("could not persist updated EPUB metadata: {error}");
        }
    }

    /// Adds a folder (if new) and scans it.
    pub fn add_folder(&self, folder: &Path) -> Result<ScanReport, String> {
        let folder = folder.canonicalize().map_err(|e| format!("{}: {e}", folder.display()))?;
        if !folder.is_dir() {
            return Err(format!("{} is not a folder", folder.display()));
        }
        let _operation = self.folder_ops.lock().map_err(|e| e.to_string())?;
        if !self.folders().contains(&folder) {
            let (mount, _) = check_source(&Mounts::read(), &folder, None, &[])?;
            let mut lib = self.library.lock().map_err(|e| e.to_string())?;
            lib.folders.push(folder.clone());
            lib.folder_mounts.insert(folder.clone(), mount);
            if let Err(error) = self.profile.save(ProfileFile::Library, &*lib) {
                lib.folders.pop();
                lib.folder_mounts.remove(&folder);
                return Err(error);
            }
        }
        Ok(self.scan_registered_folder(&folder))
    }

    /// Says what a folder holds: books, comics or manga, or "" to go by its books. Its
    /// books are placed in series again.
    pub(crate) fn set_folder_kind(&self, folder: &Path, kind: &str) -> Result<(), String> {
        let _operation = self.folder_ops.lock().map_err(|e| e.to_string())?;
        self.update_library(|library| {
            if kind.is_empty() {
                library.folder_kinds.remove(folder);
            } else {
                library.folder_kinds.insert(folder.into(), kind.into());
            }
            place_books(library, folder);
        })
    }

    /// The kind of each folder in the library.
    pub(crate) fn folder_kinds(&self) -> BTreeMap<PathBuf, String> {
        let library = self.library.lock().unwrap_or_else(|e| e.into_inner());
        library.folders.iter().map(|folder| (folder.clone(), folder_kind(&library, folder))).collect()
    }

    /// Forgets one book (its reading state is kept). Used for removed downloads.
    pub fn remove_book(&self, id: &str) -> Result<(), String> {
        let mut lib = self.library.lock().map_err(|e| e.to_string())?;
        if let Some(book) = lib.books.remove(id) {
            if let Err(error) = self.profile.save(ProfileFile::Library, &*lib) {
                lib.books.insert(id.to_string(), book);
                return Err(error);
            }
            self.cache.forget(&book.id, book.server_id.as_deref());
        }
        Ok(())
    }

    /// Stops showing a folder's books (their reading state is kept).
    pub fn remove_folder(&self, folder: &Path) -> Result<(), String> {
        let _operation = self.folder_ops.lock().map_err(|e| e.to_string())?;
        let mut lib = self.library.lock().map_err(|e| e.to_string())?;
        let mut next = lib.clone();
        next.folders.retain(|f| f != folder);
        next.folder_mounts.remove(folder);
        next.folder_kinds.remove(folder);
        next.books.retain(|_, book| {
            if book.folder.as_deref() != Some(folder) {
                return true;
            }
            // A nested or overlapping registered folder can still own the book.
            book.folder = owning_folder(&next.folders, &book.path).map(Path::to_path_buf);
            book.folder.is_some()
        });
        self.profile.save(ProfileFile::Library, &next)?;
        for (id, book) in lib.books.iter().filter(|(id, _)| !next.books.contains_key(*id)) {
            self.cache.forget(id, book.server_id.as_deref());
        }
        *lib = next;
        Ok(())
    }

    /// Finds books under `folder` (nested folders included), adds new and
    /// changed files, and drops books whose files are gone.
    pub fn scan_folder(&self, folder: &Path) -> ScanReport {
        let _operation = self.folder_ops.lock().unwrap_or_else(|e| e.into_inner());
        self.scan_registered_folder(folder)
    }

    fn scan_registered_folder(&self, folder: &Path) -> ScanReport {
        let mut report = ScanReport { folder: folder.to_path_buf(), ..ScanReport::default() };
        let (expected_mount, before, known, legacy, owners) = {
            let lib = self.library.lock().unwrap_or_else(|e| e.into_inner());
            if !lib.folders.iter().any(|path| path == folder) {
                report.unavailable = Some("This folder is no longer in the library.".into());
                return report;
            }
            let mount = lib.folder_mounts.get(folder).cloned();
            // Several books can share a file: the issues of one archive.
            let before: Vec<_> = lib
                .books
                .values()
                .filter(|b| b.folder.as_deref() == Some(folder))
                .map(|b| (b.path.clone(), b.id.clone()))
                .collect();
            let known: HashSet<_> =
                lib.books.values().filter(|b| b.path.starts_with(folder)).map(|b| b.path.clone()).collect();
            let legacy = if mount.is_none() { known.iter().cloned().collect() } else { Vec::new() };
            (mount, before, known, legacy, lib.folders.clone())
        };
        let (mount, root_before) = match check_source(&Mounts::read(), folder, expected_mount.as_deref(), &legacy) {
            Ok(source) => source,
            Err(error) => {
                report.unavailable = Some(error);
                return report;
            }
        };

        let mut files = Vec::new();
        walk(folder, &mut files, &mut report.failed, 0);
        let complete = report.failed.is_empty();
        let mut seen = HashSet::new();
        let mut hints = Hints::default();
        for file in &files {
            if Kind::from_path(file).is_some_and(Kind::is_comic) {
                // An empty comic file is a placeholder (the Marvel chronology keeps one for each
                // comic moved elsewhere): not a book, but its name and folders may date one.
                let placeholder = fs::metadata(file).is_ok_and(|meta| meta.len() == 0);
                hints.add(folder, file, placeholder);
                if placeholder {
                    continue;
                }
            }
            let owner = owning_folder(&owners, file).unwrap_or(folder);
            match self.add_file(file, Some(owner)) {
                Ok(id) => {
                    seen.insert(id);
                    if known.contains(file) {
                        report.updated += 1;
                    } else {
                        report.added += 1;
                    }
                }
                Err(e) => report.failed.push((file.clone(), e)),
            }
        }
        // Only a verified, complete traversal may decide that a file is gone.
        let missing: Vec<_> = if complete {
            before
                .iter()
                .filter(|(path, id)| {
                    !seen.contains(id) && fs::symlink_metadata(path).is_err_and(|e| e.kind() == io::ErrorKind::NotFound)
                })
                .collect()
        } else {
            Vec::new()
        };
        match check_source(&Mounts::read(), folder, Some(&mount), &[]) {
            Ok((_, now)) if same_directory(&root_before, &now) => {}
            Ok(_) => {
                report.unavailable =
                    Some("The source changed during the rescan. Try again when it is connected.".into())
            }
            Err(error) => report.unavailable = Some(error),
        }
        if report.unavailable.is_some() {
            return report;
        }

        let mut lib = self.library.lock().unwrap_or_else(|e| e.into_inner());
        let mut removed = Vec::new();
        for (path, id) in missing {
            if lib.books.get(id).is_some_and(|book| book.path == *path && book.folder.as_deref() == Some(folder))
                && let Some(entry) = lib.books.remove_entry(id)
            {
                removed.push(entry);
            }
        }
        let learned_mount = !lib.folder_mounts.contains_key(folder);
        if learned_mount {
            lib.folder_mounts.insert(folder.to_path_buf(), mount);
        }
        if learned_mount || !removed.is_empty() {
            match self.profile.save(ProfileFile::Library, &*lib) {
                Ok(()) => {
                    report.removed = removed.len();
                    for (id, book) in removed {
                        self.cache.forget(&id, book.server_id.as_deref());
                    }
                }
                Err(error) => {
                    lib.books.extend(removed);
                    if learned_mount {
                        lib.folder_mounts.remove(folder);
                    }
                    report.failed.push((folder.to_path_buf(), error));
                }
            }
        }
        // Their places in series, by the kind of the folder (B10.1), then dates for comics
        // whose own names don't give one (PAR-1).
        let mut dated = lib.clone();
        let placed = place_books(&mut dated, folder);
        let mut comics: Vec<&mut Book> =
            dated.books.values_mut().filter(|b| b.kind.is_comic() && b.folder.as_deref() == Some(folder)).collect();
        if date_all(&mut comics, &hints) > 0 || placed {
            match self.profile.save(ProfileFile::Library, &dated) {
                Ok(()) => *lib = dated,
                Err(error) => report.failed.push((folder.to_path_buf(), error)),
            }
        }
        report
    }

    // --- reading state --------------------------------------------------------

    pub fn state(&self, id: &str) -> BookState {
        self.state.lock().ok().and_then(|s| s.books.get(id).cloned()).unwrap_or_default()
    }

    pub(crate) fn save_comic_view(&self, id: &str, view: ComicView) -> Result<(), String> {
        if self.state(id).comic_view.as_ref() == Some(&view) {
            return Ok(());
        }
        self.update_state(|s| {
            let st = s.books.entry(id.to_string()).or_default();
            st.comic_view = Some(view);
            st.comic_view_updated_at = now_ms();
        })
    }

    fn update_state<R>(&self, f: impl FnOnce(&mut StateFile) -> R) -> Result<R, String> {
        let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let mut next = s.clone();
        let out = f(&mut next);
        self.profile.save(ProfileFile::Reading, &next)?;
        *s = next;
        Ok(out)
    }

    /// Sets the shelf status (Some("") clears it) and/or marks the book opened. With
    /// `diary`, the times it's read are dated too (B10.8).
    pub fn set_status(
        &self,
        id: &str,
        status: Option<&str>,
        opened: bool,
        updated_at: i64,
        diary: bool,
    ) -> Result<BookState, String> {
        let now = now_ms();
        let at = if updated_at > 0 { updated_at } else { now };
        self.update_state(|s| {
            let was = s.books.get(id).cloned().unwrap_or_default();
            let st = s.books.entry(id.to_string()).or_default();
            if let Some(status) = status
                && at >= st.status_updated_at
            {
                st.status = status.to_string();
                st.status_updated_at = at;
            }
            if opened && st.last_opened_at.is_none_or(|t| at >= t) {
                st.last_opened_at = Some(at);
                // Opening a book that was stopped takes it up again (B10.8).
                if status.is_none() && st.status == "stopped" && at > st.status_updated_at {
                    st.status = "reading".into();
                    st.status_updated_at = at;
                }
            }
            let out = st.clone();
            if diary {
                personal::keep_diary(s, id, &was, at);
            }
            out
        })
    }

    /// Saves a position if it's newer than the stored one (last write wins).
    pub fn set_progress(&self, id: &str, progress: Progress, diary: bool) -> Result<Progress, String> {
        self.update_state(|s| {
            let was = s.books.get(id).cloned().unwrap_or_default();
            let at = progress.progress_updated_at;
            let st = s.books.entry(id.to_string()).or_default();
            if st.progress.as_ref().is_none_or(|p| progress.progress_updated_at >= p.progress_updated_at) {
                st.progress = Some(progress);
            }
            let out = st.progress.clone().unwrap_or_default();
            if diary {
                personal::keep_diary(s, id, &was, at);
            }
            out
        })
    }

    /// Every book's state, for the first sync after signing in.
    pub fn states(&self) -> BTreeMap<String, BookState> {
        self.state.lock().map(|s| s.books.clone()).unwrap_or_default()
    }

    /// Applies a book snapshot from the server's sync feed (kind "book": position,
    /// shelf and last opened, each with its own clock). Newer values win.
    /// Returns whether anything changed.
    pub fn apply_remote_book(&self, id: &str, v: &Value) -> Result<bool, String> {
        let clock = |k: &str| v[k].as_i64().unwrap_or(0);
        self.update_state(|s| {
            let st = s.books.entry(id.to_string()).or_default();
            let mut changed = false;
            let at = clock("progressUpdatedAt");
            if v["locator"].is_object() && at > st.progress.as_ref().map_or(0, |p| p.progress_updated_at) {
                st.progress = Some(Progress {
                    locator: v["locator"].clone(),
                    total_progression: v["totalProgression"].as_f64().unwrap_or(0.0),
                    progress_updated_at: at,
                    device_name: v["deviceName"].as_str().unwrap_or("").to_string(),
                });
                changed = true;
            }
            let at = clock("statusUpdatedAt");
            if at > st.status_updated_at {
                st.status = v["status"].as_str().unwrap_or("").to_string();
                st.status_updated_at = at;
                changed = true;
            }
            let at = clock("openedUpdatedAt");
            if at > 0 && st.last_opened_at.is_none_or(|t| at > t) {
                st.last_opened_at = Some(at);
                changed = true;
            }
            changed
        })
    }

    pub fn highlights(&self, id: &str) -> Vec<SyncItem> {
        self.state(id).highlights.into_values().collect()
    }

    /// Bookmarks and page notes (B4.2), with the removed ones, which sync too.
    pub fn marks(&self, id: &str) -> Vec<SyncItem> {
        self.state(id).marks.into_values().collect()
    }

    /// Saves a mark and returns the one kept: a newer one already here stays.
    pub fn put_mark(&self, book: &str, id: &str, updated_at: i64, value: Value) -> Result<SyncItem, String> {
        self.update_state(|s| {
            s.seq += 1;
            let item =
                SyncItem { seq: s.seq, book_id: book.into(), kind: "mark".into(), id: id.into(), updated_at, value };
            let marks = &mut s.books.entry(book.to_string()).or_default().marks;
            match marks.get(id) {
                Some(old) if old.updated_at > updated_at => old.clone(),
                _ => {
                    marks.insert(id.to_string(), item.clone());
                    item
                }
            }
        })
    }

    /// Quotes and notes used to be kept apart, only on this computer. Files those of `books`
    /// as highlights, or as marks for a note on a page, and returns the ones that are new.
    pub(crate) fn adopt_notes(&self, books: &[Book]) -> Result<Vec<SyncItem>, String> {
        let mut added = Vec::new();
        if books.is_empty() {
            return Ok(added);
        }
        let (quotes, notes) = (self.quotes.saved()?, self.quotes.saved_notes()?);
        let (mut quotes_moved, mut notes_moved) = (BTreeSet::new(), BTreeSet::new());
        for book in books {
            let key = crate::quotes::book_key(book);
            let id = book.server_id.as_ref().unwrap_or(&book.id);
            let state = self.state(id);
            let mut save = |item: &str, at: i64, value: Value| -> Result<(), String> {
                if state.highlights.get(item).is_none_or(|old| old.updated_at < at) {
                    added.push(self.put_highlight(id, item, at, value)?);
                }
                Ok(())
            };
            let highlight = |locator: Value, note: &str| serde_json::json!({"deleted": false, "locator": locator, "color": "paper", "note": note});
            let mut on_text: Vec<_> = notes
                .iter()
                .filter(|(of, _)| *of == key)
                .filter_map(|(_, note)| match &note.target {
                    Target::Text { text, anchor } => Some((note, anchor.locator(text, book.page_count))),
                    Target::Page { .. } => None,
                })
                .collect();
            for (_, quote) in quotes.iter().filter(|(of, _)| *of == key) {
                quotes_moved.insert((key.clone(), quote.id.clone()));
                // A copy of a highlight that's here already, or was removed since.
                if state.highlights.keys().any(|of| crate::quotes::copy_of(of) == quote.id) {
                    continue;
                }
                let locator = quote.anchor.locator(&quote.text, book.page_count);
                // The note on the same words is the quote's own.
                match on_text.iter().position(|(_, at)| *at == locator) {
                    Some(at) => {
                        let (note, _) = on_text.remove(at);
                        notes_moved.insert((key.clone(), note.id.clone()));
                        let changed = quote.created_at.max(note.updated_at);
                        save(&quote.id, changed, highlight(locator, note.body.trim()))?;
                    }
                    None => save(&quote.id, quote.created_at, highlight(locator, ""))?,
                }
            }
            for (note, locator) in on_text {
                save(&note.id, note.updated_at, highlight(locator, note.body.trim()))?;
                notes_moved.insert((key.clone(), note.id.clone()));
            }
            for (_, note) in notes.iter().filter(|(of, _)| *of == key) {
                let Some(locator) = note.target.place(book) else { continue };
                let value = serde_json::json!({"kind": "pageNote", "deleted": false, "locator": locator,
                    "note": note.body.trim(), "createdAt": note.created_at});
                if state.marks.get(&note.id).is_none_or(|old| old.updated_at < note.updated_at) {
                    added.push(self.put_mark(id, &note.id, note.updated_at, value)?);
                }
                notes_moved.insert((key.clone(), note.id.clone()));
            }
        }
        // Only once they're saved.
        self.quotes.forget("quotes", &quotes_moved)?;
        self.quotes.forget("notes", &notes_moved)?;
        Ok(added)
    }

    pub fn put_highlight(&self, book: &str, id: &str, updated_at: i64, value: Value) -> Result<SyncItem, String> {
        self.update_state(|s| {
            s.seq += 1;
            let seq = s.seq;
            let st = s.books.entry(book.to_string()).or_default();
            let item =
                SyncItem { seq, book_id: book.into(), kind: "highlight".into(), id: id.into(), updated_at, value };
            match st.highlights.get(id) {
                Some(old) if old.updated_at > updated_at => old.clone(),
                _ => {
                    st.highlights.insert(id.to_string(), item.clone());
                    item
                }
            }
        })
    }

    pub fn settings(&self) -> Option<Settings> {
        self.state.lock().ok()?.settings.clone()
    }

    pub fn put_settings(&self, settings: Value, updated_at: i64) -> Result<Settings, String> {
        self.update_state(|s| {
            if s.settings.as_ref().is_none_or(|old| updated_at >= old.updated_at) {
                s.settings = Some(Settings { settings, updated_at });
            }
            s.settings.clone().unwrap_or_default()
        })
    }

    pub(crate) fn manga(&self) -> MangaState {
        self.state.lock().map(|s| s.manga.clone()).unwrap_or_default()
    }

    pub(crate) fn set_manga_country(&self, country: &str) -> Result<(), String> {
        self.update_state(|s| s.manga.country = country.to_string())
    }

    pub(crate) fn koreader(&self) -> Option<crate::koreader::Account> {
        self.state.lock().ok().and_then(|s| s.koreader.clone())
    }

    pub(crate) fn set_koreader(&self, account: Option<crate::koreader::Account>) -> Result<(), String> {
        self.update_state(|s| s.koreader = account)
    }

    pub(crate) fn catalogs(&self) -> Vec<crate::opds::SavedCatalog> {
        self.state.lock().map(|s| s.catalogs.clone()).unwrap_or_default()
    }

    pub(crate) fn update_catalogs(&self, f: impl FnOnce(&mut Vec<crate::opds::SavedCatalog>)) -> Result<(), String> {
        self.update_state(|s| f(&mut s.catalogs))
    }

    pub(crate) fn origin(&self, book: &str) -> Option<crate::opds::Origin> {
        self.state.lock().ok()?.origins.get(book).cloned()
    }

    pub(crate) fn set_origin(&self, book: &str, origin: crate::opds::Origin) -> Result<(), String> {
        if self.origin(book).as_ref() == Some(&origin) {
            return Ok(());
        }
        self.update_state(|s| {
            s.origins.insert(book.into(), origin);
        })
    }

    /// Forgets where books came from when their catalog is removed.
    pub(crate) fn forget_origins(&self, catalog: &str) -> Result<(), String> {
        self.update_state(|s| s.origins.retain(|_, o| o.catalog != catalog))
    }

    pub(crate) fn streams(&self) -> Vec<crate::opds::Stream> {
        self.state.lock().map(|s| s.streams.clone()).unwrap_or_default()
    }

    pub(crate) fn update_streams(&self, f: impl FnOnce(&mut Vec<crate::opds::Stream>)) -> Result<(), String> {
        self.update_state(|s| f(&mut s.streams))
    }

    /// Changes the catalogs and leaves no earlier copy of the file, which had their keys.
    pub(crate) fn forget_catalog_addresses(
        &self,
        f: impl FnOnce(&mut Vec<crate::opds::SavedCatalog>),
    ) -> Result<(), String> {
        self.update_catalogs(f)?;
        self.profile.forget_previous(ProfileFile::Reading)
    }

    pub(crate) fn follow_manga(&self, id: u32, follow: bool) -> Result<(), String> {
        self.update_state(|s| {
            s.manga.follows.retain(|&known| known != id);
            if follow {
                s.manga.follows.push(id);
            }
        })
    }

    /// Follows a series up to the issue `seen`, or stops when there is none.
    pub(crate) fn follow_comics(&self, id: &str, seen: Option<u32>) -> Result<(), String> {
        self.update_state(|s| {
            s.manga.comics.retain(|known| known.id != id);
            s.manga.comics.extend(seen.map(|seen| ComicFollow { id: id.into(), seen }));
        })
    }

    /// Adds reading-speed samples and returns (median words per minute, samples kept).
    pub fn add_speed_samples(&self, samples: &[f64]) -> Result<(f64, usize), String> {
        self.update_state(|s| {
            s.speed_samples.extend_from_slice(samples);
            let excess = s.speed_samples.len().saturating_sub(200);
            s.speed_samples.drain(..excess);
            (median(&s.speed_samples), s.speed_samples.len())
        })
    }

    /// Words per minute: the median of recent samples once there are enough, else 250.
    pub fn reading_speed(&self) -> f64 {
        let samples = self.state.lock().map(|s| s.speed_samples.clone()).unwrap_or_default();
        if samples.len() < 10 { 250.0 } else { median(&samples) }
    }

    /// Forgets which highlights, marks, readings and collection members were deleted in the books
    /// `of` picks, so a restored server's copies of them show again.
    pub(crate) fn forget_deletions(&self, of: &dyn Fn(&str) -> bool) -> Result<(), String> {
        self.update_state(|s| {
            for (_, st) in s.books.iter_mut().filter(|(id, _)| of(id)) {
                st.highlights.retain(|_, item| item.value["deleted"] != true);
                st.marks.retain(|_, item| item.value["deleted"] != true);
                st.diary.retain(|_, item| item.value["deleted"] != true);
            }
            for members in s.collection_deletions.values_mut() {
                members.retain(|id, _| !of(id));
            }
        })
    }

    pub fn collections(&self) -> BTreeMap<String, BTreeMap<String, i64>> {
        self.state.lock().map(|s| s.collections.clone()).unwrap_or_default()
    }

    pub fn set_collection(&self, book: &str, name: &str, deleted: bool, updated_at: i64) -> Result<(), String> {
        self.update_state(|s| {
            backup::merge_collection(s, name.into(), book.into(), deleted, updated_at);
        })
    }
}

fn median(values: &[f64]) -> f64 {
    if values.is_empty() {
        return 250.0;
    }
    let mut v = values.to_vec();
    v.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    v[v.len() / 2]
}

/// What a later version reads of an EPUB: its layout and direction, and who and what it names.
fn apply_epub_layout(book: &mut Book, meta: &Meta) {
    book.fixed_layout = meta.fixed_layout;
    book.reading_direction = if meta.rtl { "rtl" } else { "ltr" }.into();
    book.extract_version = Kind::Epub.version_of(&book.path);
    book.page_count = meta.page_count;
    book.word_count = meta.word_count;
    book.spine.clone_from(&meta.spine);
    book.toc.clone_from(&meta.toc);
    book.credits.clone_from(&meta.credits);
    book.tagged = Tagged {
        series: meta.series.clone(),
        number: meta.series_index.map(|n| n.to_string()).unwrap_or_default(),
        ..Tagged::default()
    };
}

/// A comic's title, series, credits and cover date from its name and ComicInfo.xml, by
/// the server's rules (server/internal/library/extract.go comicBook).
fn comic_metadata(book: &mut Book, info: Option<&comic::ComicInfo>, issue: Option<&str>) {
    let stem = match issue {
        Some(folder) => folder.to_string(),
        None => if book.kind == Kind::ImageFolder { book.path.file_name() } else { book.path.file_stem() }
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default(),
    };
    let name = comic_names::parse(&stem);
    (book.year, book.month, book.date_source) = (None, None, String::new());
    if name.year > 0 {
        book.year = Some(name.year);
        book.month = (name.month > 0).then_some(name.month);
        book.date_source = if name.year_tag { "year" } else { "name" }.into();
    }
    book.tagged = Tagged::default();
    if let Some(info) = info {
        book.tagged = Tagged {
            series: info.series.clone(),
            number: info.number.trim().into(),
            volume: info.volume.trim().into(),
            format: info.format.trim().into(),
            title: info.title.clone(),
            folder: String::new(),
        };
        book.credits = info.credits.clone();
        book.description = info.summary.clone();
        for name in info.credits.writers.iter().chain(&info.credits.pencillers) {
            if !book.authors.contains(name) {
                book.authors.push(name.clone());
            }
        }
        if let Some(year) = info.year {
            (book.year, book.month, book.date_source) = (Some(year), info.month, "info".into());
        }
        book.language = info.language.clone();
        book.publisher = info.publisher.clone();
        if info.right_to_left() {
            book.reading_direction = "rtl".into();
        }
    }
    if let Some(folder) = issue.filter(|_| book.part.is_empty()) {
        book.tagged.folder = folder.into();
    }
    // The folder's own kind places it again when its scan is done.
    let kind = if book.reading_direction == "rtl" { "manga" } else { "comics" };
    let file = relative_path(book);
    book.place(kind, &file);
}

/// A book's path in its library folder, with `/` between folders; only its name for a
/// file opened on its own.
fn relative_path(book: &Book) -> String {
    let inside = book.folder.as_deref().and_then(|folder| book.path.strip_prefix(folder).ok());
    let path = inside.or_else(|| book.path.file_name().map(Path::new)).unwrap_or(&book.path);
    path.iter().map(|part| part.to_string_lossy()).collect::<Vec<_>>().join("/")
}

/// What a folder holds, which picks how its comics are placed in series and whether it
/// shows series or books: the reader's choice, or else what most of its books are and
/// whether it's called Manga.
fn folder_kind(library: &LibraryFile, folder: &Path) -> String {
    if let Some(kind) = library.folder_kinds.get(folder) {
        return kind.clone();
    }
    let (mut books, mut comics, mut rtl) = (0, 0, 0);
    for book in library.books.values().filter(|b| b.folder.as_deref() == Some(folder)) {
        books += 1;
        if book.kind.is_comic() {
            comics += 1;
            rtl += usize::from(book.reading_direction == "rtl");
        }
    }
    let named_manga = folder.file_name().is_some_and(|name| name.to_string_lossy().to_lowercase().contains("manga"));
    if comics * 2 <= books {
        "books"
    } else if rtl * 2 > comics || named_manga {
        "manga"
    } else {
        "comics"
    }
    .into()
}

/// Places a folder's books in series by its kind. Returns whether any changed. A book
/// read by an older version is left as it is until it's read again.
fn place_books(library: &mut LibraryFile, folder: &Path) -> bool {
    let kind = folder_kind(library, folder);
    let mut changed = false;
    for book in library.books.values_mut().filter(|b| b.folder.as_deref() == Some(folder)) {
        if book.extract_version < book.kind.extract_version() {
            continue;
        }
        let place = |b: &Book| (b.title.clone(), b.series.clone(), b.series_index, b.volume, b.chapter, b.special);
        let before = place(book);
        let file = relative_path(book);
        book.place(&kind, &file);
        changed |= place(book) != before;
    }
    changed
}

/// An issue's fingerprint: the file's, or for an issue folder in an archive of
/// several, sha256(file fingerprint + "#" + folder), as the server's are.
fn part_fingerprint(fingerprint: &str, part: &str) -> String {
    if part.is_empty() {
        return fingerprint.to_string();
    }
    let digest = Sha256::digest(format!("{fingerprint}#{part}").as_bytes());
    digest.iter().take(16).map(|b| format!("{b:02x}")).collect()
}

fn owning_folder<'a>(folders: &'a [PathBuf], file: &Path) -> Option<&'a Path> {
    folders
        .iter()
        .filter(|folder| file.starts_with(folder))
        .max_by_key(|folder| folder.as_os_str().len())
        .map(PathBuf::as_path)
}

/// A comic in a manga folder reads right to left, whatever its file says: taggers often
/// write "No" by default (the server's Book.Direction).
fn read_as(book: &mut Book, kind: &str) {
    if kind == "manga" && book.kind.is_comic() {
        book.reading_direction = "rtl".into();
    }
}

fn decorate(library: &LibraryFile, book: &mut Book) -> bool {
    if library.hidden.get(&book.id).is_some_and(|flag| flag.value) {
        return false;
    }
    if let Some(record) = library.overlays.get(&book.id) {
        if let Some(overlay) = &record.value {
            overlay.apply(book, record.updated_at);
        } else {
            // A reset can restore the embedded cover, whose previous URL must not be reused.
            book.updated_at = book.updated_at.max(record.updated_at);
        }
    }
    true
}

/// A cheap check for changed names, sizes, or timestamps. The normal scanner
/// still revalidates the mount before making any catalog changes.
pub struct FolderWatch {
    seen: BTreeMap<PathBuf, Option<u64>>,
}

impl FolderWatch {
    pub fn new() -> Self {
        Self { seen: BTreeMap::new() }
    }

    pub fn tick(&mut self, store: &Store) -> bool {
        use std::hash::{DefaultHasher, Hash, Hasher};
        if store.profile.blocked() {
            return false;
        }
        let mounts = Mounts::read();
        let (roots, expected, legacy) = {
            let library = store.library.lock().unwrap_or_else(|e| e.into_inner());
            (
                library.folders.clone(),
                library.folder_mounts.clone(),
                library.books.values().map(|book| book.path.clone()).collect::<Vec<_>>(),
            )
        };
        let mut changed = false;
        self.seen.retain(|folder, _| roots.contains(folder));
        for folder in roots {
            let mount = expected.get(&folder).map(PathBuf::as_path);
            let references = if mount.is_none() {
                legacy.iter().filter(|p| p.starts_with(&folder)).cloned().collect()
            } else {
                Vec::new()
            };
            let stamp = check_source(&mounts, &folder, mount, &references).ok().and_then(|(mount, _)| {
                let mut files = Vec::new();
                let mut errors = Vec::new();
                walk(&folder, &mut files, &mut errors, 0);
                if !errors.is_empty() {
                    return None;
                }
                let mut hash = DefaultHasher::new();
                mount.hash(&mut hash);
                for file in files {
                    let info = fs::symlink_metadata(&file).ok()?;
                    file.hash(&mut hash);
                    info.len().hash(&mut hash);
                    info.modified().ok().hash(&mut hash);
                }
                Some(hash.finish())
            });
            if self.seen.insert(folder.clone(), stamp) != Some(stamp) {
                if stamp.is_some() {
                    store.scan_folder(&folder);
                }
                changed = true;
            }
        }
        changed
    }
}

impl Default for FolderWatch {
    fn default() -> Self {
        Self::new()
    }
}

fn check_source(
    mounts: &Mounts,
    folder: &Path,
    previous_mount: Option<&Path>,
    legacy_books: &[PathBuf],
) -> Result<(PathBuf, fs::Metadata), String> {
    let access = |e| format!("Cannot read this folder. Reconnect its drive or check its permissions. {e}");
    let metadata = fs::symlink_metadata(folder).map_err(access)?;
    if !metadata.is_dir() {
        return Err("This folder is no longer a directory at its saved location.".into());
    }
    let mount = mounts.root(folder).map_err(access)?;
    if previous_mount.is_some_and(|previous| previous != mount) {
        return Err("The source drive is not mounted here. Reconnect it and rescan.".into());
    }
    let _directory = fs::read_dir(folder).map_err(access)?;
    if previous_mount.is_none()
        && !legacy_books.is_empty()
        && !legacy_books.iter().any(|path| fs::metadata(path).is_ok_and(|m| m.is_file() || m.is_dir()))
    {
        // A profile made before mount tracking can't distinguish an empty,
        // disconnected mount directory from deliberate removal of every book.
        return Err("The previous source cannot be verified. Reconnect it before rescanning. To forget this folder, remove it from the library.".into());
    }
    Ok((mount, metadata))
}

#[cfg(unix)]
fn same_directory(before: &fs::Metadata, after: &fs::Metadata) -> bool {
    use std::os::unix::fs::MetadataExt;
    (before.dev(), before.ino()) == (after.dev(), after.ino())
}

#[cfg(windows)]
fn same_directory(before: &fs::Metadata, after: &fs::Metadata) -> bool {
    before.created().ok() == after.created().ok()
}

/// Book files under `dir`, skipping hidden folders; at most 8 levels deep.
/// Report incomplete traversal so a bad directory never looks like a deletion.
fn walk(dir: &Path, out: &mut Vec<PathBuf>, failed: &mut Vec<(PathBuf, String)>, depth: usize) {
    if depth > 8 {
        return;
    }
    if crate::comic_sources::image_folder(dir) {
        out.push(dir.to_path_buf());
    }
    let entries = match fs::read_dir(dir) {
        Ok(entries) => entries,
        Err(error) => {
            failed.push((dir.to_path_buf(), format!("Could not read folder. {error}")));
            return;
        }
    };
    let mut entries: Vec<_> = entries
        .filter_map(|entry| match entry {
            Ok(entry) => Some(entry),
            Err(error) => {
                failed.push((dir.to_path_buf(), format!("Could not list all files. {error}")));
                None
            }
        })
        .collect();
    entries.sort_by_key(|e| e.file_name());
    for e in entries {
        if e.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        let path = e.path();
        let kind = match e.file_type() {
            Ok(kind) => kind,
            Err(error) => {
                failed.push((path, format!("Could not check file. {error}")));
                continue;
            }
        };
        if kind.is_dir() {
            walk(&path, out, failed, depth + 1);
        } else if kind.is_file()
            && let Some(format) = Kind::from_path(&path)
        {
            // Notes and web pages among books aren't books, unless they're opened by hand. A
            // Kindle copy beside an EPUB is the same book.
            match convert::group(&path) {
                Some(convert::Group::Text) => continue,
                Some(convert::Group::Kindle) if convert::has_better(&path) => continue,
                _ => {}
            }
            match e.metadata() {
                // Empty comics stay in: the scan reads them as placeholders that date others.
                Ok(meta) if format == Kind::Pdf || format.is_comic() || meta.len() > 0 => out.push(path),
                Ok(_) => {}
                Err(error) => failed.push((path, format!("Could not check file. {error}"))),
            }
        }
    }
}

fn write_atomic(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, bytes)?;
    fs::rename(&tmp, path)
}

pub(crate) fn author_sort(book: &Book) -> String {
    book.authors.first().map(|a| sort_name(a)).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn linking_moves_state_to_the_server_id() {
        let dir = std::env::temp_dir().join(format!("monterrey-link-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let store = Store::open(dir.join("data"), dir.join("cache"));
        let p = |at: i64| Progress {
            locator: serde_json::json!({"href": "a"}),
            total_progression: 0.1,
            progress_updated_at: at,
            device_name: String::new(),
        };
        store.set_progress("local", p(10), false).unwrap();
        store.set_status("local", Some("reading"), true, 10, false).unwrap();
        store.put_highlight("local", "h1", 10, serde_json::json!({"note": "here"})).unwrap();
        store.put_mark("local", "m1", 10, serde_json::json!({"locator": {"href": "chapter.xhtml"}})).unwrap();
        store.set_collection("local", "Shelf", false, 10).unwrap();
        store.set_progress("server", p(20), false).unwrap();
        store.put_highlight("server", "h1", 5, serde_json::json!({"note": "older"})).unwrap();
        store.link_server_id("local", "server").unwrap();
        let st = store.state("server");
        assert_eq!(st.progress.unwrap().progress_updated_at, 20, "the newer position stays");
        assert_eq!((st.status.as_str(), st.last_opened_at), ("reading", Some(10)));
        assert_eq!(st.highlights["h1"].value["note"], "here");
        assert_eq!(st.marks["m1"].value["locator"]["href"], "chapter.xhtml");
        assert_eq!(st.marks["m1"].book_id, "server");
        assert!(store.state("local").progress.is_none());
        assert!(store.marks("local").is_empty());
        assert!(store.collections()["Shelf"].contains_key("server"));
        let _ = fs::remove_dir_all(&dir);
    }
}
