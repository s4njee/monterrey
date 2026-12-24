//! Writes edited details into an EPUB or CBZ itself (B17.7), when its reader asks. The new
//! file is made beside the old one and read back before it takes its place, and the original
//! is kept in the data folder. The book keeps its id, so its place, notes and shelves stay.

use std::fs::{self, File};
use std::io::{BufReader, BufWriter, Write};
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use quick_xml::Reader;
use quick_xml::escape::escape;
use quick_xml::events::Event;
use serde_json::json;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

use crate::api::{Core, Response};
use crate::archive::{MAX_MARKUP, Zip};
use crate::catalog::Overlay;
use crate::cbz::put;
use crate::comic::{self, ComicInfo, is_comic_info};
use crate::epub::Epub;
use crate::model::{Book, Kind};
use crate::util::{attrs, entity, fingerprint};

/// Where the originals are, in the data folder.
pub(crate) const ORIGINALS: &str = "originals";
const ODD: &str = "This book’s details are written in an unusual way, so Monterrey won’t change the file.";

/// Changing a file takes a moment, and two at once could each keep the other's as the original.
static BUSY: Mutex<()> = Mutex::new(());

/// An element right inside another: where all of it is in the text, and what's in it.
pub(crate) struct Element {
    pub(crate) name: String,
    pub(crate) all: Range<usize>,
    pub(crate) inner: Range<usize>,
    pub(crate) attrs: std::collections::HashMap<String, String>,
    pub(crate) text: String,
}

/// The elements inside the first one called `parent`, its own prefix, and where its end tag is.
pub(crate) struct Inside {
    pub(crate) items: Vec<Element>,
    pub(crate) prefix: String,
    pub(crate) end: usize,
}

pub(crate) fn inside(xml: &str, parent: &str) -> Option<Inside> {
    let mut reader = Reader::from_str(xml);
    let (mut depth, mut at, mut prefix) = (None, 0usize, String::new());
    let mut items: Vec<Element> = Vec::new();
    loop {
        let start = usize::try_from(reader.buffer_position()).ok()?;
        let event = reader.read_event().ok()?;
        let end = usize::try_from(reader.buffer_position()).ok()?;
        let element = |e: &quick_xml::events::BytesStart| Element {
            name: String::from_utf8_lossy(e.local_name().as_ref()).into_owned(),
            all: start..end,
            inner: end..end,
            attrs: attrs(e),
            text: String::new(),
        };
        match event {
            Event::Start(e) => {
                if depth == Some(at) {
                    items.push(element(&e));
                } else if depth.is_none() && e.local_name().as_ref() == parent.as_bytes() {
                    depth = Some(at + 1);
                    prefix = e
                        .name()
                        .prefix()
                        .map(|p| format!("{}:", String::from_utf8_lossy(p.as_ref())))
                        .unwrap_or_default();
                }
                at += 1;
            }
            Event::Empty(e) if depth == Some(at) => items.push(element(&e)),
            Event::End(_) => {
                at = at.checked_sub(1)?;
                if depth == Some(at) {
                    let item = items.last_mut()?;
                    item.inner.end = start;
                    item.all.end = end;
                } else if depth == Some(at + 1) {
                    return Some(Inside { items, prefix, end: start });
                }
            }
            Event::Text(t) if depth == at.checked_sub(1) && depth.is_some() => {
                items.last_mut()?.text.push_str(&t.decode().ok()?);
            }
            Event::CData(t) if depth == at.checked_sub(1) && depth.is_some() => {
                items.last_mut()?.text.push_str(&String::from_utf8_lossy(&t));
            }
            Event::GeneralRef(r) if depth == at.checked_sub(1) && depth.is_some() => {
                items.last_mut()?.text.push_str(&entity(&r));
            }
            Event::Eof => return None,
            _ => {}
        }
    }
}

/// Replaces parts of a text. Those at the same place go in the order given.
fn replaced(text: &str, mut edits: Vec<(Range<usize>, String)>) -> String {
    edits.sort_by_key(|(range, _)| (range.start, range.end));
    let mut out = String::with_capacity(text.len() + 256);
    let mut at = 0;
    for (range, new) in edits {
        out.push_str(&text[at..range.start.max(at)]);
        out.push_str(&new);
        at = range.end.max(at);
    }
    out + &text[at..]
}

/// What of an edit isn't in the file yet. The tags are the reader's own, beside the file's.
struct Changes<'a> {
    title: Option<&'a str>,
    authors: Option<&'a [String]>,
    series: Option<(&'a str, Option<f64>)>,
    tags: Vec<&'a str>,
}

impl<'a> Changes<'a> {
    fn of(edit: &'a Overlay, book: &Book) -> Self {
        let has = |tag: &str| {
            let mut had = book.credits.genres.iter().chain(&book.credits.tags);
            had.any(|t| t.to_lowercase() == tag.to_lowercase())
        };
        Self {
            // A comic in a series is called by its number, whatever title its file has.
            title: (edit.title != book.title && !(book.kind.is_comic() && edit.title == book.tagged.title))
                .then_some(&edit.title),
            authors: (edit.authors != book.authors).then_some(&edit.authors),
            series: (edit.series != book.series || edit.series_index != book.series_index)
                .then_some((&edit.series, edit.series_index)),
            tags: edit.tags.iter().map(String::as_str).filter(|tag| !has(tag)).collect(),
        }
    }

    fn names(&self) -> Vec<&'static str> {
        let all = [
            (self.title.is_some(), "title"),
            (self.authors.is_some(), "authors"),
            (self.series.is_some(), "series"),
            (!self.tags.is_empty(), "tags"),
        ];
        all.into_iter().filter(|(changed, _)| *changed).map(|(_, name)| name).collect()
    }
}

/// The package document with the changes; everything else in it stays as it was.
fn package(opf: &str, changes: &Changes) -> Option<String> {
    let found = inside(opf, "metadata")?;
    let modern = crate::epub::first_attr(opf, b"package", "version")
        .is_some_and(|version| version.parse::<f64>().unwrap_or_default() >= 3.0);
    let items = &found.items;
    let meta = |property: &str| -> Vec<&Element> {
        items.iter().filter(|e| e.name == "meta" && e.attrs.get("property").is_some_and(|p| p == property)).collect()
    };
    let refines = |e: &Element| -> Vec<&Element> {
        let Some(id) = e.attrs.get("id") else { return Vec::new() };
        items.iter().filter(|m| m.attrs.get("refines").is_some_and(|to| to.trim_start_matches('#') == id)).collect()
    };
    let titles: Vec<&Element> = items.iter().filter(|e| e.name == "title" && !e.text.trim().is_empty()).collect();
    let main = titles.iter().find(|e| {
        refines(e).iter().any(|m| m.attrs.get("property").is_some_and(|p| p == "title-type") && m.text.trim() == "main")
    });
    let title = main.or(titles.first())?;
    // Dublin Core's prefix, as this file writes it.
    let dc = opf[title.all.start + 1..].split("title").next().filter(|p| p.is_empty() || p.ends_with(':'))?;
    let m = &found.prefix;
    let mut edits: Vec<(Range<usize>, String)> = Vec::new();
    let mut end = String::new();
    if let Some(new) = changes.title {
        edits.push((title.inner.clone(), escape(new).into_owned()));
        // How the old title was sorted no longer holds.
        for e in refines(title) {
            if e.attrs.get("property").is_some_and(|p| p == "file-as") {
                edits.push((e.all.clone(), String::new()));
            }
        }
        let sort = items.iter().filter(|e| e.attrs.get("name").is_some_and(|n| n == "calibre:title_sort"));
        edits.extend(sort.map(|e| (e.all.clone(), String::new())));
    }
    if let Some(authors) = changes.authors {
        let elsewhere = ["trl", "edt", "art", "ill", "clr", "nrt", "pbl"];
        let old: Vec<&Element> = items
            .iter()
            .filter(|e| e.name == "creator")
            .filter(|e| {
                let mut roles: Vec<&str> = refines(e)
                    .into_iter()
                    .filter(|m| m.attrs.get("property").is_some_and(|p| p == "role"))
                    .map(|m| m.text.trim())
                    .collect();
                roles.extend(e.attrs.get("role").map(String::as_str));
                roles.contains(&"aut") || !roles.iter().any(|role| elsewhere.contains(role))
            })
            .collect();
        let name = |e: &Element| e.text.split_whitespace().collect::<Vec<_>>().join(" ");
        let new: Vec<String> = authors
            .iter()
            .map(|author| match old.iter().find(|e| name(e) == *author) {
                Some(e) => opf[e.all.clone()].to_owned(),
                None => format!("<{dc}creator>{}</{dc}creator>", escape(author.as_str())),
            })
            .collect();
        for e in &old {
            edits.push((e.all.clone(), String::new()));
            if !authors.contains(&name(e)) {
                edits.extend(refines(e).into_iter().map(|m| (m.all.clone(), String::new())));
            }
        }
        let at = old.first().map_or(title.all.end, |e| e.all.start);
        edits.push((at..at, new.join("\n    ")));
    }
    if let Some((series, number)) = changes.series {
        let calibre = items
            .iter()
            .filter(|e| e.attrs.get("name").is_some_and(|n| n == "calibre:series" || n == "calibre:series_index"));
        edits.extend(calibre.map(|e| (e.all.clone(), String::new())));
        for e in meta("belongs-to-collection") {
            edits.push((e.all.clone(), String::new()));
            edits.extend(refines(e).into_iter().map(|m| (m.all.clone(), String::new())));
        }
        if !series.is_empty() {
            let name = escape(series);
            end += &format!("  <{m}meta name=\"calibre:series\" content=\"{name}\"/>\n");
            if let Some(number) = number {
                end += &format!("  <{m}meta name=\"calibre:series_index\" content=\"{number}\"/>\n");
            }
            if modern {
                let mut id = "series".to_owned();
                while opf.contains(&format!("\"{id}\"")) || opf.contains(&format!("'{id}'")) {
                    id += "-1";
                }
                end += &format!("  <{m}meta property=\"belongs-to-collection\" id=\"{id}\">{name}</{m}meta>\n");
                end += &format!("  <{m}meta refines=\"#{id}\" property=\"collection-type\">series</{m}meta>\n");
                if let Some(number) = number {
                    end += &format!("  <{m}meta refines=\"#{id}\" property=\"group-position\">{number}</{m}meta>\n");
                }
            }
        }
    }
    for tag in &changes.tags {
        end += &format!("  <{dc}subject>{}</{dc}subject>\n", escape(*tag));
    }
    if modern && let Some(e) = meta("dcterms:modified").first() {
        edits.push((e.inner.clone(), chrono::Utc::now().format("%Y-%m-%dT%H:%M:%SZ").to_string()));
    }
    edits.push((found.end..found.end, end));
    Some(replaced(opf, edits))
}

/// ComicInfo's elements up to the ones written here, in its schema's order.
const ORDER: [&str; 26] = [
    "Title",
    "Series",
    "Number",
    "Count",
    "Volume",
    "AlternateSeries",
    "AlternateNumber",
    "AlternateCount",
    "Summary",
    "Notes",
    "Year",
    "Month",
    "Day",
    "Writer",
    "Penciller",
    "Inker",
    "Colorist",
    "Letterer",
    "CoverArtist",
    "Editor",
    "Translator",
    "Publisher",
    "Imprint",
    "Genre",
    "Tags",
    "Web",
];

/// The comic's ComicInfo.xml with the changes, or a new one.
fn comic_info(old: Option<&str>, changes: &Changes) -> Result<String, String> {
    const NEW: &str = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<ComicInfo>\n</ComicInfo>\n";
    let xml = old.unwrap_or(NEW);
    let found = inside(xml, "ComicInfo").ok_or(ODD)?;
    let info = ComicInfo::parse(xml);
    let mut fields: Vec<(&str, String)> = Vec::new();
    let list = |names: Vec<&str>| {
        if names.iter().any(|name| name.contains(',')) {
            return Err(
                "A comic’s file separates names with commas, so none of the names and tags can have one.".to_owned()
            );
        }
        Ok(names.join(", "))
    };
    if let Some(title) = changes.title {
        fields.push(("Title", title.into()));
    }
    if let Some((series, number)) = changes.series {
        fields.push(("Series", series.into()));
        fields.push(("Number", number.map(|n| n.to_string()).unwrap_or_default()));
    }
    if let Some(authors) = changes.authors {
        // The artists among them stay artists; everyone else wrote it.
        let drew = |name: &str| info.credits.pencillers.iter().any(|p| p == name);
        let wrote = |name: &str| info.credits.writers.iter().any(|w| w == name) || !drew(name);
        fields.push(("Writer", list(authors.iter().map(String::as_str).filter(|a| wrote(a)).collect())?));
        fields.push(("Penciller", list(authors.iter().map(String::as_str).filter(|a| drew(a)).collect())?));
    }
    if !changes.tags.is_empty() {
        fields.push((
            "Tags",
            list(info.credits.tags.iter().map(String::as_str).chain(changes.tags.iter().copied()).collect())?,
        ));
    }
    let rank = |name: &str| ORDER.iter().position(|n| *n == name).unwrap_or(ORDER.len());
    let mut edits = Vec::new();
    for (name, value) in fields {
        let had = found.items.iter().find(|e| e.name == name);
        match had {
            Some(e) if value.is_empty() => edits.push((e.all.clone(), String::new())),
            Some(e) => edits.push((e.all.clone(), format!("<{name}>{}</{name}>", escape(value.as_str())))),
            None if value.is_empty() => {}
            None => {
                let at = found.items.iter().find(|e| rank(&e.name) > rank(name)).map_or(found.end, |e| e.all.start);
                edits.push((at..at, format!("  <{name}>{}</{name}>\n", escape(value.as_str()))));
            }
        }
    }
    Ok(replaced(xml, edits))
}

/// Copies a ZIP as it is, apart from the one entry that is new.
fn write(from: &Path, to: &Path, name: &str, new: &[u8]) -> Result<(), String> {
    let say = |e: zip::result::ZipError| e.to_string();
    let mut old = ZipArchive::new(BufReader::new(File::open(from).map_err(|e| e.to_string())?)).map_err(say)?;
    let mut out = ZipWriter::new(BufWriter::new(File::create_new(to).map_err(|e| e.to_string())?));
    let mut written = false;
    for i in 0..old.len() {
        let entry = old.by_index_raw(i).map_err(say)?;
        if entry.name().map_err(say)? == name {
            put(&mut out, name, new, CompressionMethod::Deflated)?;
            written = true;
        } else {
            out.raw_copy_file(entry).map_err(say)?;
        }
    }
    if !written {
        put(&mut out, name, new, CompressionMethod::Deflated)?;
    }
    let mut file = out.finish().map_err(say)?;
    file.flush().map_err(|e| e.to_string())?;
    file.get_ref().sync_all().map_err(|e| e.to_string())
}

/// Reads both files whole: apart from `name`, every entry must be the same, in the same order.
fn compare(old: &Path, new: &Path, name: &str) -> Result<(), String> {
    let failed = || "The new file didn’t pass its check, so yours wasn’t changed.".to_owned();
    let entries = |path: &Path, read: bool| -> Result<Vec<(String, u32, u64)>, String> {
        let file = File::open(path).map_err(|e| e.to_string())?;
        let mut zip = ZipArchive::new(BufReader::new(file)).map_err(|_| failed())?;
        let mut found = Vec::with_capacity(zip.len());
        for i in 0..zip.len() {
            let mut entry = if read { zip.by_index(i) } else { zip.by_index_raw(i) }.map_err(|_| failed())?;
            let title = entry.name().map_err(|_| failed())?.into_owned();
            if read {
                // The ZIP reader compares what it reads with the checksum.
                std::io::copy(&mut entry, &mut std::io::sink()).map_err(|_| failed())?;
            }
            if title != name {
                found.push((title, entry.crc32(), entry.size()));
            }
        }
        Ok(found)
    };
    if entries(old, false)? == entries(new, true)? { Ok(()) } else { Err(failed()) }
}

/// Whether the file can take the details, or why not.
fn writable(core: &Core, book: &Book) -> Result<(), String> {
    if book.remote || book.path.starts_with(core.store.data_dir().join("downloads")) {
        return Err("This is a copy of your server’s book. Change its details on the server.".into());
    }
    let named = book.path.extension().map(|e| e.to_string_lossy().to_lowercase());
    match book.kind {
        Kind::Epub if named.as_deref() == Some("epub") => {}
        Kind::Cbz if book.part.is_empty() => {}
        Kind::Cbz => return Err("This file holds several issues, and has one place for details.".into()),
        kind if kind.is_comic() => {
            return Err("Only EPUB and CBZ files can hold them. Save a copy as CBZ to have one that can.".into());
        }
        _ => return Err("Only EPUB and CBZ files can hold them.".into()),
    }
    if !book.source_available() {
        return Err("The file isn’t there now. Connect its drive, or add it again.".into());
    }
    Ok(())
}

fn original(core: &Core, book: &Book) -> PathBuf {
    let ext = book.path.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
    core.store.data_dir().join(ORIGINALS).join(format!("{}.{ext}", book.id))
}

/// The original that is kept, if the file is still the one Monterrey wrote.
fn kept(core: &Core, book: &Book) -> Option<PathBuf> {
    let file = original(core, book);
    (core.store.keeps_id(&book.fingerprint) && file.is_file()).then_some(file)
}

/// A name beside the book's file, which is on the same drive, so it can take its place at once.
fn beside(path: &Path) -> PathBuf {
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    let short: String = name.chars().take(40).collect();
    path.with_file_name(format!(".{short}.{}.monterrey", std::process::id()))
}

/// Moves `new` over `old`. On Windows a virus scanner or an indexer may have a file open for a
/// moment after it was written, so it's tried again for two seconds.
fn replace(new: &Path, old: &Path) -> std::io::Result<()> {
    let mut left = if cfg!(windows) { 20 } else { 0 };
    loop {
        match fs::rename(new, old) {
            // 32: another program is using the file.
            Err(e)
                if left > 0 && (e.kind() == std::io::ErrorKind::PermissionDenied || e.raw_os_error() == Some(32)) =>
            {
                left -= 1;
                std::thread::sleep(std::time::Duration::from_millis(100));
            }
            done => return done,
        }
    }
}

impl Core {
    /// `GET /api/local/books/{id}/file`: what writing the details into the file would change.
    pub(crate) fn file_details(&self, id: &str) -> Response {
        let Some(book) = self.store.book(id) else {
            return Response::error(404, "No local book.");
        };
        let edit = self.store.overlay(&book.id);
        let changes = edit.as_ref().map(|edit| Changes::of(edit, &book).names()).unwrap_or_default();
        let why = writable(self, &book).err();
        Response::json(&json!({"changes": changes, "why": why, "original": kept(self, &book).is_some()})).no_store()
    }

    /// `POST` writes the edited details into the file; `DELETE` puts the original back.
    pub(crate) fn change_file(&self, id: &str, write: bool) -> Response {
        let _one = BUSY.lock().unwrap_or_else(|e| e.into_inner());
        let Some(book) = self.store.book(id) else {
            return Response::error(404, "No local book.");
        };
        match if write { self.write_details(&book) } else { self.put_back(&book) } {
            Ok(()) => self.file_details(&book.id),
            Err(why) => Response::error(422, &why).no_store(),
        }
    }

    fn write_details(&self, book: &Book) -> Result<(), String> {
        writable(self, book)?;
        if fingerprint(&book.path).map_err(|e| e.to_string())? != book.fingerprint {
            return Err(
                "The file changed since Monterrey read it. Check the folder for changes, then try again.".into()
            );
        }
        let edit = self.store.overlay(&book.id).ok_or("This book has no edited details.")?;
        let changes = Changes::of(&edit, book);
        if changes.names().is_empty() {
            return Err("The file already has these details.".into());
        }
        let mut zip = Zip::open(&book.path)?;
        let read = |zip: &mut Zip, name: &str| -> Result<String, String> {
            let data = zip.read(name, MAX_MARKUP)?.ok_or(ODD)?;
            // Any other encoding would have to be written back the same way.
            String::from_utf8(data).map_err(|_| ODD.into())
        };
        let (name, new) = if book.kind == Kind::Epub {
            if zip.size("META-INF/signatures.xml") > 0 {
                return Err("This EPUB is signed by its publisher, and a change would break that.".into());
            }
            let name = Epub::package_path(&mut zip)?;
            let new = package(&read(&mut zip, &name)?, &changes).ok_or(ODD)?;
            (name, new)
        } else {
            let name = zip.names().find(|n| is_comic_info(n)).map(|n| n.into_owned());
            let old = name.as_deref().map(|name| read(&mut zip, name)).transpose()?;
            (name.unwrap_or_else(|| "ComicInfo.xml".into()), comic_info(old.as_deref(), &changes)?)
        };
        // Windows won't replace a file that is open.
        drop(zip);
        let temp = beside(&book.path);
        let done = write(&book.path, &temp, &name, new.as_bytes())
            .and_then(|()| compare(&book.path, &temp, &name))
            .and_then(|()| check(book, &temp, &changes))
            .and_then(|()| {
                let to = original(self, book);
                if !kept(self, book).is_some_and(|had| had == to) {
                    fs::create_dir_all(to.parent().unwrap_or(&to)).map_err(|e| e.to_string())?;
                    fs::copy(&book.path, &to).map_err(|e| format!("The original couldn’t be kept: {e}"))?;
                    if fingerprint(&to).map_err(|e| e.to_string())? != book.fingerprint {
                        return Err("The original couldn’t be kept, so the file wasn’t changed.".into());
                    }
                }
                self.swap(book, &temp)
            });
        if done.is_err() {
            let _ = fs::remove_file(&temp);
        }
        done
    }

    fn put_back(&self, book: &Book) -> Result<(), String> {
        let from = kept(self, book).ok_or("The original of this book isn’t kept.")?;
        if fingerprint(&book.path).map_err(|e| e.to_string())? != book.fingerprint {
            return Err("The file changed since Monterrey wrote it, so it was left as it is.".into());
        }
        let temp = beside(&book.path);
        let same = |a: &Path, b: &Path| Ok(fingerprint(a)? == fingerprint(b)?);
        let done = fs::copy(&from, &temp)
            .and_then(|_| same(&from, &temp))
            .map_err(|e| e.to_string())
            .and_then(|same| if same { self.swap(book, &temp) } else { Err("The original couldn’t be read.".into()) });
        match done {
            Ok(()) => {
                let _ = fs::remove_file(from);
            }
            Err(_) => {
                let _ = fs::remove_file(&temp);
            }
        }
        done
    }

    /// Puts `new` where the book's file is. Its id is settled first: a folder that is checked
    /// at this moment must find the same book.
    fn swap(&self, book: &Book, new: &Path) -> Result<(), String> {
        let print = fingerprint(new).map_err(|e| e.to_string())?;
        self.store.keep_id(book, &print)?;
        let old = fs::metadata(&book.path).map_err(|e| e.to_string())?;
        fs::set_permissions(new, old.permissions()).map_err(|e| e.to_string())?;
        replace(new, &book.path).map_err(|e| format!("The file couldn’t be replaced: {e}"))?;
        self.store.add_file(&book.path, book.folder.as_deref())?;
        self.close_book(book);
        Ok(())
    }
}

/// Opens the new file as a reader would, and looks for each change.
fn check(book: &Book, new: &Path, changes: &Changes) -> Result<(), String> {
    let missing = |what: &str| format!("The new file didn’t pass its check ({what}), so yours wasn’t changed.");
    let has = |all: &[&Vec<String>], tag: &str| all.iter().any(|list| list.iter().any(|t| t.eq_ignore_ascii_case(tag)));
    if book.kind == Kind::Epub {
        let meta = Epub::open(new)?.meta;
        let old = Epub::open(&book.path)?.meta;
        let same = |a: &crate::epub::Meta, b: &crate::epub::Meta| {
            (a.spine.iter().map(|s| &s.href).eq(b.spine.iter().map(|s| &s.href)))
                && a.identifiers == b.identifiers
                && a.toc.len() == b.toc.len()
                && a.cover == b.cover
        };
        let squeezed = |s: &str| s.split_whitespace().collect::<Vec<_>>().join(" ");
        if !same(&meta, &old) {
            Err(missing("chapters"))
        } else if meta.title != squeezed(changes.title.unwrap_or(&old.title)) {
            Err(missing("title"))
        } else if meta.authors != changes.authors.unwrap_or(&old.authors) {
            Err(missing("authors"))
        } else if changes
            .series
            .is_some_and(|(name, number)| meta.series != name || (!name.is_empty() && meta.series_index != number))
        {
            Err(missing("series"))
        } else if changes.tags.iter().any(|tag| !has(&[&meta.credits.genres], &squeezed(tag))) {
            Err(missing("tags"))
        } else {
            Ok(())
        }
    } else {
        let scanned = comic::scan(new, Kind::Cbz)?;
        let info = scanned.info.ok_or_else(|| missing("details"))?;
        let credited: Vec<&String> = info.credits.writers.iter().chain(&info.credits.pencillers).collect();
        if !scanned.pages.iter().map(|p| &p.name).eq(book.pages.iter().map(|p| &p.name)) {
            Err(missing("pages"))
        } else if changes.title.is_some_and(|title| info.title != title.trim()) {
            Err(missing("title"))
        } else if changes.series.is_some_and(|(name, number)| {
            info.series != name || info.number != number.map(|n| n.to_string()).unwrap_or_default()
        }) {
            Err(missing("series"))
        } else if changes.authors.is_some_and(|authors| {
            authors.iter().any(|a| !credited.contains(&a)) || credited.iter().any(|c| !authors.contains(c))
        }) {
            Err(missing("authors"))
        } else if changes.tags.iter().any(|tag| !has(&[&info.credits.tags, &info.credits.genres], tag)) {
            Err(missing("tags"))
        } else {
            Ok(())
        }
    }
}
