//! The desktop's own dictionaries (backlog B4.6): StarDict files the reader
//! adds, kept as small SQLite files, the same the server makes and the app
//! downloads. The rules for finding a word are shared: design/lookup.json.
use std::fs::{self, File};
use std::io::{self, BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use regex::Regex;
use rusqlite::{Connection, OpenFlags, params};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::util::unescape_html;

const NOT_STARDICT: &str = "This isn’t a StarDict dictionary. Choose the .zip, .tar.gz, .tar.bz2 or .tar.xz it came in, or its .ifo file with its .idx and .dict files beside it.";
const TOO_LARGE: &str = "This dictionary is larger than 1 GB unpacked.";
const INSTALLED: &str = "This dictionary was added already.";
const NOT_SAVED: &str = "Could not save this dictionary. Check the free disk space.";
const MAX_UNPACKED: u64 = 1 << 30;
const MAX_ENTRY: u64 = 4 << 20;
const MAX_ENTRY_CHARS: usize = 32_000;
/// How many of a word's entries a look-up returns from each dictionary.
const MAX_ENTRIES: u32 = 8;

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Info {
    pub id: String,
    pub name: String,
    pub entries: u64,
    pub size: u64,
    pub created_at: u64,
}

#[derive(Debug, Serialize)]
pub struct Entry {
    pub word: String,
    pub text: String,
}

#[derive(Debug, Serialize)]
pub struct Found {
    pub dictionary: String,
    pub entries: Vec<Entry>,
}

/// How a word is filed: lower case, straight apostrophes, single spaces.
pub fn key(word: &str) -> String {
    let word = word.to_lowercase().replace(['’', '‘'], "'");
    word.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// The keys to look a selected word up by, best first: the word, then the ones
/// it may be an English ending of.
pub fn forms(term: &str) -> Vec<String> {
    static ENGLISH: LazyLock<Regex> = LazyLock::new(|| Regex::new("^[a-z]+('s|')?$").unwrap());
    static SHORT: LazyLock<Regex> = LazyLock::new(|| Regex::new("[^aeiou][aeiou][^aeiou]$").unwrap());
    let key = key(term);
    let mut forms = vec![key.clone()];
    if !ENGLISH.is_match(&key) {
        return forms;
    }
    let mut add = |form: String| {
        if form.len() >= 2 && !forms.contains(&form) {
            forms.push(form);
        }
    };
    // The letters are all a to z from here, so a byte is a letter.
    let single = |stem: &str| {
        let b = stem.as_bytes();
        let n = b.len();
        (n > 2 && b[n - 1] == b[n - 2] && !b"aeiou".contains(&b[n - 1])).then(|| stem[..n - 1].to_owned())
    };
    let w = key.strip_suffix("'s").or_else(|| key.strip_suffix('\'')).unwrap_or(&key);
    add(w.into());
    let n = w.len();
    if w.ends_with('s') && !w.ends_with("ss") && n > 3 {
        if w.ends_with("ies") && n > 4 {
            add(format!("{}y", &w[..n - 3]));
        }
        add(w[..n - 1].into());
        if w.ends_with("es") {
            add(w[..n - 2].into());
        }
    } else if w.ends_with("ed") && n > 3 {
        if w.ends_with("ied") && n > 4 {
            add(format!("{}y", &w[..n - 3]));
        }
        add(w[..n - 1].into());
        add(w[..n - 2].into());
        single(&w[..n - 2]).into_iter().for_each(&mut add);
    } else if w.ends_with("ing") && n > 4 {
        let stem = &w[..n - 3];
        let mut both = [stem.to_owned(), format!("{stem}e")];
        if SHORT.is_match(stem) {
            both.reverse();
        }
        both.into_iter().for_each(&mut add);
        single(stem).into_iter().for_each(&mut add);
    }
    forms
}

fn valid_id(id: &str) -> bool {
    id.len() == 16 && id.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// The folder of installed dictionaries: `<id>.sqlite` holds one, `<id>.json`
/// describes it.
pub struct Dictionaries {
    dir: PathBuf,
    adding: Mutex<()>,
}

impl Dictionaries {
    pub fn new(root: &Path) -> Self {
        Self { dir: root.join("dictionaries"), adding: Mutex::new(()) }
    }

    fn file(&self, id: &str, ext: &str) -> PathBuf {
        self.dir.join(format!("{id}.{ext}"))
    }

    /// The installed dictionaries, by name.
    pub fn list(&self) -> Vec<Info> {
        let mut list: Vec<Info> = fs::read_dir(&self.dir)
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|entry| {
                let name = entry.file_name().into_string().ok()?;
                let id = name.strip_suffix(".json").filter(|id| valid_id(id))?;
                let info: Info = serde_json::from_slice(&fs::read(entry.path()).ok()?).ok()?;
                (info.id == id && self.file(id, "sqlite").is_file()).then_some(info)
            })
            .collect();
        list.sort_by_cached_key(|info| (info.name.to_lowercase(), info.id.clone()));
        list
    }

    /// Installs a StarDict archive, or the `.ifo` of an unpacked one.
    pub fn add(&self, path: &Path) -> Result<Info, String> {
        let _one = self.adding.lock().unwrap_or_else(|error| error.into_inner());
        fs::create_dir_all(&self.dir).map_err(|_| NOT_SAVED)?;
        let work = tempfile::Builder::new().prefix(".adding-").tempdir_in(&self.dir).map_err(|_| NOT_SAVED)?;
        let loose = path.extension().is_some_and(|ext| ext.eq_ignore_ascii_case("ifo"));
        let id = if loose { hash(&loose_parts(path)?)? } else { hash(&[path.to_owned()])? };
        if self.file(&id, "json").is_file() && self.file(&id, "sqlite").is_file() {
            return Err(INSTALLED.into());
        }
        let source = if loose { unpack_loose(path, work.path())? } else { unpack(path, work.path())? };
        let meta = read_info(source.ifo.as_ref().ok_or(NOT_STARDICT)?)?;
        let fallback = path.file_stem().map(|name| name.to_string_lossy().into_owned()).unwrap_or_default();
        let name = [meta.get("bookname").map(String::as_str), Some(fallback.trim_end_matches(".tar"))]
            .into_iter()
            .flatten()
            .map(book_name)
            .find(|name| !name.is_empty())
            .unwrap_or_else(|| "Dictionary".into());
        let built = work.path().join("built.sqlite");
        let entries = build(&source, &meta, &built)?;
        if entries == 0 {
            return Err(NOT_STARDICT.into());
        }
        let info = Info {
            size: built.metadata().map_err(|_| NOT_SAVED)?.len(),
            created_at: SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |t| t.as_secs()),
            id,
            name,
            entries,
        };
        let described = work.path().join("info.json");
        fs::write(&described, serde_json::to_vec(&info).map_err(|_| NOT_SAVED)?).map_err(|_| NOT_SAVED)?;
        // The description goes last: without it the dictionary isn't listed.
        fs::rename(built, self.file(&info.id, "sqlite")).map_err(|_| NOT_SAVED)?;
        fs::rename(described, self.file(&info.id, "json")).map_err(|_| NOT_SAVED)?;
        Ok(info)
    }

    /// Deletes a dictionary; whether there was one.
    pub fn remove(&self, id: &str) -> io::Result<bool> {
        if !valid_id(id) || !self.file(id, "json").is_file() {
            return Ok(false);
        }
        fs::remove_file(self.file(id, "json"))?;
        fs::remove_file(self.file(id, "sqlite"))?;
        Ok(true)
    }

    /// What each dictionary says about a word; those without it are left out.
    pub fn lookup(&self, term: &str) -> Vec<Found> {
        let forms = forms(term);
        // Opened for each look-up: it takes well under a millisecond, and
        // Windows can't delete a file that is open.
        self.list()
            .into_iter()
            .filter_map(|info| {
                let db = Connection::open_with_flags(self.file(&info.id, "sqlite"), OpenFlags::SQLITE_OPEN_READ_ONLY)
                    .ok()?;
                let entries = forms.iter().find_map(|form| find(&db, form).ok().filter(|found| !found.is_empty()))?;
                Some(Found { dictionary: info.name, entries })
            })
            .collect()
    }
}

fn find(db: &Connection, key: &str) -> rusqlite::Result<Vec<Entry>> {
    db.prepare(
        "SELECT e.word, e.body FROM keys k JOIN entries e ON e.id = k.entry WHERE k.key = ?1 ORDER BY k.entry LIMIT ?2",
    )?
    .query_map(params![key, MAX_ENTRIES], |row| Ok(Entry { word: row.get(0)?, text: row.get(1)? }))?
    .collect()
}

fn hash(files: &[PathBuf]) -> Result<String, String> {
    let mut hash = Sha256::new();
    for file in files {
        let mut file = File::open(file).map_err(|_| "Could not open that file.")?;
        io::copy(&mut file, &mut hash).map_err(|_| "Could not read that file.")?;
    }
    Ok(format!("{:x}", hash.finalize())[..16].to_owned())
}

#[derive(Clone, Copy, PartialEq)]
enum Part {
    Ifo,
    Idx,
    Dict,
    Syn,
}

/// A dictionary's files, uncompressed.
#[derive(Default)]
struct Source {
    ifo: Option<PathBuf>,
    idx: Option<PathBuf>,
    dict: Option<PathBuf>,
    syn: Option<PathBuf>,
    unpacked: u64,
}

/// Which of a dictionary's files a name is, and whether it's gzipped.
fn part_of(name: &str) -> Option<(Part, bool)> {
    let name = name.rsplit(['/', '\\']).next()?.to_lowercase();
    if name.starts_with("._") {
        return None; // macOS's extra files in archives
    }
    [
        (".ifo", Part::Ifo, false),
        (".idx", Part::Idx, false),
        (".idx.gz", Part::Idx, true),
        (".dict", Part::Dict, false),
        (".dict.dz", Part::Dict, true),
        (".dict.gz", Part::Dict, true),
        (".syn", Part::Syn, false),
        (".syn.dz", Part::Syn, true),
        (".syn.gz", Part::Syn, true),
    ]
    .into_iter()
    .find_map(|(end, part, zipped)| name.ends_with(end).then_some((part, zipped)))
}

impl Source {
    /// Copies one of an archive's files into `dir`, if it's one of ours and
    /// the first of its kind.
    fn keep(&mut self, name: &str, reader: impl Read, dir: &Path) -> Result<(), String> {
        let Some((part, zipped)) = part_of(name) else { return Ok(()) };
        let (slot, file) = match part {
            Part::Ifo => (&mut self.ifo, "ifo"),
            Part::Idx => (&mut self.idx, "idx"),
            Part::Dict => (&mut self.dict, "dict"),
            Part::Syn => (&mut self.syn, "syn"),
        };
        if slot.is_some() {
            return Ok(());
        }
        let path = dir.join(file);
        let mut out = File::create(&path).map_err(|_| NOT_SAVED)?;
        let mut reader: Box<dyn Read + '_> =
            if zipped { Box::new(flate2::read::MultiGzDecoder::new(reader)) } else { Box::new(reader) };
        let mut buffer = vec![0; 64 << 10];
        loop {
            let n = match reader.read(&mut buffer) {
                Ok(0) => break,
                Ok(n) => n,
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                Err(_) => return Err(NOT_STARDICT.into()),
            };
            self.unpacked += n as u64;
            if self.unpacked > MAX_UNPACKED {
                return Err(TOO_LARGE.into());
            }
            out.write_all(&buffer[..n]).map_err(|_| NOT_SAVED)?;
        }
        *slot = Some(path);
        Ok(())
    }

    fn whole(self) -> Result<Self, String> {
        if self.ifo.is_some() && self.idx.is_some() && self.dict.is_some() {
            Ok(self)
        } else {
            Err(NOT_STARDICT.into())
        }
    }
}

/// The files beside an `.ifo` that share its name.
fn loose_parts(ifo: &Path) -> Result<Vec<PathBuf>, String> {
    let stem = ifo.file_stem().and_then(|name| name.to_str()).ok_or(NOT_STARDICT)?.to_lowercase();
    let mut parts: Vec<PathBuf> = fs::read_dir(ifo.parent().ok_or(NOT_STARDICT)?)
        .map_err(|_| "Could not read that folder.")?
        .flatten()
        .filter(|entry| {
            entry.file_name().to_str().is_some_and(|name| {
                part_of(name).is_some()
                    && name
                        .to_lowercase()
                        .strip_prefix(&stem)
                        .is_some_and(|rest| rest.starts_with('.') && rest.matches('.').count() <= 2)
            })
        })
        .map(|entry| entry.path())
        .collect();
    parts.sort();
    Ok(parts)
}

fn unpack_loose(ifo: &Path, dir: &Path) -> Result<Source, String> {
    let mut source = Source::default();
    for path in loose_parts(ifo)? {
        let file = File::open(&path).map_err(|_| "Could not open that file.")?;
        source.keep(&path.to_string_lossy(), BufReader::new(file), dir)?;
    }
    source.whole()
}

fn unpack(archive: &Path, dir: &Path) -> Result<Source, String> {
    let mut source = Source::default();
    let mut file = File::open(archive).map_err(|_| "Could not open that file.")?;
    let mut head = Vec::new();
    (&file).take(6).read_to_end(&mut head).map_err(|_| "Could not read that file.")?;
    file.seek(SeekFrom::Start(0)).map_err(|_| "Could not read that file.")?;
    let file = BufReader::with_capacity(64 << 10, file);
    if head.starts_with(b"PK\x03\x04") {
        let mut zip = zip::ZipArchive::new(file).map_err(|_| NOT_STARDICT)?;
        for i in 0..zip.len() {
            if !zip.name_for_index(i).is_some_and(|name| name.is_ok_and(|name| part_of(&name).is_some())) {
                continue;
            }
            let entry = zip.by_index(i).map_err(|_| NOT_STARDICT)?;
            let name = entry.name().map_err(|_| NOT_STARDICT)?.into_owned();
            source.keep(&name, entry, dir)?;
        }
        return source.whole();
    }
    let tarred: Box<dyn Read> = if head.starts_with(&[0x1f, 0x8b]) {
        Box::new(flate2::bufread::MultiGzDecoder::new(file))
    } else if head.starts_with(b"BZh") {
        Box::new(bzip2::bufread::MultiBzDecoder::new(file))
    } else if head.starts_with(b"\xfd7zXZ\x00") {
        Box::new(lzma_rust2::XzReader::new(file, true))
    } else {
        Box::new(file)
    };
    // Skipped files (sounds, pictures) are unpacked too: bound them all.
    let mut tar = tar::Archive::new(tarred.take(2 * MAX_UNPACKED));
    for entry in tar.entries().map_err(|_| NOT_STARDICT)? {
        let entry = entry.map_err(|_| NOT_STARDICT)?;
        if entry.header().entry_type().is_file() {
            let name = String::from_utf8_lossy(&entry.path_bytes()).into_owned();
            source.keep(&name, entry, dir)?;
        }
    }
    source.whole()
}

type Meta = std::collections::HashMap<String, String>;

/// An `.ifo`: "key=value" lines after a first line naming the format.
fn read_info(file: &Path) -> Result<Meta, String> {
    let mut data = Vec::new();
    File::open(file).and_then(|f| f.take(1 << 20).read_to_end(&mut data)).map_err(|_| NOT_STARDICT)?;
    let text = String::from_utf8_lossy(&data);
    let text = text.trim_start_matches('\u{feff}');
    if !text.starts_with("StarDict's dict ifo file") {
        return Err(NOT_STARDICT.into());
    }
    Ok(text
        .lines()
        .filter_map(|line| line.split_once('='))
        .map(|(key, value)| (key.trim().to_owned(), value.trim().to_owned()))
        .collect())
}

fn book_name(name: impl AsRef<str>) -> String {
    let name = unescape_html(name.as_ref());
    let name = name.split_whitespace().collect::<Vec<_>>().join(" ");
    name.chars().take(80).collect::<String>().trim().to_owned()
}

/// Reads the words of an `.idx` or `.syn`: text, a zero, then `tail` bytes.
fn each_word(file: &Path, tail: usize, mut each: impl FnMut(&str, &[u8]) -> Result<(), String>) -> Result<(), String> {
    let mut reader = BufReader::with_capacity(256 << 10, File::open(file).map_err(|_| NOT_STARDICT)?);
    let mut word = Vec::new();
    let mut rest = vec![0; tail];
    loop {
        word.clear();
        reader.by_ref().take(256 << 10).read_until(0, &mut word).map_err(|_| NOT_STARDICT)?;
        if word.is_empty() {
            return Ok(());
        }
        if word.pop() != Some(0) || reader.read_exact(&mut rest).is_err() {
            return Err(NOT_STARDICT.into());
        }
        each(String::from_utf8_lossy(&word).trim(), &rest)?;
    }
}

/// Writes the installed form: entries, and the keys that find them.
fn build(source: &Source, meta: &Meta, file: &Path) -> Result<u64, String> {
    let offset_size = match meta.get("idxoffsetbits").map(String::as_str) {
        Some("64") => 8,
        None | Some("" | "32") => 4,
        _ => return Err(NOT_STARDICT.into()),
    };
    let types = meta.get("sametypesequence").map(String::as_str).unwrap_or_default();
    let mut dict = File::open(source.dict.as_ref().ok_or(NOT_STARDICT)?).map_err(|_| NOT_STARDICT)?;
    let size = dict.metadata().map_err(|_| NOT_STARDICT)?.len();
    let mut db = Connection::open(file).map_err(|_| NOT_SAVED)?;
    db.execute_batch(
        "PRAGMA journal_mode = OFF;
         PRAGMA synchronous = OFF;
         CREATE TABLE entries (id INTEGER PRIMARY KEY, word TEXT NOT NULL, body TEXT NOT NULL);
         CREATE TABLE keys (key TEXT NOT NULL, entry INTEGER NOT NULL, PRIMARY KEY (key, entry)) WITHOUT ROWID;
         PRAGMA user_version = 1;",
    )
    .map_err(|_| NOT_SAVED)?;
    let tx = db.transaction().map_err(|_| NOT_SAVED)?;
    let mut count = 0;
    {
        let mut entry =
            tx.prepare("INSERT INTO entries (id, word, body) VALUES (?1, ?2, ?3)").map_err(|_| NOT_SAVED)?;
        let mut file_key = tx
            .prepare(
                "INSERT OR IGNORE INTO keys (key, entry) SELECT ?1, ?2 WHERE EXISTS (SELECT 1 FROM entries WHERE id = ?2)",
            )
            .map_err(|_| NOT_SAVED)?;
        let mut at: i64 = -1;
        let mut data = Vec::new();
        each_word(source.idx.as_ref().ok_or(NOT_STARDICT)?, offset_size + 4, |word, tail| {
            at += 1; // every word counts: other spellings refer to it by number
            let number = |bytes: &[u8]| bytes.iter().fold(0u64, |n, &b| n << 8 | u64::from(b));
            let (offset, length) = (number(&tail[..offset_size]), number(&tail[offset_size..]));
            if offset > size || length > size - offset {
                return Err(NOT_STARDICT.into());
            }
            data.clear();
            dict.seek(SeekFrom::Start(offset)).map_err(|_| NOT_STARDICT)?;
            (&dict).take(length.min(MAX_ENTRY)).read_to_end(&mut data).map_err(|_| NOT_STARDICT)?;
            let body = entry_text(&data, types);
            if word.is_empty() || body.is_empty() {
                return Ok(());
            }
            count += 1;
            entry.execute(params![at, word, body]).map_err(|_| NOT_SAVED)?;
            file_key.execute(params![key(word), at]).map_err(|_| NOT_SAVED)?;
            Ok(())
        })?;
        if let Some(syn) = &source.syn {
            each_word(syn, 4, |word, tail| {
                if !word.is_empty() {
                    let of = tail.iter().fold(0i64, |n, &b| n << 8 | i64::from(b));
                    file_key.execute(params![key(word), of]).map_err(|_| NOT_SAVED)?;
                }
                Ok(())
            })?;
        }
    }
    tx.commit().map_err(|_| NOT_SAVED)?;
    db.close().map_err(|_| NOT_SAVED)?;
    Ok(count)
}

/// An entry's data as plain text. `types` is the dictionary's
/// sametypesequence; without one, each piece of the data starts with its type.
fn entry_text(mut data: &[u8], types: &str) -> String {
    let mut parts: Vec<String> = Vec::new();
    let mut take = |data: &mut &[u8], kind: u8, last: bool| {
        if kind.is_ascii_uppercase() {
            // Pictures and sounds: a size, then the data.
            *data = match data.split_first_chunk::<4>() {
                Some((size, rest)) if !last => &rest[rest.len().min(u32::from_be_bytes(*size) as usize)..],
                _ => &[],
            };
            return;
        }
        let piece = match data.iter().position(|&b| b == 0) {
            Some(end) if !last => {
                let piece = &data[..end];
                *data = &data[end + 1..];
                piece
            }
            _ => std::mem::take(data),
        };
        let text = String::from_utf8_lossy(piece);
        let text = text.trim_end_matches('\0');
        let text = match kind {
            b'm' | b'l' | b'w' => plain_text(text),
            b'g' | b'h' | b'x' | b'k' => markup_text(text),
            b't' | b'y' => {
                let text = plain_text(text);
                if text.is_empty() { text } else { format!("/{}/", text.trim_matches(['/', '[', ']'])) }
            }
            _ => return, // 'r' lists files; 'n' is WordNet's own data
        };
        if !text.is_empty() {
            parts.push(text);
        }
    };
    if types.is_empty() {
        while let Some((&kind, rest)) = data.split_first() {
            data = rest;
            take(&mut data, kind, false);
        }
    } else {
        for (i, kind) in types.bytes().enumerate() {
            take(&mut data, kind, i + 1 == types.len());
        }
    }
    let mut text = parts.join("\n");
    if let Some((cut, _)) = text.char_indices().nth(MAX_ENTRY_CHARS) {
        text.truncate(cut);
        text.push('…');
    }
    text
}

/// What HTML, Pango or XDXF markup says, without the markup.
fn markup_text(text: &str) -> String {
    static RULES: LazyLock<[(Regex, &str); 4]> = LazyLock::new(|| {
        [
            (r"(?is)<(script|style)\b.*?</(script|style)\s*>|<!--.*?-->|<k>.*?</k>", ""),
            (r"(?i)<li\b[^>]*>", "\n• "),
            (r"(?i)<br\b[^>]*>|</?(p|div|li|tr|dt|dd|dl|ul|ol|table|blockquote|h[1-6]|def|ar)\b[^>]*>", "\n"),
            (r"</?[A-Za-z][^<>]*>", ""),
        ]
        .map(|(rule, with)| (Regex::new(rule).unwrap(), with))
    });
    let mut text = text.to_owned();
    for (rule, with) in RULES.iter() {
        text = rule.replace_all(&text, *with).into_owned();
    }
    plain_text(&unescape_html(&text)).replace("\n\n", "\n").replace("•\n", "• ")
}

fn plain_text(text: &str) -> String {
    static SPACES: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[ \t\x{a0}]+").unwrap());
    static BLANK: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\n{3,}").unwrap());
    let text = text.replace("\r\n", "\n").replace('\r', "\n");
    let lines: Vec<String> = text.split('\n').map(|line| SPACES.replace_all(line, " ").trim().to_owned()).collect();
    BLANK.replace_all(&lines.join("\n"), "\n\n").trim().to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_words_by_the_shared_rules() {
        let spec: serde_json::Value = serde_json::from_str(include_str!("../../../design/lookup.json")).unwrap();
        let cases = spec["dictionaryForms"].as_array().unwrap();
        assert!(!cases.is_empty());
        for case in cases {
            let expected: Vec<&str> =
                case["forms"].as_array().unwrap().iter().filter_map(|form| form.as_str()).collect();
            assert_eq!(forms(case["term"].as_str().unwrap()), expected, "{}", case["name"]);
        }
    }

    #[test]
    fn entries_become_plain_text() {
        assert_eq!(entry_text(b"one  two\r\nthree\0", "m"), "one two\nthree");
        assert_eq!(entry_text(b"[lamp]\0A <b>light</b>.<br>Old &amp; dim.", "th"), "/lamp/\nA light.\nOld & dim.");
        assert_eq!(entry_text(b"<ol><li>first</li><li><p>second</p></li></ol>", "h"), "• first\n• second");
        // Typed pieces, with a picture between them.
        assert_eq!(entry_text(b"mone\0P\0\0\0\x03\0\0\0mtwo\0", ""), "one\ntwo");
        assert_eq!(entry_text(b"P\0\0\xff\xff", ""), "");
        assert_eq!(entry_text("é".repeat(MAX_ENTRY_CHARS + 5).as_bytes(), "m").chars().count(), MAX_ENTRY_CHARS + 1);
    }

    /// The three files of a dictionary of (word, text), and other spellings.
    fn stardict(words: &[(&str, &str)], other: &[(&str, u32)]) -> Vec<(&'static str, Vec<u8>)> {
        let (mut idx, mut dict, mut syn) = (Vec::new(), Vec::new(), Vec::new());
        for (word, text) in words {
            idx.extend([word.as_bytes(), b"\0"].concat());
            idx.extend((dict.len() as u32).to_be_bytes());
            idx.extend((text.len() as u32).to_be_bytes());
            dict.extend(text.as_bytes());
        }
        for (word, of) in other {
            syn.extend([word.as_bytes(), b"\0", &of.to_be_bytes()].concat());
        }
        let ifo = format!(
            "StarDict's dict ifo file\nversion=2.4.2\nbookname=Plain  Words\nwordcount={}\nsametypesequence=m\n",
            words.len()
        );
        let mut zipped = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
        zipped.write_all(&dict).unwrap();
        vec![
            ("plain.ifo", ifo.into_bytes()),
            ("plain.idx", idx),
            ("plain.dict.dz", zipped.finish().unwrap()),
            ("plain.syn", syn),
        ]
    }

    #[test]
    fn installs_archives_and_loose_files_and_looks_words_up() {
        let root = tempfile::tempdir().unwrap();
        let files = stardict(
            &[("", "nothing"), ("Lamp", "A light."), ("write", "To put down words.")],
            &[("wrote", 2), ("lost", 99)],
        );
        let mut tar = tar::Builder::new(Vec::new());
        for (name, data) in &files {
            let mut header = tar::Header::new_gnu();
            header.set_size(data.len() as u64);
            header.set_cksum();
            tar.append_data(&mut header, format!("stardict-plain/{name}"), data.as_slice()).unwrap();
        }
        let tar = tar.into_inner().unwrap();
        let mut bz = bzip2::write::BzEncoder::new(Vec::new(), bzip2::Compression::default());
        bz.write_all(&tar).unwrap();
        let mut zip = zip::ZipWriter::new(io::Cursor::new(Vec::new()));
        for (name, data) in &files {
            zip.start_file(*name, zip::write::SimpleFileOptions::default()).unwrap();
            zip.write_all(data).unwrap();
        }
        let loose = root.path().join("loose");
        fs::create_dir(&loose).unwrap();
        for (name, data) in &files {
            fs::write(loose.join(name), data).unwrap();
        }
        // Another dictionary's files in the same folder.
        fs::write(loose.join("plainer.idx"), b"bad").unwrap();
        let written = [
            ("plain.tar", tar),
            ("plain.tar.bz2", bz.finish().unwrap()),
            ("plain.zip", zip.finish().unwrap().into_inner()),
        ];
        let mut paths = vec![loose.join("plain.ifo")];
        for (name, data) in written {
            paths.push(root.path().join(name));
            fs::write(paths.last().unwrap(), data).unwrap();
        }
        let all = Dictionaries::new(&root.path().join("data"));
        for path in &paths {
            let info = all.add(path).unwrap_or_else(|error| panic!("{}: {error}", path.display()));
            assert_eq!((info.name.as_str(), info.entries), ("Plain Words", 2));
            assert_eq!(all.add(path).unwrap_err(), INSTALLED);
            assert_eq!(all.list().len(), 1);
            let found = all.lookup("Lamps");
            assert_eq!((found[0].entries[0].word.as_str(), found[0].entries[0].text.as_str()), ("Lamp", "A light."));
            assert_eq!(all.lookup("wrote")[0].entries[0].word, "write");
            assert!(all.lookup("lost").is_empty());
            assert!(all.remove(&info.id).unwrap());
            assert!(!all.remove(&info.id).unwrap());
            assert!(all.lookup("lamp").is_empty());
        }
        // As dictionaries are shared: an .xz archive with a folder inside.
        let xz = root.path().join("words.tar.xz");
        fs::write(&xz, include_bytes!("../tests/fixtures/plain-words.tar.xz")).unwrap();
        let info = all.add(&xz).unwrap();
        assert_eq!((info.name.as_str(), info.entries), ("Plain Words", 3));
        assert_eq!(all.lookup("hours")[0].entries[0].text, "sixty minutes");
        assert!(all.remove(&info.id).unwrap());
        // Nothing is left behind by a file that isn't one.
        let bad = root.path().join("notes.zip");
        fs::write(&bad, b"not a zip").unwrap();
        assert_eq!(all.add(&bad).unwrap_err(), NOT_STARDICT);
        assert!(!all.remove("../../plain").unwrap());
        assert_eq!(fs::read_dir(root.path().join("data/dictionaries")).unwrap().count(), 0);
    }
}
