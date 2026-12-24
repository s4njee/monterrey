//! Copies of books in a folder or on a device: as they are, comics as CBZ (B17.6), or
//! converted by Calibre with a preset, under names made from a pattern (B17.8). One job runs
//! at a time, in the background. Each copy is checked, no file is ever replaced, and the
//! library's own files are only read.

use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{ErrorKind, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use serde::Serialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use crate::api::{Core, Response};
use crate::cbz;
use crate::convert::{self, Converter, Group};
use crate::epub::Epub;
use crate::model::{Book, Kind};
use crate::util::{count_words, fingerprint};

/// The file that remembers the folder the reader last picked.
const FOLDER: &str = "copies-folder";
const MAX_BOOKS: usize = 5000;

/// How the copies are made. Comics and PDFs are never put through Calibre.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Preset {
    Same,
    /// Comics as CBZ; the rest as they are.
    Cbz,
    Epub,
    /// An EPUB with pictures made small, for an e-ink reader.
    SmallEpub,
    Azw3,
    Pdf,
}

impl Preset {
    fn read(name: &str) -> Option<Self> {
        Some(match name {
            "same" => Self::Same,
            "cbz" => Self::Cbz,
            "epub" => Self::Epub,
            "small-epub" => Self::SmallEpub,
            "azw3" => Self::Azw3,
            "pdf" => Self::Pdf,
            _ => return None,
        })
    }

    /// What a book's copy is: its extension, and how it's made.
    fn plan(self, book: &Book) -> (String, Work) {
        let ext = book.path.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
        if book.kind.is_comic() {
            // A folder of pictures, or one issue of an archive with several, is no file to copy.
            let no_file = book.kind == Kind::ImageFolder || !book.part.is_empty();
            return if no_file || (self == Self::Cbz && book.kind != Kind::Cbz) {
                ("cbz".into(), Work::Cbz)
            } else {
                (ext, Work::Copy)
            };
        }
        match self {
            Self::Epub if ext != "epub" && book.kind == Kind::Epub => ("epub".into(), Work::Readable),
            Self::SmallEpub if book.kind == Kind::Epub => ("epub".into(), Work::Calibre(self)),
            Self::Azw3 if book.kind == Kind::Epub && ext != "azw3" => ("azw3".into(), Work::Calibre(self)),
            Self::Pdf if book.kind == Kind::Epub => ("pdf".into(), Work::Calibre(self)),
            _ => (ext, Work::Copy),
        }
    }

    fn options(self) -> &'static [&'static str] {
        match self {
            Self::SmallEpub => &["--output-profile=generic_eink", "--no-default-epub-cover"],
            Self::Azw3 => &["--output-profile=kindle_pw3"],
            Self::Pdf => &["--paper-size=a5", "--pdf-page-numbers", "--pdf-default-font-size=12"],
            _ => &[],
        }
    }
}

#[derive(Clone, Copy)]
enum Work {
    Copy,
    Cbz,
    /// The EPUB the reader itself opens.
    Readable,
    Calibre(Preset),
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
enum Step {
    Waiting,
    Working,
    Saved,
    /// It was there already.
    There,
    Failed,
    Stopped,
}

#[derive(Clone, Serialize)]
struct Item {
    id: String,
    title: String,
    state: Step,
    /// Where it is, under the folder.
    #[serde(skip_serializing_if = "String::is_empty")]
    file: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    message: String,
}

#[derive(Serialize)]
struct Job {
    folder: PathBuf,
    items: Vec<Item>,
    running: bool,
}

#[derive(Default)]
pub(crate) struct Copies {
    job: Arc<Mutex<Option<Job>>>,
    stop: Mutex<Arc<AtomicBool>>,
}

fn locked<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|e| e.into_inner())
}

/// The path a pattern gives a book, without its extension. `/` starts a folder. A folder with
/// nothing in it, such as the series of a book in none, is left out.
fn named(pattern: &str, book: &Book) -> PathBuf {
    let number = book.series_index.map(|n| if n.fract() == 0.0 { format!("{n:03}") } else { format!("{n:05.1}") });
    let fields = [
        ("{title}", book.title.clone()),
        ("{author}", book.authors.first().cloned().unwrap_or_default()),
        ("{series}", book.series.clone()),
        ("{number}", number.unwrap_or_default()),
        ("{year}", book.year.map(|y| y.to_string()).unwrap_or_default()),
    ];
    let parts: Vec<&str> = pattern.split('/').collect();
    let mut out = PathBuf::new();
    for (i, part) in parts.iter().enumerate() {
        let mut text = part.to_string();
        let mut asked = false;
        let mut filled = false;
        // A title may hold another field's name, so each is put in where the pattern has it.
        let mut from = 0;
        while let Some((at, name, value)) = fields
            .iter()
            .filter_map(|(name, value)| Some((from + text[from..].find(name)?, *name, value)))
            .min_by_key(|(at, ..)| *at)
        {
            let value = value.replace(['/', '\\'], "-");
            text.replace_range(at..at + name.len(), &value);
            from = at + value.len();
            asked = true;
            filled |= !value.trim().is_empty();
        }
        let last = i + 1 == parts.len();
        let mut name = if asked && !filled { String::new() } else { tidy(&text) };
        if name.is_empty() && last {
            name = tidy(&book.title.replace(['/', '\\'], "-"));
            if name.is_empty() {
                name = "Book".into();
            }
        }
        if !name.is_empty() {
            out.push(name);
        }
    }
    out
}

/// A name every system can keep, without the marks an empty field leaves behind.
fn tidy(name: &str) -> String {
    let mut name: String =
        name.chars().map(|c| if c.is_control() || r#"\:*?"<>|"#.contains(c) { ' ' } else { c }).collect();
    for empty in ["()", "[]", "( )", "[ ]"] {
        name = name.replace(empty, " ");
    }
    let mut name = name.split_whitespace().collect::<Vec<_>>().join(" ");
    // FAT and most others allow 255 bytes or characters; the extension and a number come after.
    while name.len() > 180 {
        name.pop();
    }
    let name = name.trim_matches(|c: char| c.is_whitespace() || "-–—_,.#".contains(c));
    let device = name.split('.').next().unwrap_or_default().to_uppercase();
    let reserved = ["CON", "PRN", "AUX", "NUL"].contains(&device.as_str())
        || (device.len() == 4
            && (device.starts_with("COM") || device.starts_with("LPT"))
            && device.ends_with(|c: char| c.is_ascii_digit()));
    if reserved { format!("{name}_") } else { name.to_owned() }
}

/// `path` with a number, for the second and later files of a name.
fn numbered(folder: &Path, stem: &Path, ext: &str, n: usize) -> PathBuf {
    let mut name = stem.file_name().unwrap_or_default().to_os_string();
    if n > 1 {
        name.push(format!(" ({n})"));
    }
    if !ext.is_empty() {
        name.push(format!(".{ext}"));
    }
    folder.join(stem.with_file_name(name))
}

struct Worker {
    folder: PathBuf,
    /// Room for conversions, on this computer's own disk.
    scratch: PathBuf,
    converter: Arc<Converter>,
    stop: Arc<AtomicBool>,
}

impl Worker {
    /// Makes one copy: whether it was there already, the file, and anything to say about it.
    fn copy(
        &self,
        book: &Book,
        stem: &Path,
        preset: Preset,
        taken: &mut HashSet<PathBuf>,
        say: &dyn Fn(String),
    ) -> Result<(Step, PathBuf, String), String> {
        // Never made again when it's gone: it may be on a drive that isn't connected.
        if !self.folder.is_dir() {
            return Err("The folder isn’t there. Connect its drive and try again.".into());
        }
        if !book.path.exists() {
            return Err("The book’s own file is missing. Connect its drive or open it again.".into());
        }
        let (ext, work) = preset.plan(book);
        let mut n = 1;
        let target = loop {
            let target = numbered(&self.folder, stem, &ext, n);
            if taken.contains(&target) {
                n += 1;
                continue;
            }
            let Ok(there) = target.symlink_metadata() else { break target };
            let same = match work {
                Work::Copy => {
                    there.len() == book.size
                        && fingerprint(&target).ok().is_some_and(|f| fingerprint(&book.path).is_ok_and(|own| f == own))
                }
                // Made from the book, so only its name can be compared.
                _ => there.is_file() && there.len() > 0,
            };
            if same {
                taken.insert(target.clone());
                return Ok((Step::There, target, String::new()));
            }
            n += 1;
        };
        let scratch = tempfile::Builder::new().prefix("copy-").tempdir_in(&self.scratch).map_err(|e| e.to_string())?;
        let made = scratch.path().join(format!("book.{ext}"));
        let mut message = String::new();
        let source = match work {
            Work::Copy => book.path.clone(),
            Work::Cbz => {
                let pages = book.pages.len();
                let damaged = cbz::save(book, &made, &self.stop, |n| say(format!("Page {n} of {pages}")))?;
                if damaged > 0 {
                    message = format!("{damaged} of its pages are damaged in the original too.");
                }
                made
            }
            Work::Readable => {
                let made = self.converter.readable(&book.path, &book.fingerprint)?;
                check_epub(&made, None)?;
                made
            }
            Work::Calibre(preset) => {
                self.convert(book, preset, scratch.path(), &made)?;
                made
            }
        };
        fs::create_dir_all(target.parent().unwrap_or(&self.folder)).map_err(|e| e.to_string())?;
        self.put(&source, &target)?;
        taken.insert(target.clone());
        Ok((Step::Saved, target, message))
    }

    fn convert(&self, book: &Book, preset: Preset, scratch: &Path, made: &Path) -> Result<(), String> {
        // Text files are made into an EPUB here first, as for reading them.
        let source = match convert::group(&book.path) {
            Some(Group::Kindle) => book.path.clone(),
            _ => self.converter.readable(&book.path, &book.fingerprint)?,
        };
        let words = if source.extension().is_some_and(|e| e.eq_ignore_ascii_case("epub")) {
            Some(words(&Epub::open(&source)?)?) // which refuses one with DRM
        } else {
            None
        };
        let mut options: Vec<String> = preset.options().iter().map(|o| (*o).to_owned()).collect();
        // The copy says what the library shows, edits included.
        options.push(format!("--title={}", book.title));
        if !book.authors.is_empty() {
            options.push(format!("--authors={}", book.authors.join(" & ")));
        }
        if !book.series.is_empty() {
            options.push(format!("--series={}", book.series));
            options.extend(book.series_index.map(|n| format!("--series-index={n}")));
        }
        self.converter.make(&source, made, scratch, &options, &self.stop)?;
        match preset {
            Preset::SmallEpub => check_epub(made, words),
            Preset::Azw3 => convert::check(made).map_err(|_| "Calibre’s file didn’t pass its check.".into()),
            _ => check_pdf(made),
        }
    }

    /// Writes the copy beside its place first, so a cut connection leaves no half a book under
    /// its name, and reads it back.
    fn put(&self, source: &Path, target: &Path) -> Result<(), String> {
        let mut part = target.as_os_str().to_owned();
        part.push(".monterrey-part");
        let part = PathBuf::from(part);
        let result = self.write(source, &part).and_then(|()| {
            if fs::rename(&part, target).is_err() {
                // A phone or reader connected by MTP can't always rename.
                self.write(source, target).inspect_err(|_| drop(fs::remove_file(target)))?;
            }
            Ok(())
        });
        if part.exists() {
            let _ = fs::remove_file(&part);
        }
        result
    }

    fn write(&self, source: &Path, target: &Path) -> Result<(), String> {
        let failed = |e: std::io::Error| match e.kind() {
            ErrorKind::StorageFull => "There’s no room left in the folder.".to_owned(),
            _ => format!("The copy couldn’t be written: {e}"),
        };
        let mut from = File::open(source).map_err(|e| format!("The book can’t be read: {e}"))?;
        let mut to = File::options().write(true).create(true).truncate(true).open(target).map_err(failed)?;
        let mut buffer = vec![0; 256 << 10];
        let mut own = Sha256::new();
        loop {
            if self.stop.load(Ordering::Relaxed) {
                return Err(cbz::STOPPED.into());
            }
            let n = from.read(&mut buffer).map_err(|e| format!("The book can’t be read: {e}"))?;
            if n == 0 {
                break;
            }
            own.update(&buffer[..n]);
            to.write_all(&buffer[..n]).map_err(failed)?;
        }
        // On a drive that is about to be pulled out.
        match to.sync_all() {
            Err(e) if !matches!(e.kind(), ErrorKind::Unsupported | ErrorKind::InvalidInput) => return Err(failed(e)),
            _ => {}
        }
        drop(to);
        let mut back = Sha256::new();
        std::io::copy(&mut File::open(target).map_err(failed)?, &mut back).map_err(failed)?;
        if own.finalize() == back.finalize() {
            Ok(())
        } else {
            Err("The copy didn’t pass its check: it isn’t the same as the book.".into())
        }
    }
}

fn words(epub: &Epub) -> Result<usize, String> {
    epub.documents()?.try_fold(0, |n, document| Ok(n + count_words(&document?.1)))
}

/// Opens the EPUB as the reader would. With `before`, most of the words have to be there.
fn check_epub(path: &Path, before: Option<usize>) -> Result<(), String> {
    let now = Epub::open(path)
        .and_then(|epub| words(&epub))
        .map_err(|e| format!("The new file didn’t pass its check: {e}"))?;
    if before.is_some_and(|before| now * 10 < before * 9) {
        return Err("The new file didn’t pass its check: some of the text is missing.".into());
    }
    Ok(())
}

fn check_pdf(path: &Path) -> Result<(), String> {
    let data = fs::read(path).map_err(|e| e.to_string())?;
    let end = &data[data.len().saturating_sub(1024)..];
    let whole = data.starts_with(b"%PDF-") && end.windows(5).any(|w| w == b"%%EOF");
    if whole { Ok(()) } else { Err("Calibre’s file didn’t pass its check.".into()) }
}

impl Core {
    fn copies_folder(&self) -> Option<PathBuf> {
        fs::read_to_string(self.store.data_dir().join(FOLDER)).ok().filter(|p| !p.is_empty()).map(PathBuf::from)
    }

    /// Only the shell sets it, to a folder the reader picked.
    pub fn set_copies_folder(&self, folder: &str) -> Result<(), String> {
        fs::write(self.store.data_dir().join(FOLDER), folder).map_err(|e| e.to_string())
    }

    pub fn copies_state(&self) -> Response {
        Response::json(&json!({
            "folder": self.copies_folder(),
            "calibre": self.store.converter.installed(),
            "job": *locked(&self.copies.job),
        }))
        .no_store()
    }

    fn copy_request(&self, body: &Value) -> Result<(Vec<Book>, String, Preset), Response> {
        let bad = |message| Response::error(400, message);
        let ids: Vec<&str> = body["books"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
        if ids.is_empty() || ids.len() > MAX_BOOKS {
            return Err(bad("Choose between 1 and 5,000 books."));
        }
        let pattern = body["pattern"].as_str().unwrap_or_default().trim();
        if pattern.is_empty() || pattern.len() > 300 {
            return Err(bad("Choose how the files are named."));
        }
        let preset = body["preset"].as_str().and_then(Preset::read).ok_or_else(|| bad("Choose what to save."))?;
        let books: Vec<Book> = ids.iter().filter_map(|id| self.book(id)).collect();
        if books.is_empty() {
            return Err(Response::error(404, "These books are no longer in the library."));
        }
        Ok((books, pattern.into(), preset))
    }

    /// The names the first few copies would have.
    pub(crate) fn preview_copies(&self, body: &Value) -> Response {
        match self.copy_request(body) {
            Err(error) => error,
            Ok((books, pattern, preset)) => {
                let names: Vec<PathBuf> = books
                    .iter()
                    .take(3)
                    .map(|b| numbered(Path::new(""), &named(&pattern, b), &preset.plan(b).0, 1))
                    .collect();
                let calibre = books.iter().any(|b| matches!(preset.plan(b).1, Work::Calibre(_)));
                Response::json(&json!({"names": names, "needsCalibre": calibre && !self.store.converter.installed()}))
                    .no_store()
            }
        }
    }

    pub(crate) fn stop_copies(&self) -> Response {
        locked(&self.copies.stop).store(true, Ordering::Relaxed);
        self.copies_state()
    }

    pub(crate) fn start_copies(&self, body: &Value) -> Response {
        let (books, pattern, preset) = match self.copy_request(body) {
            Ok(request) => request,
            Err(error) => return error,
        };
        let Some(folder) = self.copies_folder() else { return Response::error(400, "Choose a folder first.") };
        if !folder.is_dir() {
            return Response::error(409, "The folder isn’t there. Connect its drive, or choose another.");
        }
        let mut job = locked(&self.copies.job);
        if job.as_ref().is_some_and(|job| job.running) {
            return Response::error(409, "Other copies are still being made.");
        }
        let scratch = self.store.cache_dir().join("copying");
        // What a job that was cut short left behind.
        let _ = fs::remove_dir_all(&scratch);
        if let Err(e) = fs::create_dir_all(&scratch) {
            return Response::error(507, &e.to_string());
        }
        let items = books
            .iter()
            .map(|b| Item {
                id: b.id.clone(),
                title: b.title.clone(),
                state: Step::Waiting,
                file: String::new(),
                message: String::new(),
            })
            .collect();
        *job = Some(Job { folder: folder.clone(), items, running: true });
        drop(job);
        let stop = Arc::new(AtomicBool::new(false));
        *locked(&self.copies.stop) = stop.clone();
        let worker = Worker { folder, scratch, converter: self.store.converter.clone(), stop };
        let job = self.copies.job.clone();
        std::thread::spawn(move || {
            let set = |i: usize, change: &dyn Fn(&mut Item)| {
                if let Some(job) = locked(&job).as_mut() {
                    change(&mut job.items[i]);
                }
            };
            let mut taken = HashSet::new();
            for (i, book) in books.iter().enumerate() {
                if worker.stop.load(Ordering::Relaxed) {
                    set(i, &|item| item.state = Step::Stopped);
                    continue;
                }
                set(i, &|item| item.state = Step::Working);
                let result = if book.remote {
                    Err("It’s only on your server. Download it first.".into())
                } else {
                    let say = |text: String| set(i, &|item| item.message.clone_from(&text));
                    worker.copy(book, &named(&pattern, book), preset, &mut taken, &say)
                };
                set(i, &|item| match &result {
                    Ok((state, file, message)) => {
                        item.state = *state;
                        item.file = file.strip_prefix(&worker.folder).unwrap_or(file).display().to_string();
                        item.message.clone_from(message);
                    }
                    Err(message) => {
                        item.state = if message == cbz::STOPPED { Step::Stopped } else { Step::Failed };
                        item.message.clone_from(message);
                    }
                });
            }
            if let Some(job) = locked(&job).as_mut() {
                job.running = false;
            }
        });
        self.copies_state()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn book(title: &str, author: &str, series: &str, number: Option<f64>) -> Book {
        serde_json::from_value(json!({
            "id": "a", "path": "/books/a.epub", "kind": "epub", "fingerprint": "", "size": 1, "mtime": 0,
            "addedAt": 0, "updatedAt": 0, "title": title, "authors": if author.is_empty() { vec![] } else { vec![author] },
            "readingDirection": "", "description": "", "language": "", "publisher": "", "identifiers": [], "pageCount": 1, "toc": [], "spine": [], "pages": [], "hasCover": false, "series": series, "seriesIndex": number, "year": 1999,
        }))
        .unwrap()
    }

    #[test]
    fn names_follow_the_pattern_and_suit_every_system() {
        let name = |pattern: &str, book: &Book| named(pattern, book).to_string_lossy().replace('\\', "/");
        let sea = book("The Sea", "Ann Keeper", "Tides", Some(2.0));
        assert_eq!(name("{author}/{title}", &sea), "Ann Keeper/The Sea");
        assert_eq!(name("{series}/{series} {number} - {title} ({year})", &sea), "Tides/Tides 002 - The Sea (1999)");
        let alone = book("What? A/B: \"C\"", "", "", None);
        assert_eq!(name("{author}/{series}/{number} - {title}", &alone), "What A-B C");
        assert_eq!(name("{title} [{series}]", &alone), "What A-B C");
        assert_eq!(name("{series}/{series} {number}", &alone), "What A-B C");
        assert_eq!(name("{series} {number}", &book("x", "", "S", Some(2.5))), "S 002.5");
        // Nothing gets out of the folder, or takes a name Windows keeps.
        assert_eq!(name("../{title}", &book("..", "", "", None)), "Book");
        assert_eq!(name("/etc/{title}", &sea), "etc/The Sea");
        assert_eq!(name("{title}", &book("con", "", "", None)), "con_");
        assert_eq!(name("{title}", &book("{author} {title}", "Z", "", None)), "{author} {title}");
        assert!(name("{title}", &book(&"夜".repeat(300), "", "", None)).len() <= 180);
    }
}
