//! Versioning and durable replacement shared by all four desktop profile files.

use std::collections::BTreeMap;
use std::fs;
#[cfg(unix)]
use std::fs::File;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use serde::{Serialize, de::DeserializeOwned};
use serde_json::Value;
use tempfile::NamedTempFile;

const VERSION: u64 = 1;
pub const BLOCKED: &str = "The desktop profile needs attention before it can be opened.";

#[derive(Clone, Copy, Debug, Ord, PartialOrd, PartialEq, Eq, Serialize, serde::Deserialize)]
pub enum ProfileFile {
    #[serde(rename = "library.json")]
    Library,
    #[serde(rename = "state.json")]
    Reading,
    #[serde(rename = "server.json")]
    Server,
    #[serde(rename = "servers.json")]
    Servers,
    #[serde(rename = "windows.json")]
    Windows,
}

impl ProfileFile {
    fn name(self) -> &'static str {
        match self {
            Self::Library => "library.json",
            Self::Reading => "state.json",
            Self::Server => "server.json",
            Self::Servers => "servers.json",
            Self::Windows => "windows.json",
        }
    }
}

#[derive(Clone, Debug, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
enum Issue {
    Newer { version: u64 },
    Unreadable { backup: bool, detail: String },
    Restored,
}

#[derive(Default)]
struct Status {
    recovery: BTreeMap<ProfileFile, Issue>,
    writes: BTreeMap<ProfileFile, String>,
}

pub struct Profile {
    dir: PathBuf,
    status: Mutex<Status>,
    /// What each file held when it was last read or saved, so a save needn't parse the
    /// file again to know that it's sound (B16.11).
    known: Mutex<BTreeMap<ProfileFile, Vec<u8>>>,
    /// For a look at the profile beside a running app: nothing is saved.
    only_read: bool,
}

enum Loaded<T> {
    Good(T, Vec<u8>),
    Missing,
    Newer(u64),
    Unreadable(String),
}

impl Profile {
    pub fn new(dir: PathBuf) -> Self {
        Self { dir, status: Mutex::default(), known: Mutex::default(), only_read: false }
    }

    pub(crate) fn to_read(dir: PathBuf) -> Self {
        Self { only_read: true, ..Self::new(dir) }
    }

    pub(crate) fn only_read(&self) -> bool {
        self.only_read
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    fn path(&self, file: ProfileFile) -> PathBuf {
        self.dir.join(file.name())
    }

    pub fn blocked(&self) -> bool {
        !self.status.lock().unwrap().recovery.is_empty()
    }

    pub fn status(&self) -> Value {
        let status = self.status.lock().unwrap();
        serde_json::json!({
            "recovery": status.recovery,
            "writes": status.writes,
        })
    }

    fn issue<T: DeserializeOwned>(path: &Path, loaded: Loaded<T>) -> Option<Issue> {
        let has_backup = || matches!(read::<T>(&path.with_extension("json.bak")), Loaded::Good(..));
        match loaded {
            Loaded::Newer(version) => Some(Issue::Newer { version }),
            Loaded::Unreadable(detail) => Some(Issue::Unreadable { backup: has_backup(), detail }),
            Loaded::Missing
                if path.with_extension("json.bak").exists() || path.with_extension("json.broken").exists() =>
            {
                Some(Issue::Unreadable { backup: has_backup(), detail: "The primary file is missing.".into() })
            }
            _ => None,
        }
    }

    /// Only used when loading the profile at startup. The placeholder is never exposed
    /// to the reader, the sync worker or the disk while a recovery issue is pending.
    pub fn load<T: Default + DeserializeOwned>(&self, file: ProfileFile) -> T {
        let path = self.path(file);
        match read::<T>(&path) {
            Loaded::Good(value, bytes) => {
                self.known.lock().unwrap().insert(file, bytes);
                value
            }
            loaded => {
                if let Some(issue) = Self::issue(&path, loaded) {
                    self.status.lock().unwrap().recovery.insert(file, issue);
                }
                T::default()
            }
        }
    }

    /// Commits the new value before the caller changes its live state.
    pub fn save<T: Serialize + DeserializeOwned>(&self, file: ProfileFile, value: &T) -> Result<(), String> {
        if self.only_read {
            return Err("The profile was only opened to be read.".into());
        }
        let path = self.path(file);
        let mut status = self.status.lock().unwrap();
        if !status.recovery.is_empty() {
            return Err(BLOCKED.into());
        }
        let known = self.known.lock().unwrap().remove(&file);
        let previous = match known.filter(|known| fs::read(&path).is_ok_and(|now| now == *known)) {
            Some(bytes) => Some(bytes),
            // Changed by something else since: it's checked whole.
            None => match read::<T>(&path) {
                Loaded::Good(_, bytes) => Some(bytes),
                loaded => {
                    if let Some(issue) = Self::issue(&path, loaded) {
                        status.recovery.insert(file, issue);
                        return Err(BLOCKED.into());
                    }
                    None
                }
            },
        };
        let save = || -> io::Result<Option<String>> {
            let bytes = encode(value)?;
            let saved = if previous.as_deref() == Some(bytes.as_slice()) {
                None
            } else {
                fs::create_dir_all(&self.dir)?;
                let dir = Directory::open(&self.dir)?;
                replace(&dir, &path, &bytes, previous.as_deref(), stage)?
            };
            self.known.lock().unwrap().insert(file, bytes);
            Ok(saved)
        };
        match save() {
            Ok(None) => Ok(()), // A no-op is not evidence that the folder is writable again.
            Ok(Some(warning)) => {
                if warning.is_empty() {
                    status.writes.remove(&file);
                } else {
                    status.writes.insert(file, warning);
                }
                Ok(())
            }
            Err(error) => {
                let message = format!("Could not save {}. The last saved data was kept. {error}", file.name());
                status.writes.insert(file, message.clone());
                Err(message)
            }
        }
    }

    /// Makes the backup the same as the saved file, when the earlier copy has something
    /// in it that shouldn't stay on disk.
    pub fn forget_previous(&self, file: ProfileFile) -> Result<(), String> {
        let path = self.path(file);
        let status = self.status.lock().unwrap();
        if !status.recovery.is_empty() {
            return Err(BLOCKED.into());
        }
        let forget = || -> io::Result<()> {
            let dir = Directory::open(&self.dir)?;
            let current = fs::read(&path)?;
            stage(&self.dir, &current)?.persist(path.with_extension("json.bak")).map_err(|e| e.error)?;
            dir.sync()
        };
        forget().map_err(|e| format!("Could not replace the backup of {}. {e}", file.name()))
    }

    /// Restore only a validated backup, and never overwrite a profile from a
    /// newer app, even if the file changed after the issue was first detected.
    pub fn restore<T: Serialize + DeserializeOwned>(&self, file: ProfileFile) -> Result<(), String> {
        let path = self.path(file);
        let mut status = self.status.lock().unwrap();
        if !matches!(status.recovery.get(&file), Some(Issue::Unreadable { backup: true, .. })) {
            return Err("There is no recoverable backup for this file.".into());
        }
        let original = read::<T>(&path);
        if !matches!(original, Loaded::Unreadable(_) | Loaded::Missing) {
            if let Loaded::Newer(version) = original {
                status.recovery.insert(file, Issue::Newer { version });
            }
            return Err("The primary file has changed. Reopen Monterrey to check it again.".into());
        }
        let Loaded::Good(value, _) = read::<T>(&path.with_extension("json.bak")) else {
            status
                .recovery
                .insert(file, Issue::Unreadable { backup: false, detail: "The backup is no longer readable.".into() });
            return Err("The backup is no longer readable.".into());
        };
        let restore = || -> io::Result<()> {
            let dir = Directory::open(&self.dir)?;
            let broken = path.with_extension("json.broken");
            if matches!(original, Loaded::Unreadable(_)) && !broken.exists() {
                let original = fs::read(&path)?;
                stage(&self.dir, &original)?.persist_noclobber(broken).map_err(|e| e.error)?;
                dir.sync()?;
            }
            stage(&self.dir, &encode(&value)?)?.persist(&path).map_err(|e| e.error)?;
            // Commit already happened. On a failed directory sync the backup is
            // still intact. A restart will validate the primary again.
            if let Err(error) = dir.sync() {
                eprintln!("monterrey: restored {} but could not sync the profile directory: {error}", file.name());
            }
            Ok(())
        };
        restore().map_err(|e| format!("Could not restore {}. {e}", file.name()))?;
        status.writes.remove(&file);
        status.recovery.insert(file, Issue::Restored);
        Ok(())
    }
}

fn read<T: DeserializeOwned>(path: &Path) -> Loaded<T> {
    let bytes = match fs::read(path) {
        Ok(bytes) => bytes,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Loaded::Missing,
        Err(e) => return Loaded::Unreadable(e.to_string()),
    };
    let mut value: Value = match serde_json::from_slice(&bytes) {
        Ok(v) => v,
        Err(e) => return Loaded::Unreadable(e.to_string()),
    };
    let Some(object) = value.as_object_mut() else {
        return Loaded::Unreadable("Expected a JSON object.".into());
    };
    // A missing version is the 0.1.0 layout. Schema 1 adds only this field.
    if let Some(v) = object.remove("schemaVersion") {
        match v.as_u64() {
            Some(v) if v > VERSION => return Loaded::Newer(v),
            Some(0 | VERSION) => {}
            _ => return Loaded::Unreadable("Invalid profile schema version.".into()),
        }
    }
    match serde_json::from_value(value) {
        Ok(v) => Loaded::Good(v, bytes),
        Err(e) => Loaded::Unreadable(e.to_string()),
    }
}

fn encode<T: Serialize>(value: &T) -> io::Result<Vec<u8>> {
    // Written straight out: by way of a Value, it took three times as long.
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Versioned<'a, T> {
        schema_version: u64,
        #[serde(flatten)]
        value: &'a T,
    }
    serde_json::to_vec(&Versioned { schema_version: VERSION, value }).map_err(io::Error::other)
}

struct Directory {
    path: PathBuf,
    #[cfg(unix)]
    handle: File,
}

impl Directory {
    fn open(path: &Path) -> io::Result<Self> {
        Ok(Self {
            path: path.to_path_buf(),
            #[cfg(unix)]
            handle: File::open(path)?,
        })
    }

    fn sync(&self) -> io::Result<()> {
        #[cfg(unix)]
        self.handle.sync_all()?;
        Ok(())
    }
}

fn stage(dir: &Path, bytes: &[u8]) -> io::Result<NamedTempFile> {
    let mut temp = NamedTempFile::new_in(dir)?;
    temp.write_all(bytes)?;
    temp.as_file().sync_all()?;
    Ok(temp)
}

// Stage both generations before changing either filename. Publish the backup
// first, so interruption before the primary rename still leaves a valid primary.
fn replace(
    dir: &Directory,
    path: &Path,
    bytes: &[u8],
    previous: Option<&[u8]>,
    stage: impl Fn(&Path, &[u8]) -> io::Result<NamedTempFile>,
) -> io::Result<Option<String>> {
    let next = stage(&dir.path, bytes)?;
    if let Some(previous) = previous {
        stage(&dir.path, previous)?.persist(path.with_extension("json.bak")).map_err(|e| e.error)?;
        dir.sync()?;
    }
    next.persist(path).map_err(|e| e.error)?;
    Ok(Some(dir.sync().err().map_or(String::new(), |e| {
        format!(
            "{} was saved, but its directory could not be synced. {e}",
            path.file_name().unwrap_or_default().to_string_lossy()
        )
    })))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    #[cfg(unix)]
    fn killed_during_a_backup_write_reopens_the_last_saved_state() {
        use std::process::{Command, Stdio};
        use std::time::{Duration, Instant};

        let root = tempfile::tempdir().unwrap();
        let profile = Profile::new(root.path().into());
        let file = ProfileFile::Reading;
        profile.save(file, &json!({"seq": 9})).unwrap();
        profile.save(file, &json!({"seq": 10})).unwrap();
        let path = profile.path(file);
        let primary = fs::read(&path).unwrap();
        let backup = fs::read(path.with_extension("json.bak")).unwrap();
        let barrier = root.path().join("partial-backup-written");
        let mut child = Command::new(std::env::current_exe().unwrap())
            .args(["--exact", "profile::tests::interrupted_writer_child", "--ignored"])
            .env("MONTERREY_TEST_INTERRUPTED_PROFILE_DIR", root.path())
            .stdin(Stdio::null())
            .spawn()
            .unwrap();
        let deadline = Instant::now() + Duration::from_secs(8);
        while !barrier.exists() && Instant::now() < deadline {
            assert!(child.try_wait().unwrap().is_none(), "writer exited before staging the backup");
            std::thread::sleep(Duration::from_millis(10));
        }
        child.kill().unwrap();
        assert!(!child.wait().unwrap().success());
        assert!(barrier.exists(), "writer did not reach the partial backup write");

        let reopened = Profile::new(root.path().into());
        assert_eq!(reopened.load::<Value>(file)["seq"], 10);
        assert_eq!(fs::read(&path).unwrap(), primary);
        assert_eq!(fs::read(path.with_extension("json.bak")).unwrap(), backup);
        reopened.save(file, &json!({"seq": 12})).unwrap();
        assert_eq!(reopened.load::<Value>(file)["seq"], 12);
    }

    #[test]
    #[ignore = "child process for the interrupted profile write test"]
    #[cfg(unix)]
    fn interrupted_writer_child() {
        let Some(root) = std::env::var_os("MONTERREY_TEST_INTERRUPTED_PROFILE_DIR").map(PathBuf::from) else {
            return;
        };
        let dir = Directory::open(&root).unwrap();
        let current = root.join("state.json");
        let previous = fs::read(&current).unwrap();
        let next = br#"{"schemaVersion":1,"seq":11}"#;
        let _ = replace(&dir, &current, next, Some(&previous), |dir, bytes| {
            if bytes != previous.as_slice() {
                return stage(dir, bytes);
            }
            let mut partial = NamedTempFile::new_in(dir)?;
            partial.write_all(&bytes[..3])?;
            fs::write(dir.join("partial-backup-written"), b"ready")?;
            loop {
                std::thread::park();
            }
        });
    }

    #[test]
    fn a_full_disk_while_staging_either_generation_leaves_both_intact() {
        let root = tempfile::tempdir().unwrap();
        let dir = Directory::open(root.path()).unwrap();
        let current = root.path().join("state.json");
        let backup = current.with_extension("json.bak");
        let old = br#"{"seq":10,"schemaVersion":1}"#;
        let older = br#"{"seq":9,"schemaVersion":1}"#;
        let next = br#"{"seq":11,"schemaVersion":1}"#;
        fs::write(&current, old).unwrap();
        fs::write(&backup, older).unwrap();
        for failed in [old.as_slice(), next.as_slice()] {
            let error = replace(&dir, &current, next, Some(old), |dir, bytes| {
                if bytes == failed {
                    let mut partial = NamedTempFile::new_in(dir)?;
                    partial.write_all(&bytes[..3])?;
                    return Err(io::ErrorKind::StorageFull.into());
                }
                stage(dir, bytes)
            })
            .unwrap_err();
            assert_eq!(error.kind(), io::ErrorKind::StorageFull);
            assert_eq!(fs::read(&current).unwrap(), old);
            assert_eq!(fs::read(&backup).unwrap(), older);
            assert_eq!(fs::read_dir(root.path()).unwrap().count(), 2, "staged files did not leak");
        }
    }

    #[test]
    fn refuses_future_schema_and_an_unsupported_backup() {
        let root = tempfile::tempdir().unwrap();
        let profile = Profile::new(root.path().into());
        let file = ProfileFile::Reading;
        let path = profile.path(file);
        let future = br#"{"schemaVersion":100,"unknown":true}"#;
        fs::write(&path, future).unwrap();
        assert_eq!(profile.load::<Value>(file), Value::Null);
        assert_eq!(profile.status()["recovery"]["state.json"], json!({"kind":"newer", "version":100}));
        assert!(profile.save(file, &json!({"seq": 2})).is_err());
        assert!(profile.restore::<Value>(file).is_err());
        assert_eq!(fs::read(&path).unwrap(), future);

        fs::rename(&path, path.with_extension("json.bak")).unwrap();
        fs::write(&path, b"{").unwrap();
        let profile = Profile::new(root.path().into());
        assert_eq!(profile.load::<Value>(file), Value::Null);
        assert_eq!(profile.status()["recovery"]["state.json"]["backup"], false);
        assert!(profile.restore::<Value>(file).is_err());
        assert_eq!(fs::read(&path).unwrap(), b"{");
    }

    #[test]
    fn detects_a_future_version_written_after_startup() {
        let root = tempfile::tempdir().unwrap();
        let profile = Profile::new(root.path().into());
        let file = ProfileFile::Reading;
        profile.save(file, &json!({"seq": 2})).unwrap();
        let path = profile.path(file);
        fs::write(&path, br#"{"schemaVersion":100}"#).unwrap();
        assert!(profile.save(file, &json!({"seq": 3})).is_err());
        assert_eq!(profile.status()["recovery"]["state.json"]["kind"], "newer");
        assert!(!path.with_extension("json.bak").exists());
    }
}
