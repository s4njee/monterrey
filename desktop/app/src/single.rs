//! One running app per data folder (D3, SD1.1.1): a second `monterrey book.epub`
//! hands its files to the running app, which opens them, and exits.
//!
//! Unix only, over a socket in the runtime folder named after the data folder
//! (so a test run with its own `XDG_DATA_HOME` is separate). On Windows the
//! Tauri single-instance plugin handles forwarding instead.

use std::path::PathBuf;

/// What the second start sends: the files (absolute paths) to open.
#[derive(serde::Serialize, serde::Deserialize)]
pub struct Message {
    pub paths: Vec<PathBuf>,
    /// `--add`: only add them, and say what came of it (cli.rs).
    #[serde(default)]
    pub add: bool,
}

#[cfg(unix)]
mod imp {
    use std::io::{BufRead, BufReader, Write};
    use std::os::unix::net::{UnixListener, UnixStream};
    use std::path::{Path, PathBuf};
    use std::time::Duration;

    use sha2::{Digest, Sha256};

    use super::Message;
    use crate::cli::Added;

    fn socket_path() -> PathBuf {
        let data = std::env::var_os("XDG_DATA_HOME")
            .map(PathBuf::from)
            .or_else(|| std::env::var_os("HOME").map(|h| Path::new(&h).join(".local/share")))
            .unwrap_or_default();
        let hash = Sha256::digest(data.to_string_lossy().as_bytes());
        let name: String = hash.iter().take(6).map(|b| format!("{b:02x}")).collect();
        let dir = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
        dir.join(format!("monterrey-{name}.sock"))
    }

    /// Hands `paths` to a running app. True if one took them.
    pub fn forward(paths: &[PathBuf]) -> bool {
        let Ok(mut stream) = UnixStream::connect(socket_path()) else { return false };
        let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
        let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
        let paths = paths.iter().map(|p| std::path::absolute(p).unwrap_or_else(|_| p.clone())).collect();
        let Ok(line) = serde_json::to_string(&Message { paths, add: false }) else { return false };
        if writeln!(stream, "{line}").is_err() {
            return false;
        }
        // Wait for the answer, so a stale socket isn't mistaken for a running app.
        let mut answer = String::new();
        BufReader::new(stream).read_line(&mut answer).is_ok_and(|n| n > 0)
    }

    /// Has a running app add `paths` without opening them. None when none is running.
    pub fn add(paths: &[PathBuf]) -> Option<Added> {
        let mut stream = UnixStream::connect(socket_path()).ok()?;
        let line = serde_json::to_string(&Message { paths: paths.to_vec(), add: true }).ok()?;
        writeln!(stream, "{line}").ok()?;
        // A large folder can take minutes to look through.
        let mut answer = String::new();
        BufReader::new(stream).read_line(&mut answer).ok().filter(|n| *n > 0)?;
        // A version from before `--add` opened them, and only says that it did.
        Some(serde_json::from_str(&answer).unwrap_or(Added { added: true, text: "Opened in Monterrey.\n".into() }))
    }

    /// Listens for later starts; `on_message` runs on a background thread, and `on_add` on
    /// one for each request, with its answer.
    pub fn listen(
        on_message: impl Fn(Message) + Send + 'static,
        on_add: impl Fn(Vec<PathBuf>) -> Added + Send + Sync + 'static,
    ) {
        let on_add = std::sync::Arc::new(on_add);
        let path = socket_path();
        let _ = std::fs::remove_file(&path); // a stale socket from a crash
        let Ok(listener) = UnixListener::bind(&path) else { return };
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let mut reader = BufReader::new(&stream);
                let mut line = String::new();
                if reader.read_line(&mut line).is_ok()
                    && let Ok(message) = serde_json::from_str::<Message>(&line)
                {
                    if message.add {
                        let on_add = on_add.clone();
                        std::thread::spawn(move || {
                            let mut answer = serde_json::to_vec(&on_add(message.paths)).unwrap_or_default();
                            answer.push(b'\n');
                            let _ = (&stream).write_all(&answer);
                        });
                        continue;
                    }
                    let _ = (&stream).write_all(b"ok\n");
                    on_message(message);
                }
            }
        });
    }
}

pub use imp::{add, forward, listen};
