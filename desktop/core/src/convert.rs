//! Turns files the reader doesn't open into EPUBs: Kindle and FB2 books with Calibre's
//! `ebook-convert`, when it is installed (backlog B11.4), and text, Markdown and web pages
//! by itself (B11.5). The server does the same (server/internal/convert). The original is
//! never changed; the EPUB is kept in the profile and made again if it goes missing.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime};

use crate::cbz::STOPPED;
use crate::textbook;

const NO_CALIBRE: &str = "Kindle and FB2 books need Calibre, which turns them into EPUBs. Install it from calibre-ebook.com and open the file again, or use an EPUB copy.";
const PROTECTED: &str = "The book is protected by DRM, so it can’t be opened here. Use a copy without DRM.";
const NOT_BOOK: &str = "This isn’t a readable Kindle or FB2 book. It may be damaged or another kind of file.";
/// How long Calibre has for one book.
const PATIENCE: Duration = Duration::from_secs(15 * 60);

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum Group {
    /// MOBI, AZW, AZW3, PRC and FB2, by Calibre.
    Kindle,
    /// TXT, Markdown and HTML.
    Text,
}

fn extension(path: &Path) -> String {
    path.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default()
}

/// The group a file's format is in, or None when it isn't converted.
pub(crate) fn group(path: &Path) -> Option<Group> {
    match extension(path).as_str() {
        "mobi" | "azw" | "azw3" | "prc" | "fb2" | "fbz" => Some(Group::Kindle),
        _ => textbook::kind_of(&path.file_name()?.to_string_lossy()).map(|_| Group::Text),
    }
}

/// Whether the same book is beside this Kindle or FB2 file in a format that is read
/// instead, as in a Calibre library.
pub(crate) fn has_better(path: &Path) -> bool {
    const ORDER: [&str; 7] = ["epub", "azw3", "azw", "mobi", "prc", "fb2", "fbz"];
    let ext = extension(path);
    ORDER
        .iter()
        .take_while(|e| **e != ext)
        .any(|e| path.with_extension(e).is_file() || path.with_extension(e.to_uppercase()).is_file())
}

pub(crate) struct Converter {
    dir: PathBuf,
    /// Calibre's `ebook-convert`; None looks for an installed one.
    program: Mutex<Option<PathBuf>>,
    making: Mutex<HashMap<PathBuf, Arc<Mutex<()>>>>,
    /// Books Calibre couldn't convert, so a rescan doesn't try each of them again.
    failed: Mutex<HashMap<String, String>>,
}

impl Converter {
    pub(crate) fn new(dir: PathBuf) -> Self {
        Self { dir, program: Mutex::default(), making: Mutex::default(), failed: Mutex::default() }
    }

    pub(crate) fn set_program(&self, program: Option<PathBuf>) {
        *self.program.lock().unwrap_or_else(|e| e.into_inner()) = program;
    }

    fn program(&self) -> Option<PathBuf> {
        if let Some(set) = self.program.lock().unwrap_or_else(|e| e.into_inner()).clone() {
            return set.is_file().then_some(set);
        }
        let name = if cfg!(windows) { "ebook-convert.exe" } else { "ebook-convert" };
        let mut places: Vec<PathBuf> =
            std::env::var_os("PATH").map(|p| std::env::split_paths(&p).collect()).unwrap_or_default();
        places
            .extend(["/opt/calibre", "/usr/local/bin", "/Applications/calibre.app/Contents/MacOS"].map(PathBuf::from));
        if let Some(files) = std::env::var_os("ProgramFiles") {
            places.push(Path::new(&files).join("Calibre2"));
        }
        // Only full paths: a folder's own "ebook-convert" is never run.
        places.into_iter().filter(|p| p.is_absolute()).map(|p| p.join(name)).find(|p| p.is_file())
    }

    /// The file to read a book from: its own, or the EPUB made of it, now if need be.
    pub(crate) fn readable(&self, path: &Path, fingerprint: &str) -> Result<PathBuf, String> {
        let Some(group) = group(path) else { return Ok(path.to_path_buf()) };
        let out = self.dir.join(match group {
            Group::Text => format!("{fingerprint}-t{}.epub", textbook::VERSION),
            Group::Kindle => format!("{fingerprint}-c.epub"),
        });
        if out.is_file() {
            return Ok(out);
        }
        let one = self.making.lock().unwrap_or_else(|e| e.into_inner()).entry(out.clone()).or_default().clone();
        let _making = one.lock().unwrap_or_else(|e| e.into_inner());
        if out.is_file() {
            return Ok(out);
        }
        fs::create_dir_all(&self.dir).map_err(|e| e.to_string())?;
        let tmp = tempfile::Builder::new().prefix(".making-").tempdir_in(&self.dir).map_err(|e| e.to_string())?;
        let made = tmp.path().join("book.epub");
        match group {
            Group::Text => text(path, fingerprint, &made)?,
            Group::Kindle => {
                check(path)?;
                let program = self.program().ok_or(NO_CALIBRE)?;
                if let Some(why) = self.failed.lock().unwrap_or_else(|e| e.into_inner()).get(fingerprint) {
                    return Err(why.clone());
                }
                if let Err(why) = calibre(&program, path, tmp.path(), &made) {
                    self.failed.lock().unwrap_or_else(|e| e.into_inner()).insert(fingerprint.to_owned(), why.clone());
                    return Err(why);
                }
            }
        }
        fs::rename(&made, &out).map_err(|e| e.to_string())?;
        Ok(out)
    }

    pub(crate) fn installed(&self) -> bool {
        self.program().is_some()
    }

    /// Has Calibre make `made` of a book, in the format its extension names (copies.rs).
    pub(crate) fn make(
        &self,
        path: &Path,
        made: &Path,
        tmp: &Path,
        options: &[String],
        stop: &AtomicBool,
    ) -> Result<(), String> {
        if group(path) == Some(Group::Kindle) {
            check(path)?;
        }
        let program = self.program().ok_or("This needs Calibre. Install it from calibre-ebook.com.")?;
        let options: Vec<&str> = options.iter().map(String::as_str).collect();
        match run(&program, path, tmp, made, &options, stop)? {
            (true, _) => Ok(()),
            (false, said) => Err(refusal(&said)),
        }
    }

    /// Removes the EPUBs of books no longer in the library, once they are a day old.
    pub(crate) fn sweep(&self, known: &HashSet<String>) {
        let Ok(entries) = fs::read_dir(&self.dir) else { return };
        for e in entries.flatten() {
            let old = e
                .metadata()
                .and_then(|m| m.modified())
                .is_ok_and(|t| SystemTime::now().duration_since(t).is_ok_and(|age| age > Duration::from_secs(86_400)));
            let name = e.file_name().to_string_lossy().into_owned();
            let fingerprint = name.split('-').next().unwrap_or_default();
            if !old || known.contains(fingerprint) {
                continue;
            }
            if name.starts_with(".making-") {
                let _ = fs::remove_dir_all(e.path());
            } else if name.ends_with(".epub") {
                let _ = fs::remove_file(e.path());
            }
        }
    }
}

fn text(path: &Path, fingerprint: &str, made: &Path) -> Result<(), String> {
    let name = path.file_name().ok_or("This file has no name.")?.to_string_lossy();
    let mut data = Vec::new();
    File::open(path)
        .and_then(|f| f.take(33 << 20).read_to_end(&mut data))
        .map_err(|e| format!("The file can’t be read: {e}"))?;
    // Pictures come from the file's own folder; a link out of it isn't followed.
    let folder = path.parent().and_then(|p| p.canonicalize().ok());
    let load = |name: &str| {
        let folder = folder.as_ref()?;
        let file = folder.join(name).canonicalize().ok()?;
        if !file.starts_with(folder) || !file.is_file() {
            return None;
        }
        let mut data = Vec::new();
        File::open(file).ok()?.take(33 << 20).read_to_end(&mut data).ok()?;
        Some(data)
    };
    let book = textbook::read(&name, &data, &load)?;
    let out = File::create(made).map_err(|e| e.to_string())?;
    book.write_epub(out, &format!("urn:cafe:text:{fingerprint}"))
}

fn calibre(program: &Path, path: &Path, tmp: &Path, made: &Path) -> Result<(), String> {
    let go = AtomicBool::new(false);
    let plain = "--no-default-epub-cover";
    let (mut done, mut said) = run(program, path, tmp, made, &[plain, "--epub-version=3"], &go)?;
    if !done && said.contains("upgrade_to_epub3") {
        // The last step fails for every book in Calibre 7.6 on Python 3.12, which is
        // what Ubuntu 24.04 has. An EPUB 2 reads as well.
        (done, said) = run(program, path, tmp, made, &[plain], &go)?;
    }
    if done { Ok(()) } else { Err(refusal(&said)) }
}

/// Why Calibre made nothing, from what it said.
fn refusal(said: &str) -> String {
    if said.contains("DRMError") {
        return PROTECTED.into();
    }
    let last = said.lines().rev().map(str::trim).find(|l| !l.is_empty()).unwrap_or("it gave no reason");
    format!("Calibre couldn’t convert the book: {last}")
}

/// Runs Calibre once: whether it made the book, and what it said.
fn run(
    program: &Path,
    path: &Path,
    tmp: &Path,
    made: &Path,
    options: &[&str],
    stop: &AtomicBool,
) -> Result<(bool, String), String> {
    let log = tmp.join("log");
    let said = File::create(&log).map_err(|e| e.to_string())?;
    let mut command = Command::new(program);
    command
        .arg(path) // absolute, so it can't be taken for an option
        .arg(made)
        .args(options)
        .current_dir(tmp)
        .env("CALIBRE_CONFIG_DIRECTORY", tmp.join("config"))
        .env("CALIBRE_TEMP_DIR", tmp)
        .stdin(Stdio::null())
        .stdout(said.try_clone().map_err(|e| e.to_string())?)
        .stderr(said);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x0800_0000); // no console window
    }
    let mut child = command.spawn().map_err(|e| format!("Calibre didn’t start: {e}"))?;
    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if started.elapsed() > PATIENCE => {
                let _ = child.kill();
                let _ = child.wait();
                return Err("Calibre took too long to convert the book.".into());
            }
            Ok(None) if stop.load(Ordering::Relaxed) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(STOPPED.into());
            }
            Ok(None) => std::thread::sleep(Duration::from_millis(50)),
            Err(e) => return Err(e.to_string()),
        }
    };
    let made = status.success() && fs::metadata(made).is_ok_and(|m| m.len() > 0);
    let said = fs::read(&log).map(|b| String::from_utf8_lossy(&b).into_owned()).unwrap_or_default();
    Ok((made, said))
}

/// Refuses a Kindle or FB2 file that can't be converted, without running anything.
pub(crate) fn check(path: &Path) -> Result<(), String> {
    let mut f = File::open(path).map_err(|e| format!("The file can’t be read: {e}"))?;
    let mut head = Vec::new();
    f.by_ref().take(1024).read_to_end(&mut head).map_err(|e| e.to_string())?;
    let ok = match extension(path).as_str() {
        "fb2" => head.contains(&b'<'),
        "fbz" => head.starts_with(b"PK"),
        _ => {
            // Kindle's newest format, and Topaz: only sold protected.
            if head.starts_with(b"\xeaDRMION\xee") || head.starts_with(b"TPZ") {
                return Err(PROTECTED.into());
            }
            // A Palm database: its first record says how the text is encrypted.
            let mut first = [0u8; 14];
            let readable = head.len() >= 86
                && matches!(&head[60..68], b"BOOKMOBI" | b"TEXtREAd")
                && f.seek(SeekFrom::Start(u32::from_be_bytes([head[78], head[79], head[80], head[81]]).into())).is_ok()
                && f.read_exact(&mut first).is_ok();
            if readable && first[12..] != [0, 0] {
                return Err(PROTECTED.into());
            }
            readable
        }
    };
    if ok { Ok(()) } else { Err(NOT_BOOK.into()) }
}
