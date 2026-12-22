use super::{BookState, Bookmark, ComicView, LibraryFile, StateFile, Store};
use crate::archive::{MAX_ENTRY, Zip, read_bounded};
use crate::cache::component;
use crate::catalog::{Versioned, valid_cover_id, valid_shelf};
use crate::model::Kind;
use crate::notes::NoteBackup;
use crate::profile::{BLOCKED, ProfileFile};
use crate::quotes::{QuoteBackupRow, Quotes};
use crate::words::WordBackup;
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::io::{Seek, Write};
use std::path::Path;
use zip::write::SimpleFileOptions;

// A library can have both the embedded and edited cover for every book.
const BACKUP_ENTRIES: usize = 32_768;

#[derive(Serialize, Deserialize)]
struct Manifest {
    kind: String,
    version: u32,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupSummary {
    books: usize,
    reading_records: usize,
    covers: usize,
}

impl Store {
    /// A fixed member list, not a walk of the profile. No credentials, server profile,
    /// cached remote books or original book files are included.
    pub fn export_backup<W: Write + Seek>(&self, target: W) -> Result<(), String> {
        if self.profile.blocked() {
            return Err(BLOCKED.into());
        }
        let (library, state) = {
            let library = self.library.lock().map_err(|e| e.to_string())?;
            let state = self.state.lock().map_err(|e| e.to_string())?;
            (library.clone(), state.clone())
        };
        let mut writer = zip::ZipWriter::new(target);
        let mut budget = crate::archive::ArchiveBudget::default();
        let mut add = |name: &str, data: &[u8]| -> Result<(), String> {
            budget.add_with_entry_limit(data.len() as u64, BACKUP_ENTRIES)?;
            writer
                .start_file(name, SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated))
                .map_err(|e| e.to_string())?;
            writer.write_all(data).map_err(|e| e.to_string())
        };
        add("manifest.json", &encode(&Manifest { kind: "monterrey-library".into(), version: 2 })?)?;
        add("library.json", &encode(&library)?)?;
        add("state.json", &encode(&state)?)?;
        let quotes = self.quotes.snapshot()?;
        if !quotes.is_empty() {
            add("quotes.json", &encode(&quotes)?)?;
        }
        let notes = self.quotes.notes_snapshot()?;
        if !notes.is_empty() {
            add("notes.json", &encode(&notes)?)?;
        }
        let words = self.quotes.words_snapshot()?;
        if !words.is_empty() {
            add("words.json", &encode(&words)?)?;
        }
        for id in cover_ids(&library) {
            let path = self.cover_path(&id, "md");
            if !path.symlink_metadata().is_ok_and(|meta| meta.is_file()) {
                continue;
            }
            let bytes = read_bounded(File::open(path).map_err(|e| e.to_string())?, 4 << 20)?;
            add(&format!("covers/{id}.jpg"), &bytes)?;
        }
        writer.finish().map(|_| ()).map_err(|e| e.to_string())
    }

    pub fn import_backup(&self, path: &Path) -> Result<BackupSummary, String> {
        if self.profile.blocked() {
            return Err(BLOCKED.into());
        }
        let mut zip = Zip::open_with_entry_limit(path, BACKUP_ENTRIES)?;
        let manifest: Manifest = decode(&mut zip, "manifest.json", 4096)?;
        if manifest.kind != "monterrey-library" || !matches!(manifest.version, 1 | 2) {
            return Err("This backup version is not supported.".into());
        }
        let mut incoming: LibraryFile = decode(&mut zip, "library.json", MAX_ENTRY)?;
        let state: StateFile = decode(&mut zip, "state.json", MAX_ENTRY)?;
        let quotes: Vec<QuoteBackupRow> = zip
            .read("quotes.json", MAX_ENTRY)?
            .map(|data| serde_json::from_slice(&data).map_err(|error| format!("Could not read quotes.json. {error}")))
            .transpose()?
            .unwrap_or_default();
        Quotes::validate_backup(&quotes)?;
        let notes: Vec<NoteBackup> = zip
            .read("notes.json", MAX_ENTRY)?
            .map(|data| serde_json::from_slice(&data).map_err(|error| format!("Could not read notes.json. {error}")))
            .transpose()?
            .unwrap_or_default();
        Quotes::validate_notes_backup(&notes)?;
        let words: Vec<WordBackup> = zip
            .read("words.json", MAX_ENTRY)?
            .map(|data| serde_json::from_slice(&data).map_err(|error| format!("Could not read words.json. {error}")))
            .transpose()?
            .unwrap_or_default();
        Quotes::validate_words_backup(&words)?;
        validate(&mut incoming)?;
        let mut available = BTreeSet::new();
        for id in cover_ids(&incoming) {
            if let Some(bytes) = zip.read(&format!("covers/{id}.jpg"), 4 << 20)? {
                if !bytes.starts_with(&[0xff, 0xd8])
                    || !crate::images::dimensions(&bytes).is_ok_and(|size| size.is_some())
                {
                    return Err("The backup contains an invalid cover image.".into());
                }
                available.insert(id);
            }
        }
        let summary =
            BackupSummary { books: incoming.books.len(), reading_records: state.books.len(), covers: available.len() };
        let _watch = self.folder_ops.lock().map_err(|e| e.to_string())?;
        let mut library = self.library.lock().map_err(|e| e.to_string())?;
        let mut current_state = self.state.lock().map_err(|e| e.to_string())?;
        let mut next = library.clone();
        let mut next_state = current_state.clone();
        merge_library(&mut next, incoming);
        merge_state(&mut next_state, state);
        // Read only validated member names and write only to profile-owned cover paths.
        for id in cover_ids(&next).intersection(&available) {
            if self.cover_path(id, "md").is_file() && self.cover_path(id, "sm").is_file() {
                continue;
            }
            let data = zip.read(&format!("covers/{id}.jpg"), 4 << 20)?.ok_or("Backup cover is missing.")?;
            if !self.write_covers(id, &data) {
                return Err("Could not restore a cover. Check available disk space.".into());
            }
        }
        self.profile.save(ProfileFile::Library, &next)?;
        if let Err(error) = self.profile.save(ProfileFile::Reading, &next_state) {
            if self.profile.save(ProfileFile::Library, &*library).is_err() {
                *library = next;
                return Err(format!("The library was restored but reading state could not be saved. {error}"));
            }
            return Err(error);
        }
        for id in next.books.keys() {
            self.cache.register(id);
        }
        for (id, book) in library.books.iter().filter(|(id, _)| !next.books.contains_key(*id)) {
            self.cache.forget(id, book.server_id.as_deref());
        }
        *library = next;
        *current_state = next_state;
        self.quotes.register(library.books.values())?;
        if !quotes.is_empty() {
            self.quotes.restore(quotes)?;
        }
        if !notes.is_empty() {
            self.quotes.restore_notes(notes)?;
        }
        if !words.is_empty() {
            self.quotes.restore_words(words)?;
        }
        Ok(summary)
    }
}

fn encode<T: Serialize>(value: &T) -> Result<Vec<u8>, String> {
    serde_json::to_vec(value).map_err(|e| e.to_string())
}

fn decode<T: DeserializeOwned>(zip: &mut Zip, key: &str, max: u64) -> Result<T, String> {
    let data = zip.read(key, max)?.ok_or_else(|| format!("This backup is missing {key}."))?;
    serde_json::from_slice(&data).map_err(|e| format!("Could not read {key}. {e}"))
}

fn cover_ids(library: &LibraryFile) -> BTreeSet<String> {
    library
        .books
        .values()
        .filter(|book| book.has_cover && component(&book.id))
        .map(|book| book.id.clone())
        .chain(
            library
                .overlays
                .values()
                .filter_map(|value| value.value.as_ref()?.cover.clone())
                .filter(|id| valid_cover_id(id)),
        )
        .collect()
}

fn validate(library: &mut LibraryFile) -> Result<(), String> {
    if library.books.iter().any(|(id, book)| {
        !component(id)
            || *id != book.id
            || !book.path.is_absolute()
            // A comic's kind is the archive it is, whatever its name says (Kind::inside).
            || (book.kind != Kind::ImageFolder
                && !Kind::from_path(&book.path)
                    .is_some_and(|named| named == book.kind || named.is_comic() && book.kind.is_comic()))
            || book.fingerprint.len() < 20
            || !book.fingerprint.bytes().all(|b| b.is_ascii_hexdigit())
            || book.folder.as_ref().is_some_and(|path| !path.is_absolute())
            || book.server_id.as_deref().is_some_and(|id| !component(id))
    }) || library.folders.iter().any(|path| !path.is_absolute())
    {
        return Err("The backup contains invalid book or folder records.".into());
    }
    if library
        .overlays
        .iter_mut()
        .any(|(key, record)| !component(key) || !record.value.as_mut().is_none_or(|o| o.normalize()))
        || library.hidden.keys().any(|id| !component(id))
        || library.folder_kinds.values().any(|kind| !matches!(kind.as_str(), "books" | "comics" | "manga"))
        || library
            .saved_searches
            .iter()
            .any(|(key, record)| key.len() > 240 || !record.value.as_deref().is_none_or(valid_shelf))
    {
        return Err("The backup contains invalid catalog annotations.".into());
    }
    Ok(())
}

fn merge_versioned<T>(current: &mut BTreeMap<String, Versioned<T>>, incoming: BTreeMap<String, Versioned<T>>) {
    for (key, value) in incoming {
        if current.get(&key).is_none_or(|old| old.updated_at < value.updated_at) {
            current.insert(key, value);
        }
    }
}

fn merge_library(current: &mut LibraryFile, incoming: LibraryFile) {
    let mut paths: BTreeMap<_, _> = current.books.values().map(|old| (old.path.clone(), old.id.clone())).collect();
    for (id, book) in incoming.books {
        if current.books.get(&id).is_some_and(|old| old.updated_at >= book.updated_at) {
            continue;
        }
        if let Some(other) = paths.get(&book.path).filter(|other| *other != &id) {
            if current.books.get(other).is_some_and(|old| old.updated_at >= book.updated_at) {
                continue;
            }
            current.books.remove(other);
        }
        if let Some(old) = current.books.get(&id) {
            paths.remove(&old.path);
        }
        paths.insert(book.path.clone(), id.clone());
        current.books.insert(id, book);
    }
    for path in incoming.folders {
        if !current.folders.contains(&path) {
            current.folders.push(path);
        }
    }
    for (path, mount) in incoming.folder_mounts {
        current.folder_mounts.entry(path).or_insert(mount);
    }
    for (path, kind) in incoming.folder_kinds {
        current.folder_kinds.entry(path).or_insert(kind);
    }
    merge_versioned(&mut current.overlays, incoming.overlays);
    merge_versioned(&mut current.hidden, incoming.hidden);
    merge_versioned(&mut current.saved_searches, incoming.saved_searches);
}

pub(super) fn merge_local_marks(
    current: &mut BookState,
    bookmarks: BTreeMap<String, Bookmark>,
    deletions: BTreeMap<String, i64>,
    view: Option<ComicView>,
    at: i64,
) {
    if current.comic_view.is_none() || current.comic_view_updated_at < at {
        current.comic_view = view.filter(ComicView::valid);
        current.comic_view_updated_at = at;
    }
    for (id, at) in deletions {
        let value = current.bookmark_deletions.entry(id).or_default();
        *value = (*value).max(at);
    }
    for (id, bookmark) in bookmarks {
        if current.bookmarks.get(&id).is_none_or(|old| old.created_at < bookmark.created_at) {
            current.bookmarks.insert(id, bookmark);
        }
    }
    current
        .bookmarks
        .retain(|id, bookmark| current.bookmark_deletions.get(id).is_none_or(|at| *at < bookmark.created_at));
}

pub(super) fn merge_collection(state: &mut StateFile, name: String, id: String, deleted: bool, at: i64) {
    let present = state.collections.get(&name).and_then(|c| c.get(&id)).copied();
    let removed = state.collection_deletions.get(&name).and_then(|c| c.get(&id)).copied();
    if present.is_some_and(|old| old > at) || removed.is_some_and(|old| old >= at) {
        return;
    }
    if deleted {
        if let Some(c) = state.collections.get_mut(&name) {
            c.remove(&id);
        }
        state.collection_deletions.entry(name.clone()).or_default().insert(id, at);
        if state.collections.get(&name).is_some_and(BTreeMap::is_empty) {
            state.collections.remove(&name);
        }
    } else {
        if let Some(c) = state.collection_deletions.get_mut(&name) {
            c.remove(&id);
        }
        state.collections.entry(name).or_default().insert(id, at);
    }
}

fn merge_state(current: &mut StateFile, incoming: StateFile) {
    current.seq = current.seq.max(incoming.seq);
    for (id, book) in incoming.books {
        let st = current.books.entry(id).or_default();
        if book.status_updated_at > st.status_updated_at {
            st.status = book.status;
            st.status_updated_at = book.status_updated_at;
        }
        st.last_opened_at = st.last_opened_at.max(book.last_opened_at);
        if let Some(progress) = book.progress
            && st.progress.as_ref().is_none_or(|old| old.progress_updated_at < progress.progress_updated_at)
        {
            st.progress = Some(progress);
        }
        for (id, highlight) in book.highlights {
            if st.highlights.get(&id).is_none_or(|old| old.updated_at < highlight.updated_at) {
                st.highlights.insert(id, highlight);
            }
        }
        super::personal::merge_diary(st, book.diary, None);
        merge_local_marks(st, book.bookmarks, book.bookmark_deletions, book.comic_view, book.comic_view_updated_at);
    }
    if let Some(settings) = incoming.settings
        && current.settings.as_ref().is_none_or(|s| s.updated_at < settings.updated_at)
    {
        current.settings = Some(settings);
    }
    super::personal::merge(current, incoming.items, incoming.lists, incoming.sessions, incoming.series_seen);
    if current.speed_samples.is_empty() {
        current.speed_samples = incoming.speed_samples.into_iter().take(200).collect();
    }
    for (name, members) in incoming.collections {
        for (id, at) in members {
            merge_collection(current, name.clone(), id, false, at);
        }
    }
    for (name, members) in incoming.collection_deletions {
        for (id, at) in members {
            merge_collection(current, name.clone(), id, true, at);
        }
    }
}
