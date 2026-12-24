//! A shared byte budget for derived files only. A solid RAR is one eviction
//! unit. We let only one writer fill a RAR at a time, pin it while it writes,
//! and make room before each write (including atomic staging files).

use std::collections::{BTreeMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, SystemTime};

use crate::archive::{MAX_ENTRY, read_bounded};

const BUDGET: u64 = 2 << 30;
pub(crate) const RAR_COMPLETE: &str = "complete-v2";
const RAR_PARTIAL: &str = "partial";

pub(crate) struct Cache {
    root: PathBuf,
    limit: u64,
    state: Mutex<State>,
    idle: Condvar,
}

#[derive(Default)]
struct State {
    entries: BTreeMap<PathBuf, Entry>,
    used: u64,
    local: HashSet<String>,
    remote: HashSet<String>,
    // Waiting jobs don't reserve disk space. The active worker can be
    // cancelled, and releases the slot even on errors.
    writer: Option<PathBuf>,
    writer_stop: Option<Arc<AtomicBool>>,
}

struct Entry {
    directory: bool,
    bytes: u64,
    used_at: SystemTime,
}

pub(crate) fn component(name: &str) -> bool {
    !name.is_empty() && name.len() <= 128 && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

impl Cache {
    pub(crate) fn open(root: PathBuf, local: HashSet<String>, aliases: HashSet<String>, prune: bool) -> Self {
        Self::load(root, BUDGET, local, aliases, prune)
    }

    fn load(root: PathBuf, limit: u64, local: HashSet<String>, aliases: HashSet<String>, prune: bool) -> Self {
        let mut state = State { local, ..State::default() };
        if directory(&root).is_ok() {
            for relative in
                ["rar", "pages", "server-covers", "gutenberg-covers", "manga-covers", "comic-covers", "opds-covers"]
            {
                for child in list(&root.join(relative)) {
                    let relative = Path::new(relative).join(child.file_name());
                    let Ok(meta) = child.path().symlink_metadata() else { continue };
                    let (bytes, used_at) = if meta.is_dir() && relative.starts_with("rar") {
                        stat_group(&child.path())
                    } else if meta.is_dir() && relative.starts_with("pages") {
                        for file in list(&child.path()) {
                            if let Ok(meta) = file.path().symlink_metadata()
                                && meta.is_file()
                            {
                                state.add(relative.join(file.file_name()), false, meta.len(), used(&meta));
                            }
                        }
                        continue;
                    } else if meta.is_file() {
                        (meta.len(), used(&meta))
                    } else {
                        continue;
                    };
                    state.add(relative, meta.is_dir(), bytes, used_at);
                }
            }
        }
        let cache = Self { root, limit, state: Mutex::new(state), idle: Condvar::new() };
        {
            let mut state = cache.lock();
            if prune {
                let stale: Vec<_> = state
                    .entries
                    .keys()
                    .filter(|key| {
                        let mut parts = key.iter();
                        matches!(parts.next().and_then(|s| s.to_str()), Some("rar" | "pages"))
                            && parts
                                .next()
                                .and_then(|s| s.to_str())
                                .is_some_and(|id| !state.local.contains(id) && !aliases.contains(id))
                    })
                    .cloned()
                    .collect();
                for key in stale {
                    cache.evict(&mut state, &key);
                }
            }
            cache.room(&mut state, 0);
        }
        cache
    }

    pub(crate) fn root(&self) -> &Path {
        &self.root
    }

    pub(crate) fn usage(&self) -> (u64, u64, bool) {
        let state = self.lock();
        (state.used, self.limit, state.writer.is_some())
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub(crate) fn register(&self, id: &str) {
        self.lock().local.insert(id.to_owned());
    }

    pub(crate) fn forget(&self, id: &str, alias: Option<&str>) {
        let mut state = self.lock();
        state.local.remove(id);
        for id in std::iter::once(id).chain(alias).filter(|id| component(id)) {
            if state.local.contains(id) {
                continue;
            }
            let rar = Path::new("rar").join(id);
            // Writers stage only under this lock, so removal can unlink the
            // derived files immediately, even with a decoder still running.
            if state.writer.as_ref() == Some(&rar)
                && let Some(stop) = &state.writer_stop
            {
                stop.store(true, Ordering::Relaxed);
            }
            self.evict(&mut state, &rar);
            let pages = Path::new("pages").join(id);
            self.remove_variants(&mut state, |key| key.starts_with(&pages));
            if self.safe_parent(&pages).is_ok() {
                let _ = fs::remove_dir(self.root.join(pages));
            }
        }
        self.idle.notify_all();
    }

    pub(crate) fn keep_remote(&self, ids: HashSet<String>) {
        let mut state = self.lock();
        state.remote = ids;
        let State { remote, .. } = &*state;
        let stale: Vec<_> = state
            .entries
            .keys()
            .filter(|key| {
                key.starts_with("server-covers")
                    && key
                        .file_name()
                        .and_then(|s| s.to_str())
                        .and_then(|s| s.rsplitn(3, '-').nth(2))
                        .is_none_or(|id| !remote.contains(id))
            })
            .cloned()
            .collect();
        for key in stale {
            self.evict(&mut state, &key);
        }
    }

    fn remove_variants(&self, state: &mut State, matches: impl Fn(&Path) -> bool) {
        let keys: Vec<_> = state.entries.keys().filter(|p| matches(p)).cloned().collect();
        for key in keys {
            self.evict(state, &key);
        }
    }

    /// Removes everything kept in these folders of the cache; a comic still being unpacked
    /// stays. Whether all of it went.
    pub(crate) fn clear(&self, folders: &[&str]) -> bool {
        let mut state = self.lock();
        let keys: Vec<_> =
            state.entries.keys().filter(|key| folders.iter().any(|folder| key.starts_with(folder))).cloned().collect();
        let mut all = true;
        for key in keys {
            all &= state.writer.as_ref() != Some(&key) && self.evict(&mut state, &key);
        }
        all
    }

    pub(crate) fn page(&self, id: &str, variant: &str) -> Option<Vec<u8>> {
        let key = page_key(id, variant)?;
        self.read(&mut self.lock(), &key, &key)
    }

    pub(crate) fn put_page(&self, id: &str, variant: &str, data: &[u8]) {
        if let Some(key) = page_key(id, variant) {
            let mut state = self.lock();
            if state.local.contains(id) {
                self.put(&mut state, key, data);
            }
        }
    }

    pub(crate) fn remote_cover(&self, id: &str, size: &str, version: i64) -> Option<Vec<u8>> {
        let key = cover_key(id, size, version)?;
        let mut state = self.lock();
        if !state.remote.contains(id) {
            return None;
        }
        self.read(&mut state, &key, &key)
    }

    pub(crate) fn put_remote_cover(&self, id: &str, size: &str, version: i64, data: &[u8]) {
        if let Some(key) = cover_key(id, size, version) {
            let mut state = self.lock();
            if state.remote.contains(id) {
                self.put(&mut state, key, data);
            }
        }
    }

    /// A gallery cover fetched from the web: `folder` is "gutenberg-covers",
    /// "manga-covers", "comic-covers" or "opds-covers" (the last two keyed by a hash).
    pub(crate) fn web_cover(&self, folder: &str, id: u64) -> Option<Vec<u8>> {
        let key = Path::new(folder).join(format!("{id}.jpg"));
        self.read(&mut self.lock(), &key, &key)
    }

    pub(crate) fn put_web_cover(&self, folder: &str, id: u64, data: &[u8]) {
        let key = Path::new(folder).join(format!("{id}.jpg"));
        self.put(&mut self.lock(), key, data);
    }

    /// The handle stays under the cache lock while reading, so an eviction
    /// can't leave unlinked files occupying disk while we admit new writes.
    fn read(&self, state: &mut State, key: &Path, file: &Path) -> Option<Vec<u8>> {
        if !state.entries.contains_key(key) {
            return None;
        }
        let path = self.root.join(file);
        if self.safe_parent(file).is_err() || !path.symlink_metadata().is_ok_and(|m| m.is_file()) {
            return None;
        }
        let file = File::open(path).ok()?;
        let result = read_bounded(file, MAX_ENTRY).ok()?;
        self.touch(state, key);
        Some(result)
    }

    fn touch(&self, state: &mut State, key: &Path) {
        let Some(entry) = state.entries.get_mut(key) else { return };
        let now = SystemTime::now();
        entry.used_at = now;
        let file_key = if entry.directory { key.join(RAR_COMPLETE) } else { key.to_path_buf() };
        let path = self.root.join(&file_key);
        if self.safe_parent(&file_key).is_ok()
            && path.symlink_metadata().is_ok_and(|m| m.is_file())
            && let Ok(file) = OpenOptions::new().write(true).open(path)
        {
            let _ = file.set_modified(now);
        }
    }

    fn put(&self, state: &mut State, key: PathBuf, data: &[u8]) {
        let size = data.len() as u64;
        if size > MAX_ENTRY || !self.room(state, size) {
            return;
        }
        if let Ok(parent) = self.ensure_parent(&key)
            && stage(&parent, &self.root.join(&key), data).is_ok()
        {
            state.add(key, false, size, SystemTime::now());
        }
    }

    fn room(&self, state: &mut State, extra: u64) -> bool {
        if extra > self.limit {
            return false;
        }
        if state.used <= self.limit - extra {
            return true;
        }
        let mut lru: Vec<_> = state
            .entries
            .iter()
            .filter(|(key, _)| state.writer.as_ref() != Some(*key))
            .map(|(key, entry)| (entry.used_at, key.clone()))
            .collect();
        lru.sort_unstable();
        for (_, key) in lru {
            self.evict(state, &key);
            if state.used <= self.limit - extra {
                return true;
            }
        }
        false
    }

    fn evict(&self, state: &mut State, key: &Path) -> bool {
        let Some(entry) = state.entries.get(key) else { return true };
        let path = self.root.join(key);
        let removal = self
            .safe_parent(key)
            .and_then(|_| if entry.directory { fs::remove_dir_all(&path) } else { fs::remove_file(&path) });
        if removal.is_ok() || removal.is_err_and(|e| e.kind() == io::ErrorKind::NotFound) {
            state.remove(key);
            if key.starts_with("pages")
                && let Some(parent) = path.parent()
                && parent != self.root.join("pages")
            {
                let _ = fs::remove_dir(parent);
            }
            return true;
        }
        false
    }

    pub(crate) fn has_rar(&self, id: &str) -> bool {
        component(id) && self.lock().entries.contains_key(&Path::new("rar").join(id))
    }

    pub(crate) fn rar_complete(&self, id: &str) -> bool {
        if !component(id) {
            return false;
        }
        let key = Path::new("rar").join(id);
        let marker = key.join(RAR_COMPLETE);
        self.lock().entries.contains_key(&key)
            && self.safe_parent(&marker).is_ok()
            && self.root.join(marker).symlink_metadata().is_ok_and(|m| m.is_file())
    }

    pub(crate) fn rar_has_page(&self, id: &str, n: usize) -> bool {
        if !component(id) {
            return false;
        }
        let key = Path::new("rar").join(id);
        let state = self.lock();
        let file = key.join(n.to_string());
        state.entries.contains_key(&key)
            && self.safe_parent(&file).is_ok()
            && self.root.join(file).symlink_metadata().is_ok_and(|m| m.is_file())
    }

    pub(crate) fn rar_page(&self, id: &str, n: usize) -> Option<Vec<u8>> {
        if !component(id) {
            return None;
        }
        let key = Path::new("rar").join(id);
        self.read(&mut self.lock(), &key, &key.join(n.to_string()))
    }

    pub(crate) fn extracted_geometry(&self, id: &str, count: usize) -> Option<Vec<Option<(u32, u32)>>> {
        if !component(id) || count > crate::archive::MAX_ENTRIES {
            return None;
        }
        let key = Path::new("rar").join(id);
        let file = key.join("geometry");
        let mut state = self.lock();
        if !state.entries.contains_key(&key)
            || self.safe_parent(&file).is_err()
            || !self.root.join(&file).symlink_metadata().is_ok_and(|m| m.is_file() && m.len() == (count * 8) as u64)
        {
            return None;
        }
        let bytes = read_bounded(File::open(self.root.join(file)).ok()?, (count * 8) as u64).ok()?;
        self.touch(&mut state, &key);
        Some(
            bytes
                .as_chunks::<8>()
                .0
                .iter()
                .map(|bytes| {
                    let width = u32::from_le_bytes(bytes[..4].try_into().unwrap());
                    let height = u32::from_le_bytes(bytes[4..].try_into().unwrap());
                    (width != 0 && height != 0).then_some((width, height))
                })
                .collect(),
        )
    }

    pub(crate) fn begin_rar(&self, id: &str, stop: &Arc<AtomicBool>) -> Result<RarWrite<'_>, String> {
        if !component(id) {
            return Err("Invalid local book ID.".into());
        }
        let key = Path::new("rar").join(id);
        let mut state = self.lock();
        loop {
            if stop.load(Ordering::Relaxed) || !state.local.contains(id) {
                return Err("Extraction cancelled.".into());
            }
            if state.writer.is_none() {
                break;
            }
            state = self.idle.wait_timeout(state, Duration::from_millis(80)).unwrap_or_else(|e| e.into_inner()).0;
        }
        // Restart rather than trust files from a cancelled, failed or killed attempt.
        if !self.evict(&mut state, &key) {
            return Err("Could not clear the previous CBR extraction. Retry the page.".into());
        }
        let partial = key.join(RAR_PARTIAL).join("page");
        self.ensure_parent(&partial)
            .map_err(|e| format!("Could not prepare the CBR cache. Check available space and retry. {e}"))?;
        state.add(key.clone(), true, 0, SystemTime::now());
        state.writer = Some(key.clone());
        state.writer_stop = Some(stop.clone());
        Ok(RarWrite { cache: self, key, id: id.to_owned() })
    }

    fn safe_parent(&self, key: &Path) -> io::Result<()> {
        directory(&self.root)?;
        let mut path = self.root.clone();
        if let Some(parent) = key.parent() {
            for component in parent {
                path.push(component);
                directory(&path)?;
            }
        }
        Ok(())
    }

    fn ensure_parent(&self, key: &Path) -> io::Result<PathBuf> {
        fs::create_dir_all(&self.root)?;
        directory(&self.root)?;
        let mut path = self.root.clone();
        if let Some(parent) = key.parent() {
            for component in parent {
                path.push(component);
                if let Err(error) = fs::create_dir(&path)
                    && error.kind() != io::ErrorKind::AlreadyExists
                {
                    return Err(error);
                }
                directory(&path)?;
            }
        }
        Ok(path)
    }
}

pub(crate) struct RarWrite<'a> {
    cache: &'a Cache,
    key: PathBuf,
    id: String,
}

impl RarWrite<'_> {
    pub(crate) fn write(&self, index: usize, bytes: &[u8]) -> Result<(), String> {
        self.write_member(&index.to_string(), bytes)
    }

    pub(crate) fn write_geometry(&self, geometry: &[Option<(u32, u32)>]) -> Result<(), String> {
        let mut bytes = Vec::with_capacity(geometry.len() * 8);
        for size in geometry {
            let (width, height) = size.unwrap_or_default();
            bytes.extend(width.to_le_bytes());
            bytes.extend(height.to_le_bytes());
        }
        self.write_member("geometry", &bytes)
    }

    fn write_member(&self, member: &str, bytes: &[u8]) -> Result<(), String> {
        let mut state = self.cache.lock();
        if !state.local.contains(&self.id) || !state.entries.contains_key(&self.key) {
            return Err("This comic is no longer in the library.".into());
        }
        let size = bytes.len() as u64;
        if !self.cache.room(&mut state, size) {
            return Err("The comic cache is full. Check available space and retry.".into());
        }
        let group = self.cache.root.join(&self.key);
        let dest = group.join(member);
        let previous = dest.symlink_metadata().ok().filter(|m| m.is_file()).map_or(0, |m| m.len());
        stage(&group.join(RAR_PARTIAL), &dest, bytes)
            .map_err(|e| format!("Could not cache comic data. Check available space and retry. {e}"))?;
        state.used = state.used.saturating_sub(previous).saturating_add(size);
        if let Some(entry) = state.entries.get_mut(&self.key) {
            entry.bytes = entry.bytes.saturating_sub(previous).saturating_add(size);
            entry.used_at = SystemTime::now();
        }
        Ok(())
    }

    pub(crate) fn complete(&self) {
        let mut state = self.cache.lock();
        if state.local.contains(&self.id) && state.entries.contains_key(&self.key) {
            let group = self.cache.root.join(&self.key);
            // Tidied first: a complete comic has no half-written pages beside it.
            let _ = fs::remove_dir_all(group.join(RAR_PARTIAL));
            let _ = File::create_new(group.join(RAR_COMPLETE));
            self.cache.touch(&mut state, &self.key);
        }
    }
}

impl Drop for RarWrite<'_> {
    fn drop(&mut self) {
        let mut state = self.cache.lock();
        let _ = fs::remove_dir_all(self.cache.root.join(&self.key).join(RAR_PARTIAL));
        state.writer = None;
        state.writer_stop = None;
        if !state.local.contains(&self.id) {
            self.cache.evict(&mut state, &self.key);
        }
        self.cache.idle.notify_all();
    }
}

impl State {
    fn add(&mut self, key: PathBuf, directory: bool, bytes: u64, used_at: SystemTime) {
        self.remove(&key);
        self.entries.insert(key, Entry { directory, bytes, used_at });
        self.used = self.used.saturating_add(bytes);
    }

    fn remove(&mut self, key: &Path) {
        if let Some(old) = self.entries.remove(key) {
            self.used = self.used.saturating_sub(old.bytes);
        }
    }
}

fn page_key(id: &str, variant: &str) -> Option<PathBuf> {
    (component(id) && variant.strip_suffix(".jpg").or_else(|| variant.strip_suffix(".png")).is_some_and(component))
        .then(|| Path::new("pages").join(id).join(variant))
}

fn cover_key(id: &str, size: &str, version: i64) -> Option<PathBuf> {
    (component(id) && matches!(size, "sm" | "md") && version >= 0)
        .then(|| Path::new("server-covers").join(format!("{id}-{size}-{version}.jpg")))
}

fn stage(dir: &Path, dest: &Path, data: &[u8]) -> io::Result<()> {
    directory(dir)?;
    let mut file = tempfile::NamedTempFile::new_in(dir)?;
    file.write_all(data)?;
    file.persist(dest).map_err(|e| e.error)?;
    Ok(())
}

fn directory(path: &Path) -> io::Result<()> {
    if path.symlink_metadata()?.is_dir() {
        Ok(())
    } else {
        Err(io::Error::new(io::ErrorKind::InvalidInput, "The cache path is not a directory."))
    }
}

fn list(path: &Path) -> impl Iterator<Item = fs::DirEntry> {
    directory(path).and_then(|()| fs::read_dir(path)).ok().into_iter().flatten().flatten()
}

fn used(meta: &fs::Metadata) -> SystemTime {
    meta.modified().unwrap_or(SystemTime::UNIX_EPOCH)
}

fn stat_group(path: &Path) -> (u64, SystemTime) {
    let mut todo = vec![path.to_path_buf()];
    let mut bytes = 0u64;
    let mut recent = SystemTime::UNIX_EPOCH;
    while let Some(dir) = todo.pop() {
        for child in list(&dir) {
            if let Ok(meta) = child.path().symlink_metadata() {
                if meta.is_dir() {
                    todo.push(child.path());
                } else if meta.is_file() {
                    bytes = bytes.saturating_add(meta.len());
                    recent = recent.max(used(&meta));
                }
            }
        }
    }
    (bytes, recent)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(names: &[&str]) -> HashSet<String> {
        names.iter().map(|id| (*id).to_owned()).collect()
    }

    fn seed(root: &Path, key: &str, len: usize, at: u64) {
        let path = root.join(key);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, vec![1; len]).unwrap();
        OpenOptions::new()
            .write(true)
            .open(&path)
            .unwrap()
            .set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(at))
            .unwrap();
    }

    #[test]
    fn derived_directories_share_an_lru_budget_persisted_across_launches() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        seed(root, "rar/cbr/0", 40, 1);
        seed(root, "rar/cbr/complete-v2", 0, 1);
        seed(root, "server-covers/remote-sm-1.jpg", 25, 2);
        seed(root, "gutenberg-covers/35.jpg", 8, 1);
        seed(root, "pages/local/first.jpg", 25, 3);
        seed(root, "pages/old-pdf/thumb.jpg", 60, 4);
        seed(root, "unrelated/source.pdf", 150, 5);
        let open = || Cache::load(root.to_path_buf(), 100, ids(&["cbr", "local"]), ids(&[]), true);
        {
            let cache = open();
            cache.keep_remote(ids(&["remote"]));
            assert!(!root.join("pages/old-pdf").exists());
            assert_eq!(fs::metadata(root.join("server-covers/remote-sm-1.jpg")).unwrap().len(), 25);
            assert_eq!(fs::metadata(root.join("gutenberg-covers/35.jpg")).unwrap().len(), 8);
            assert_eq!(cache.rar_page("cbr", 0).unwrap().len(), 40);
            assert_eq!(cache.lock().used, 98);
        }
        // Recency from a hit, not just the time the file was created, survives
        // a restart. The next write evicts stale covers and a page.
        let cache = open();
        cache.keep_remote(ids(&["remote"]));
        cache.put_page("local", "second.jpg", &[2; 40]);
        assert_eq!(cache.lock().used, 80);
        assert!(cache.rar_complete("cbr"));
        assert_eq!(cache.page("local", "second.jpg").unwrap(), vec![2; 40]);
        assert!(!root.join("pages/local/first.jpg").exists());
        assert!(!root.join("server-covers/remote-sm-1.jpg").exists());
        assert!(!root.join("gutenberg-covers/35.jpg").exists());
        assert_eq!(fs::metadata(root.join("unrelated/source.pdf")).unwrap().len(), 150);
    }

    #[test]
    fn active_rar_is_pinned_and_removal_stops_publication_without_exceeding_the_cap() {
        let dir = tempfile::tempdir().unwrap();
        let cache = Cache::load(dir.path().to_path_buf(), 12, ids(&["first", "second"]), ids(&[]), true);
        let stop = Arc::new(AtomicBool::new(false));
        let writer = cache.begin_rar("first", &stop).unwrap();
        writer.write(0, &[1; 8]).unwrap();
        cache.put_page("second", "a.jpg", &[2; 6]);
        assert!(!dir.path().join("pages/second/a.jpg").exists());
        assert_eq!(cache.rar_page("first", 0).unwrap().len(), 8);
        assert!(writer.write(1, &[3; 6]).is_err());
        assert_eq!(cache.lock().used, 8);

        cache.forget("first", None);
        assert!(stop.load(Ordering::Relaxed));
        assert!(!dir.path().join("rar/first").exists());
        cache.register("first");
        assert!(writer.write(1, &[1; 3]).is_err());
        drop(writer);
        assert_eq!(cache.lock().used, 0);
        let second = cache.begin_rar("second", &Arc::new(AtomicBool::new(false))).unwrap();
        second.write(0, &[1; 12]).unwrap();
        second.complete();
        drop(second);
        cache.put_page("first", "a.jpg", &[1; 4]);
        assert_eq!(cache.lock().used, 4);
        assert!(!cache.has_rar("second"));
    }

    #[test]
    fn queued_rar_can_cancel_without_waiting_for_the_active_writer() {
        let dir = tempfile::tempdir().unwrap();
        let cache = Cache::load(dir.path().to_path_buf(), 30, ids(&["first", "second"]), ids(&[]), true);
        let writer = cache.begin_rar("first", &Arc::new(AtomicBool::new(false))).unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        std::thread::scope(|scope| {
            let (send, recv) = std::sync::mpsc::channel();
            let cache = &cache;
            let stop = &stop;
            scope.spawn(move || {
                send.send(cache.begin_rar("second", stop).is_err()).unwrap();
            });
            assert!(recv.recv_timeout(Duration::from_millis(50)).is_err());
            stop.store(true, Ordering::Relaxed);
            assert!(recv.recv_timeout(Duration::from_secs(2)).unwrap());
        });
        assert!(cache.has_rar("first"));
        drop(writer);
    }

    #[test]
    fn an_open_comic_reextracts_a_page_after_its_completed_group_is_evicted() {
        use crate::comic::{Comic, PageState, scan};
        use crate::model::Kind;
        use std::time::Instant;

        let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/ordinary.cbr");
        let names = scan(&source, Kind::Cbr).unwrap().pages.into_iter().map(|p| p.name).collect();
        let dir = tempfile::tempdir().unwrap();
        let cache = Arc::new(Cache::load(dir.path().to_path_buf(), 1024, ids(&["cbr", "local"]), ids(&[]), true));
        let comic = Comic::open(&source, Kind::Cbr, names, "cbr", cache.clone()).unwrap();
        let wait_complete = || {
            let deadline = Instant::now() + Duration::from_secs(4);
            loop {
                let state = comic.extraction(1, &source, None).unwrap().state;
                assert!(matches!(state, PageState::Ready | PageState::Extracting));
                if state == PageState::Ready && !comic.extracting() {
                    break;
                }
                assert!(Instant::now() < deadline, "extraction didn't finish");
                std::thread::sleep(Duration::from_millis(10));
            }
        };
        wait_complete();
        let (_, before) = comic.page(1).unwrap().unwrap();
        cache.put_page("local", "wide.jpg", &[1; 600]);
        assert!(!cache.rar_complete("cbr"));
        assert!(cache.page("local", "wide.jpg").is_some());
        wait_complete();
        assert_eq!(comic.page(1).unwrap().unwrap().1, before);
        assert!(cache.lock().used <= 1024);
    }

    #[cfg(unix)]
    #[test]
    fn never_follows_cache_symlinks_into_other_directories() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("cache");
        let outside = dir.path().join("books");
        fs::create_dir(&root).unwrap();
        fs::create_dir_all(outside.join("local")).unwrap();
        fs::write(outside.join("local/book.jpg"), b"original").unwrap();
        std::os::unix::fs::symlink(&outside, root.join("pages")).unwrap();

        let cache = Cache::load(root, 1, ids(&["local"]), ids(&[]), true);
        cache.put_page("local", "book.jpg", b"x");
        cache.forget("local", None);
        assert_eq!(fs::read(outside.join("local/book.jpg")).unwrap(), b"original");
    }
}
