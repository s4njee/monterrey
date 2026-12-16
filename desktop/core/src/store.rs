//! The local library and reading state, kept as two JSON files in the data folder:
//!
//! - `library.json`: folders and the books found in them (metadata, contents, pages);
//! - `state.json`: shelves, positions, bookmarks, highlights, collections and reading settings.
//!
//! Both are small, so each change rewrites the file (atomically, via a temporary
//! file). Book ids come from the file's fingerprint, so a moved or re-added file
//! keeps its place and highlights.

use std::collections::{BTreeMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::{fs, io};

use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::cache::Cache;
use crate::catalog::{Overlay, Versioned};
use crate::comic;
use crate::comic_dates::{Hints, date_all};
use crate::comic_names;
use crate::epub::{Epub, Meta};
use crate::images::{COVER_SIZES, resize_jpeg};
use crate::model::{Book, Kind, PageInfo};
use crate::mounts::Mounts;
use crate::pdf::{self, ImportResult};
use crate::profile::{BLOCKED, Profile, ProfileFile};
use crate::quotes::Quotes;
use crate::util::{fingerprint, now_ms, sort_name, sort_title};

#[path = "backup.rs"]
mod backup;

#[derive(Clone, Default, Serialize, Deserialize)]
struct LibraryFile {
    #[serde(default)]
    folders: Vec<PathBuf>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    folder_mounts: BTreeMap<PathBuf, PathBuf>,
    #[serde(default)]
    books: BTreeMap<String, Book>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    overlays: BTreeMap<String, Versioned<Option<Overlay>>>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    hidden: BTreeMap<String, Versioned<bool>>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    saved_searches: BTreeMap<String, Versioned<Option<String>>>,
}

#[derive(Default, Clone, Serialize, Deserialize)]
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

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Bookmark {
    pub id: String,
    pub locator: Value,
    pub created_at: i64,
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
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub bookmarks: BTreeMap<String, Bookmark>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub comic_view: Option<ComicView>,
    #[serde(default)]
    pub comic_view_updated_at: i64,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub bookmark_deletions: BTreeMap<String, i64>,
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ComicView {
    pub layout: String,
    pub direction: String,
    pub fit: String,
    pub zoom: f64,
}

impl ComicView {
    pub(crate) fn valid(&self) -> bool {
        matches!(self.layout.as_str(), "auto" | "single" | "spread" | "scroll")
            && matches!(self.direction.as_str(), "book" | "ltr" | "rtl")
            && matches!(self.fit.as_str(), "page" | "width" | "height" | "original")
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
    /// OPDS catalogs the reader added (SA-1), oldest first. Passwords are in the keychain.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    catalogs: Vec<crate::opds::SavedCatalog>,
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
}

impl MangaState {
    fn is_empty(&self) -> bool {
        self.country.is_empty() && self.follows.is_empty()
    }
}

pub struct Store {
    profile: Arc<Profile>,
    pub(crate) cache: Arc<Cache>,
    library: Mutex<LibraryFile>,
    folder_ops: Mutex<()>,
    state: Mutex<StateFile>,
    pub(crate) quotes: Quotes,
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
    pub books: usize,
    pub unavailable: Option<String>,
}

impl Store {
    pub fn open(data_dir: PathBuf, cache_dir: PathBuf) -> Self {
        let profile = Arc::new(Profile::new(data_dir));
        let library: LibraryFile = profile.load(ProfileFile::Library);
        let state = profile.load(ProfileFile::Reading);
        let quotes = Quotes::new(profile.dir());
        if !profile.blocked() && !library.books.is_empty() {
            let _ = quotes.register(library.books.values());
        }
        let ids = library.books.keys().cloned().collect();
        let aliases = library.books.values().filter_map(|b| b.server_id.clone()).collect();
        Self {
            cache: Arc::new(Cache::open(cache_dir, ids, aliases, !profile.blocked())),
            profile,
            library: Mutex::new(library),
            folder_ops: Mutex::default(),
            state: Mutex::new(state),
            quotes,
        }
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
        decorate(&library, &mut book).then_some(book)
    }

    pub(crate) fn display_books(&self) -> Vec<Book> {
        let library = self.library.lock().unwrap_or_else(|e| e.into_inner());
        library.books.values().cloned().filter_map(|mut book| decorate(&library, &mut book).then_some(book)).collect()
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
                backup::merge_local_marks(
                    st,
                    old.bookmarks,
                    old.bookmark_deletions,
                    old.comic_view,
                    old.comic_view_updated_at,
                );
            }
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
            snapshots.push((path.clone(), count, mount, legacy));
        }
        let books = lib.books.len();
        let opened = lib.books.values().filter(|b| b.folder.is_none()).count();
        drop(lib);

        let mounts = Mounts::read();
        let folders = snapshots
            .into_iter()
            .map(|(path, books, mount, legacy)| {
                let unavailable = check_source(&mounts, &path, mount.as_deref(), &legacy).err();
                FolderInfo { path, books, unavailable }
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
            Kind::from_path(&path).ok_or("Monterrey opens EPUB, PDF, CBZ, CBR, CB7, CBT and folders of images.")?
        };
        if !meta.is_file() && !meta.is_dir() {
            return Err("Choose a regular book file.".into());
        }
        let mtime = pdf::modified(&meta);

        // Unchanged since the last look: nothing to read.
        if kind != Kind::ImageFolder
            && let Ok(lib) = self.library.lock()
            && let Some(b) = lib.books.values().find(|b| b.path == path)
            && b.size == meta.len()
            && b.mtime == mtime
            && b.extract_version == kind.extract_version()
            && (folder.is_none() || b.folder.as_deref() == folder)
        {
            return Ok(b.id.clone());
        }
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
            fp[..20].to_string()
        };
        // Same content elsewhere (moved or copied): keep the record, update the path.
        let known = self.library.lock().ok().and_then(|lib| lib.books.get(&id).cloned());
        if let Some(mut b) = known.filter(|b| {
            kind != Kind::Pdf && b.kind == kind && b.fingerprint == fp && b.extract_version == kind.extract_version()
        }) {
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
            extract_version: kind.extract_version(),
            part: String::new(),
            folder: folder.map(Path::to_path_buf),
            title: String::new(),
            sort_title: String::new(),
            subtitle: String::new(),
            authors: Vec::new(),
            series: String::new(),
            series_index: None,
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
        };
        let cover = match kind {
            Kind::Pdf => {
                book.title = pdf::filename(&path);
                book.sort_title = sort_title(&book.title);
                self.register_pdf(book)?;
                return Ok(id);
            }
            Kind::Epub => {
                let epub = Epub::open(&path)?;
                let m = &epub.meta;
                book.title = m.title.clone();
                book.sort_title = m.sort_title.clone();
                book.subtitle = m.subtitle.clone();
                book.authors = m.authors.clone();
                book.series = m.series.clone();
                book.series_index = m.series_index;
                book.year = m.year;
                book.language = m.language.clone();
                book.publisher = m.publisher.clone();
                book.description = m.description.clone();
                book.identifiers = m.identifiers.clone();
                book.reading_direction = if m.rtl { "rtl" } else { "ltr" }.into();
                apply_epub_layout(&mut book, m);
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
                book.page_count = scanned.pages.len();
                book.pages = scanned.pages;
                scanned.cover
            }
        };
        if let Some(data) = cover {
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
        Ok(id)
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
            if old.mtime == book.mtime && old.size == book.size && old.extract_version == Kind::Pdf.extract_version() {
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
                ImportResult::Cover { .. } => return Err("Expected a PDF inspection result.".into()),
            }
            book.updated_at = now_ms();
            Ok(true)
        })
    }

    fn save_pdf_cover(&self, book: &mut Book, cover: Option<&str>) {
        book.pdf_cover_checked = true;
        if let Some(bytes) = cover.and_then(pdf::cover_bytes) {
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
        // Dates for comics whose own names don't give one (PAR-1).
        let mut dated = lib.clone();
        let mut comics: Vec<&mut Book> =
            dated.books.values_mut().filter(|b| b.kind.is_comic() && b.folder.as_deref() == Some(folder)).collect();
        if date_all(&mut comics, &hints) > 0 {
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

    /// Sets the shelf status (Some("") clears it) and/or marks the book opened.
    pub fn set_status(
        &self,
        id: &str,
        status: Option<&str>,
        opened: bool,
        updated_at: i64,
    ) -> Result<BookState, String> {
        let now = now_ms();
        let at = if updated_at > 0 { updated_at } else { now };
        self.update_state(|s| {
            let st = s.books.entry(id.to_string()).or_default();
            if let Some(status) = status
                && at >= st.status_updated_at
            {
                st.status = status.to_string();
                st.status_updated_at = at;
            }
            if opened && st.last_opened_at.is_none_or(|t| at >= t) {
                st.last_opened_at = Some(at);
            }
            st.clone()
        })
    }

    /// Saves a position if it's newer than the stored one (last write wins).
    pub fn set_progress(&self, id: &str, progress: Progress) -> Result<Progress, String> {
        self.update_state(|s| {
            let st = s.books.entry(id.to_string()).or_default();
            if st.progress.as_ref().is_none_or(|p| progress.progress_updated_at >= p.progress_updated_at) {
                st.progress = Some(progress);
            }
            st.progress.clone().unwrap_or_default()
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

    pub fn bookmarks(&self, id: &str) -> Vec<Bookmark> {
        let mut items: Vec<_> = self.state(id).bookmarks.into_values().collect();
        items.sort_by_key(|item| std::cmp::Reverse(item.created_at));
        items
    }

    pub fn add_bookmark(&self, book: &str, locator: Value) -> Result<Bookmark, String> {
        // Repeated saves of a position use the same id even across windows.
        let anchor = serde_json::json!([locator["href"], locator["type"], locator["locations"]]);
        let id = format!("{:x}", Sha256::digest(anchor.to_string()));
        self.update_state(|s| {
            let st = s.books.entry(book.to_string()).or_default();
            st.bookmark_deletions.remove(&id);
            st.bookmarks.entry(id.clone()).or_insert_with(|| Bookmark { id, locator, created_at: now_ms() }).clone()
        })
    }

    pub fn remove_bookmark(&self, book: &str, id: &str) -> Result<(), String> {
        self.update_state(|s| {
            if let Some(state) = s.books.get_mut(book)
                && state.bookmarks.remove(id).is_some()
            {
                state.bookmark_deletions.insert(id.into(), now_ms());
            }
        })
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

    pub(crate) fn catalogs(&self) -> Vec<crate::opds::SavedCatalog> {
        self.state.lock().map(|s| s.catalogs.clone()).unwrap_or_default()
    }

    pub(crate) fn update_catalogs(&self, f: impl FnOnce(&mut Vec<crate::opds::SavedCatalog>)) -> Result<(), String> {
        self.update_state(|s| f(&mut s.catalogs))
    }

    pub(crate) fn follow_manga(&self, id: u32, follow: bool) -> Result<(), String> {
        self.update_state(|s| {
            s.manga.follows.retain(|&known| known != id);
            if follow {
                s.manga.follows.push(id);
            }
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

/// Comic metadata from ComicInfo.xml, else guessed from the file name (as on the server).
fn apply_epub_layout(book: &mut Book, meta: &Meta) {
    book.fixed_layout = meta.fixed_layout;
    book.extract_version = Kind::Epub.extract_version();
    book.page_count = meta.page_count;
    book.word_count = meta.word_count;
    book.spine.clone_from(&meta.spine);
    book.toc.clone_from(&meta.toc);
}

/// A comic's title, series and cover date from its name and ComicInfo.xml, by the
/// server's rules (server/internal/library/extract.go comicBook).
fn comic_metadata(book: &mut Book, info: Option<&comic::ComicInfo>, issue: Option<&str>) {
    let stem = match issue {
        Some(folder) => folder.to_string(),
        None => if book.kind == Kind::ImageFolder { book.path.file_name() } else { book.path.file_stem() }
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default(),
    };
    let name = comic_names::parse(&stem);
    book.title = if name.title.is_empty() { stem.clone() } else { name.title.clone() };
    book.series = name.series.clone();
    book.series_index = if name.series.is_empty() { None } else { name.index() };
    if book.series.is_empty()
        && let Some((series, number)) = guess_series(&stem)
    {
        book.series = series;
        book.series_index = number.parse().ok();
    }
    (book.year, book.month, book.date_source) = (None, None, String::new());
    if name.year > 0 {
        book.year = Some(name.year);
        book.month = (name.month > 0).then_some(name.month);
        book.date_source = if name.year_tag { "year" } else { "name" }.into();
    }
    if let Some(info) = info {
        if !info.series.is_empty() {
            book.series = info.series.clone();
        }
        if let Ok(n) = info.number.trim().parse() {
            book.series_index = Some(n);
        }
        if !info.title.is_empty() || (!info.series.is_empty() && !info.number.is_empty()) {
            book.title = match (info.title.is_empty(), info.series.is_empty(), info.number.is_empty()) {
                (false, false, false) => format!("{} #{}: {}", info.series, info.number, info.title),
                (false, _, _) => info.title.clone(),
                _ => format!("{} #{}", info.series, info.number),
            };
        }
        book.description = info.summary.clone();
        for credit in [&info.writer, &info.penciller] {
            for name in credit.split(',').map(str::trim).filter(|n| !n.is_empty()) {
                if !book.authors.iter().any(|a| a == name) {
                    book.authors.push(name.to_string());
                }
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
    book.sort_title = sort_title(&book.title);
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

/// "Akira 01" -> ("Akira", "01"): a trailing number after a name.
fn guess_series(stem: &str) -> Option<(String, String)> {
    let stem = stem.trim();
    let digits = stem.chars().rev().take_while(|c| c.is_ascii_digit()).count();
    if digits == 0 || digits == stem.len() {
        return None;
    }
    let (name, number) = stem.split_at(stem.len() - digits);
    let name = name.trim_end_matches(|c: char| c.is_whitespace() || c == '#' || c == '-' || c == '_').trim();
    (!name.is_empty()).then(|| (name.to_string(), number.to_string()))
}

fn owning_folder<'a>(folders: &'a [PathBuf], file: &Path) -> Option<&'a Path> {
    folders
        .iter()
        .filter(|folder| file.starts_with(folder))
        .max_by_key(|folder| folder.as_os_str().len())
        .map(PathBuf::as_path)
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
        store.set_progress("local", p(10)).unwrap();
        store.set_status("local", Some("reading"), true, 10).unwrap();
        store.put_highlight("local", "h1", 10, serde_json::json!({"note": "here"})).unwrap();
        let bookmark = store.add_bookmark("local", serde_json::json!({"href": "chapter.xhtml"})).unwrap();
        store.set_collection("local", "Shelf", false, 10).unwrap();
        store.set_progress("server", p(20)).unwrap();
        store.put_highlight("server", "h1", 5, serde_json::json!({"note": "older"})).unwrap();
        store.link_server_id("local", "server").unwrap();
        let st = store.state("server");
        assert_eq!(st.progress.unwrap().progress_updated_at, 20, "the newer position stays");
        assert_eq!((st.status.as_str(), st.last_opened_at), ("reading", Some(10)));
        assert_eq!(st.highlights["h1"].value["note"], "here");
        assert_eq!(st.bookmarks[&bookmark.id].locator["href"], "chapter.xhtml");
        assert!(store.state("local").progress.is_none());
        assert!(store.bookmarks("local").is_empty());
        assert!(store.collections()["Shelf"].contains_key("server"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn series_from_name() {
        assert_eq!(guess_series("Akira 01"), Some(("Akira".into(), "01".into())));
        assert_eq!(guess_series("Saga #12"), Some(("Saga".into(), "12".into())));
        assert_eq!(guess_series("1984"), None);
        assert_eq!(guess_series("Watchmen"), None);
    }
}
