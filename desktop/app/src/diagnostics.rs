//! The local diagnostic log and on-disk running marker. Neither is used by sync.

use std::collections::BTreeSet;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use monterrey_core::util::now_ms;
use serde::Serialize;
use tempfile::NamedTempFile;

const MAX_BYTES: u64 = 128 * 1024;
const LOG_FILE: &str = "monterrey.log";
const MARKER: &str = "session.active";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Startup {
    Unclean,
    RendererStopped,
    GuardUnavailable,
}

pub struct Diagnostics {
    data: PathBuf,
    startup: Option<Startup>,
    // Content to compare before removing our marker. Never clear another app's
    // marker if two launches raced the single-instance handoff.
    marker: Mutex<String>,
    armed: bool,
    ready: AtomicBool,
    renderer_stopped: AtomicBool,
    recovering_windows: Mutex<BTreeSet<String>>,
    log_lock: Mutex<()>,
}

impl Diagnostics {
    pub fn begin(data: PathBuf) -> Arc<Self> {
        let marker_path = data.join(MARKER);
        let previous = previous_run(&marker_path);
        let marker = format!("running {} {}\n", std::process::id(), now_ms());
        let armed = write_marker(&marker_path, &marker).is_ok();
        let startup = match previous {
            Ok(reason @ Some(_)) => reason,
            Ok(None) if armed => None,
            _ => Some(Startup::GuardUnavailable),
        };
        let guard = Arc::new(Self {
            data,
            startup,
            marker: Mutex::new(marker),
            armed,
            ready: AtomicBool::new(false),
            renderer_stopped: AtomicBool::new(false),
            recovering_windows: Mutex::default(),
            log_lock: Mutex::default(),
        });
        guard.record(match startup {
            None => "startup",
            Some(Startup::Unclean) => "startup-after-unclean-exit",
            Some(Startup::RendererStopped) => "startup-after-renderer-stop",
            Some(Startup::GuardUnavailable) => "startup-guard-unavailable",
        });
        if !armed && startup != Some(Startup::GuardUnavailable) {
            guard.record("could-not-arm-startup-guard");
        }
        guard
    }

    pub fn notice(&self) -> Option<Startup> {
        if self.renderer_stopped.load(Ordering::Acquire) { Some(Startup::RendererStopped) } else { self.startup }
    }

    pub fn skip_launch_files(&self) -> bool {
        matches!(self.startup, Some(Startup::Unclean | Startup::RendererStopped))
    }

    pub fn defer_external_open(&self) -> bool {
        self.skip_launch_files() && !self.ready.load(Ordering::Acquire)
    }

    pub fn main_ready(&self) {
        self.ready.store(true, Ordering::Release);
    }

    /// Mark the run even if the native shell survives the renderer. Each
    /// affected window gets one automatic trip to the library, not a reload loop.
    pub fn renderer_failed(&self, label: &str) -> bool {
        if !self.renderer_stopped.swap(true, Ordering::AcqRel) {
            self.record("renderer-stopped");
            let mut marker = self.marker.lock().unwrap();
            let path = self.data.join(MARKER);
            // In a normal run the marker is ours. If it couldn't be created at
            // startup, retry only when no other instance owns one.
            if owns_marker(&path, &marker) || (!self.armed && !path.exists()) {
                let next = format!("renderer {}", marker.trim_start_matches("running "));
                if write_marker(&path, &next).is_ok() {
                    *marker = next;
                } else {
                    self.record("could-not-mark-renderer-stop");
                }
            }
        }
        self.recovering_windows.lock().unwrap().insert(label.to_string())
    }

    /// Called only for an orderly application exit, after session writes and
    /// the last sync flush. Never use Drop, which also runs during unwinding.
    pub fn clean_exit(&self, session_saved: bool) {
        let marker = self.marker.lock().unwrap();
        let path = self.data.join(MARKER);
        // If the safe session could not be saved, the previous snapshot may
        // still point at the crashed book. Leave the guard for the next run.
        if self.renderer_stopped.load(Ordering::Acquire) || (!session_saved && self.skip_launch_files()) {
            self.record("exit-kept-startup-guard");
        } else if self.armed && owns_marker(&path, &marker) {
            if fs::remove_file(&path).and_then(|()| sync_dir(&self.data)).is_err() {
                self.record("could-not-clear-startup-guard");
            } else {
                self.record("clean-exit");
            }
        }
    }

    pub fn install_panic_hook(self: &Arc<Self>) {
        let guard = Arc::downgrade(self);
        let previous = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            // Do not log the panic payload or backtrace. They may contain a
            // publication path, account information or user-entered text.
            if let Some(guard) = guard.upgrade() {
                guard.try_record(format_args!("rust-panic"));
            }
            previous(info);
        }));
    }

    pub fn record(&self, event: &'static str) {
        self.try_record(format_args!("{event}"));
    }

    pub fn response_error(&self, operation: &'static str, status: u16) {
        self.try_record(format_args!("{operation} HTTP {status}"));
    }

    fn try_record(&self, event: std::fmt::Arguments<'_>) {
        // Best effort. In particular the panic hook must never wait on a
        // writer that might be the thread currently panicking.
        let Ok(_lock) = self.log_lock.try_lock() else { return };
        let line = format!("{} {event}\n", now_ms());
        let _ = append_capped(&self.data, line.as_bytes());
    }
}

fn write_marker(path: &Path, marker: &str) -> io::Result<()> {
    let dir = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
    fs::create_dir_all(dir)?;
    let mut file = NamedTempFile::new_in(dir)?;
    file.write_all(marker.as_bytes())?;
    file.as_file().sync_all()?;
    file.persist(path).map_err(|e| e.error)?;
    sync_dir(dir)
}

fn previous_run(path: &Path) -> io::Result<Option<Startup>> {
    let mut bytes = [0; 9];
    match File::open(path) {
        Ok(mut file) => Ok(Some(match file.read_exact(&mut bytes) {
            Ok(()) if &bytes == b"renderer " => Startup::RendererStopped,
            Ok(()) => Startup::Unclean,
            Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => Startup::Unclean,
            Err(e) => return Err(e),
        })),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    }
}

fn owns_marker(path: &Path, marker: &str) -> bool {
    let mut bytes = Vec::new();
    File::open(path).and_then(|file| file.take(128).read_to_end(&mut bytes)).is_ok() && bytes == marker.as_bytes()
}

fn sync_dir(_dir: &Path) -> io::Result<()> {
    #[cfg(unix)]
    File::open(_dir)?.sync_all()?;
    Ok(())
}

fn append_capped(data: &Path, line: &[u8]) -> io::Result<()> {
    if line.len() as u64 > MAX_BYTES / 2 {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let path = data.join(LOG_FILE);
    // Create with private temporary-file permissions, also used for rotations.
    if !path.exists() {
        match NamedTempFile::new_in(data).and_then(|f| f.persist_noclobber(&path).map_err(|e| e.error)) {
            Ok(_) => {}
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e),
        }
    }
    let mut current = OpenOptions::new().read(true).append(true).open(&path)?;
    if current.metadata()?.len() <= MAX_BYTES - line.len() as u64 {
        return current.write_all(line);
    }
    // Keep recent complete lines, even if an old log was manually enlarged.
    let keep = current.metadata()?.len().min(MAX_BYTES / 2);
    current.seek(SeekFrom::End(-(keep as i64)))?;
    let mut tail = Vec::with_capacity(keep as usize);
    current.take(keep).read_to_end(&mut tail)?;
    let tail = tail.iter().position(|&b| b == b'\n').map_or(&[][..], |i| &tail[i + 1..]);
    let mut next = NamedTempFile::new_in(data)?;
    next.write_all(tail)?;
    next.write_all(line)?;
    next.persist(path).map_err(|e| e.error)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_exit_clears_marker_but_abandoned_runs_skip_launch_files() {
        let data = tempfile::tempdir().unwrap();
        Diagnostics::begin(data.path().into()).clean_exit(false);
        assert!(!data.path().join(MARKER).exists());

        let abandoned = Diagnostics::begin(data.path().into());
        assert_eq!(abandoned.notice(), None);
        drop(abandoned);
        let recovery = Diagnostics::begin(data.path().into());
        assert_eq!(recovery.notice(), Some(Startup::Unclean));
        assert!(recovery.skip_launch_files());
        assert!(recovery.defer_external_open());
        recovery.main_ready();
        assert!(!recovery.defer_external_open());
        recovery.clean_exit(true);
        assert_eq!(Diagnostics::begin(data.path().into()).notice(), None);
    }

    #[test]
    fn renderer_failure_preserves_marker_after_normal_quit() {
        let data = tempfile::tempdir().unwrap();
        let run = Diagnostics::begin(data.path().into());
        assert!(run.renderer_failed("main"));
        assert!(!run.renderer_failed("main"));
        assert!(run.renderer_failed("w2"));
        run.clean_exit(false);
        let next = Diagnostics::begin(data.path().into());
        assert_eq!(next.notice(), Some(Startup::RendererStopped));
        next.clean_exit(true);
        assert!(!data.path().join(MARKER).exists());
    }

    #[test]
    fn a_failed_safe_session_save_does_not_reenable_the_old_session() {
        let data = tempfile::tempdir().unwrap();
        Diagnostics::begin(data.path().into());
        let recovery = Diagnostics::begin(data.path().into());
        assert!(recovery.skip_launch_files());
        recovery.clean_exit(false);
        assert!(Diagnostics::begin(data.path().into()).skip_launch_files());
    }

    #[test]
    fn log_is_bounded_and_keeps_recent_complete_lines() {
        let data = tempfile::tempdir().unwrap();
        let path = data.path().join(LOG_FILE);
        fs::write(&path, format!("{}\na recent event\n", "x".repeat(MAX_BYTES as usize))).unwrap();
        append_capped(data.path(), b"last event\n").unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "a recent event\nlast event\n");
        for _ in 0..5_000 {
            append_capped(data.path(), b"another meaningful diagnostic event\n").unwrap();
        }
        assert!(fs::metadata(path).unwrap().len() <= MAX_BYTES);
    }
}
