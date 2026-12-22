//! Comic archives: CBZ (zip) and CBR (RAR). Pages are listed in natural order
//! ("2" before "10"), skipping `__MACOSX` and dotfiles. ComicInfo.xml supplies
//! title, series, credits, reading direction and the front cover.
//!
//! RAR archives are often solid (each file depends on the previous ones), so a
//! CBR is extracted once, in page order, to a cache folder by a background
//! thread. The reader tracks each page without holding a request open.

use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use quick_xml::Reader;
use quick_xml::events::Event;
use serde::Serialize;

use crate::archive::{MAX_ENTRY, MAX_MARKUP, Zip};
use crate::cache::{Cache, RarWrite};
use crate::comic_sources::{self, TarMember};
use crate::images::{dimensions, require_dimensions};
use crate::model::{Credits, Kind, PageInfo};
use crate::rar::Rar;
use crate::util::{attrs, entity, natural_key, plain_text};

pub fn is_image(name: &str) -> bool {
    let lower = name.to_lowercase();
    let base = lower.rsplit(['/', '\\']).next().unwrap_or(&lower);
    !lower
        .split(['/', '\\'])
        .any(|component| component == "__macosx" || (component.starts_with('.') && component != "."))
        && !base.starts_with('.')
        && [
            ".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif", ".bmp", ".heic", ".heif", ".tif", ".tiff", ".jxl",
            ".jp2", ".j2k", ".svg", ".psd",
        ]
        .iter()
        .any(|e| lower.ends_with(e))
}

pub(crate) fn unsupported_image(name: &str) -> Option<String> {
    let extension = name.rsplit('.').next()?.to_ascii_uppercase();
    if matches!(extension.as_str(), "JPG" | "JPEG" | "PNG" | "WEBP" | "GIF" | "AVIF" | "BMP") {
        return None;
    }
    // The page keeps its place and names its format (B8.14).
    let format = match extension.as_str() {
        "JXL" => "JPEG XL",
        "HEIC" | "HEIF" => "HEIC",
        "TIF" | "TIFF" => "TIFF",
        "JP2" | "J2K" => "JPEG 2000",
        "PSD" => "Photoshop",
        other => other,
    };
    Some(format!("This page is {format}, a format the comic reader can't show yet."))
}

fn page_dimensions(name: &str, body: &[u8]) -> Result<(u32, u32), String> {
    if let Some(error) = unsupported_image(name) {
        return Err(error);
    }
    require_dimensions(body).map_err(|error| {
        format!(
            "Could not display this {} page. {error}",
            name.rsplit('.').next().unwrap_or("image").to_ascii_uppercase()
        )
    })
}

/// What ComicInfo.xml says (all optional).
#[derive(Default, Debug)]
pub struct ComicInfo {
    pub title: String,
    pub series: String,
    pub number: String,
    pub volume: String,
    /// Annual, One-Shot, TPB...
    pub format: String,
    pub summary: String,
    pub credits: Credits,
    pub year: Option<i64>,
    pub month: Option<i64>,
    pub language: String,
    pub publisher: String,
    pub manga: String,
    /// Index of the FrontCover page, if marked.
    pub front_cover: Option<usize>,
}

impl ComicInfo {
    pub fn parse(xml: &str) -> Self {
        let mut info = ComicInfo::default();
        let mut reader = Reader::from_str(xml);
        let mut field: Option<String> = None;
        let mut text = String::new();
        loop {
            match reader.read_event() {
                Ok(Event::Start(e)) => {
                    field = Some(String::from_utf8_lossy(e.local_name().as_ref()).into_owned());
                    text.clear();
                    page_element(&e, &mut info);
                }
                Ok(Event::Empty(e)) => page_element(&e, &mut info),
                Ok(Event::Text(t)) => text.push_str(&t.decode().unwrap_or_default()),
                Ok(Event::GeneralRef(r)) => text.push_str(&entity(&r)),
                Ok(Event::End(_)) => {
                    let value = text.trim().to_string();
                    match field.take().as_deref() {
                        Some("Title") => info.title = value,
                        Some("Series") => info.series = value,
                        Some("Number") => info.number = value,
                        Some("Summary") => info.summary = plain_text(&value),
                        Some("Volume") => info.volume = value,
                        Some("Format") => info.format = value,
                        Some("Writer") => info.credits.writers = names(&value),
                        Some("Penciller") => info.credits.pencillers = names(&value),
                        Some("Inker") => info.credits.inkers = names(&value),
                        Some("Colorist") => info.credits.colorists = names(&value),
                        Some("Letterer") => info.credits.letterers = names(&value),
                        Some("CoverArtist") => info.credits.cover_artists = names(&value),
                        Some("Editor") => info.credits.editors = names(&value),
                        Some("Translator") => info.credits.translators = names(&value),
                        Some("Characters") => info.credits.characters = names(&value),
                        Some("Teams") => info.credits.teams = names(&value),
                        Some("Locations") => info.credits.locations = names(&value),
                        Some("StoryArc") => info.credits.story_arcs = names(&value),
                        Some("Genre") => info.credits.genres = names(&value),
                        Some("Tags") => info.credits.tags = names(&value),
                        Some("Imprint") => info.credits.imprint = value,
                        Some("AgeRating") if !value.eq_ignore_ascii_case("Unknown") => info.credits.age_rating = value,
                        Some("Web") => {
                            let link = value.split_whitespace().next().unwrap_or_default();
                            if link.starts_with("https://") || link.starts_with("http://") {
                                info.credits.web = link.to_string();
                            }
                        }
                        Some("Year") => info.year = value.parse().ok().filter(|y| *y > 0),
                        Some("Month") => info.month = value.parse().ok().filter(|m| (1..=12).contains(m)),
                        Some("LanguageISO") => info.language = value,
                        Some("Publisher") => info.publisher = value,
                        Some("Manga") => info.manga = value,
                        _ => {}
                    }
                    text.clear();
                }
                Ok(Event::Eof) | Err(_) => break,
                _ => {}
            }
        }
        info
    }

    pub fn right_to_left(&self) -> bool {
        self.manga.eq_ignore_ascii_case("YesAndRightToLeft")
    }
}

/// The names in a list separated by commas, each once.
fn names(list: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for name in list.split(',').map(str::trim).filter(|n| !n.is_empty()) {
        if !out.iter().any(|had| had.to_lowercase() == name.to_lowercase()) {
            out.push(name.to_string());
        }
    }
    out
}

fn page_element(e: &quick_xml::events::BytesStart, info: &mut ComicInfo) {
    if e.local_name().as_ref() == b"Page" {
        let a = attrs(e);
        if a.get("Type").is_some_and(|t| t == "FrontCover") && info.front_cover.is_none() {
            info.front_cover = a.get("Image").and_then(|i| i.parse().ok());
        }
    }
}

/// Library metadata read from an archive at scan time.
pub struct Scanned {
    pub pages: Vec<PageInfo>,
    pub info: Option<ComicInfo>,
    pub cover: Option<Vec<u8>>,
}

/// Lists pages, reads ComicInfo.xml and the cover page. For a CBZ, each page's
/// size comes from its image header; a CBR's sizes are left at 0 (unknown) to
/// avoid decompressing the whole archive.
pub fn scan(path: &Path, kind: Kind) -> Result<Scanned, String> {
    match kind {
        Kind::Cbz => {
            let mut zip = Zip::open(path)?;
            let mut names: Vec<String> = zip.names().filter(|n| is_image(n)).map(|name| name.into_owned()).collect();
            names.sort_by_key(|n| natural_key(n));
            if names.is_empty() {
                return Err("This archive has no page images.".into());
            }
            let info_name = zip.names().find(|name| is_comic_info(name)).map(|name| name.into_owned());
            let info = match info_name {
                Some(name) => zip.read(&name, MAX_MARKUP)?.map(|x| ComicInfo::parse(&String::from_utf8_lossy(&x))),
                None => None,
            };
            let mut pages = Vec::with_capacity(names.len());
            for name in &names {
                let (width, height) = match zip.entry(name)? {
                    Some(entry) => header_size(entry)?.unwrap_or((0, 0)),
                    None => (0, 0),
                };
                pages.push(PageInfo { name: name.clone(), width, height });
            }
            let cover_at = info.as_ref().and_then(|i| i.front_cover).filter(|i| *i < names.len()).unwrap_or(0);
            let cover = zip.read(&names[cover_at], MAX_ENTRY)?;
            Ok(Scanned { pages, info, cover })
        }
        Kind::Cbr => {
            let mut listing = Rar::open(path, false)?;
            let mut names: Vec<String> = Vec::new();
            let mut has_info = false;
            while let Some(entry) = listing.next()? {
                if !entry.directory && is_image(&entry.name) {
                    names.push(entry.name);
                } else if is_comic_info(&entry.name) {
                    has_info = true;
                }
                listing.skip()?;
            }
            drop(listing);
            names.sort_by_key(|n| natural_key(n));
            if names.is_empty() {
                return Err("This archive has no page images.".into());
            }
            // One pass in archive order: ComicInfo.xml (if any) and the first page.
            let mut info = None;
            let mut cover = None;
            let wanted = names[0].clone();
            let mut archive = Rar::open(path, true)?;
            while let Some(entry) = archive.next()? {
                if entry.name == wanted {
                    cover = Some(archive.read(&entry, MAX_ENTRY)?);
                } else if is_comic_info(&entry.name) {
                    let data = archive.read(&entry, MAX_MARKUP)?;
                    info = Some(ComicInfo::parse(&String::from_utf8_lossy(&data)));
                } else {
                    archive.skip()?;
                }
                if cover.is_some() && (info.is_some() || !has_info) {
                    break;
                }
            }
            let mut pages: Vec<PageInfo> =
                names.into_iter().map(|name| PageInfo { name, width: 0, height: 0 }).collect();
            if let Some(data) = &cover
                && let Ok(Some((width, height))) = dimensions(data)
            {
                pages[0].width = width;
                pages[0].height = height;
            }
            Ok(Scanned { pages, info, cover })
        }
        Kind::Cb7 => comic_sources::scan_cb7(path),
        Kind::Cbt => comic_sources::scan_cbt(path),
        Kind::ImageFolder => comic_sources::scan_image_folder(path).map(|(scanned, _, _)| scanned),
        Kind::Epub | Kind::Pdf => Err("not a comic".into()),
    }
}

/// One issue folder inside an archive and its pages (server/internal/comics/issues.go).
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Issue {
    /// The folder's path inside the archive, without a trailing slash, or "" for
    /// pages that aren't in any issue folder.
    pub(crate) dir: String,
    /// Indexes into the archive's pages, in reading order.
    pub(crate) pages: Vec<usize>,
}

impl Issue {
    /// The issue folder's own name, without its parents.
    pub(crate) fn name(&self) -> &str {
        self.dir.rsplit(['/', '\\']).next().unwrap_or_default()
    }
}

/// Groups pages by the deepest issue folder above each one ("200408 Amazing
/// Spider-Man v1 050"), in the order of their first pages. An archive packed from a
/// whole series holds one folder per issue; most hold one issue, or none named by date.
pub(crate) fn issues(pages: &[PageInfo]) -> Vec<Issue> {
    let mut out: Vec<Issue> = Vec::new();
    let mut at: HashMap<&str, usize> = HashMap::new();
    for (n, page) in pages.iter().enumerate() {
        let dir = issue_of(&page.name);
        let i = *at.entry(dir).or_insert_with(|| {
            out.push(Issue { dir: dir.to_string(), pages: Vec::new() });
            out.len() - 1
        });
        out[i].pages.push(n);
    }
    out
}

/// The deepest issue folder holding an entry, or "". Some archivers write Windows
/// separators, so both kinds count.
fn issue_of(name: &str) -> &str {
    let mut end = name.rfind(['/', '\\']);
    while let Some(stop) = end.filter(|&e| e > 0) {
        let start = name[..stop].rfind(['/', '\\']).map_or(0, |i| i + 1);
        let folder = &name[start..stop];
        let bytes = folder.as_bytes();
        if bytes.len() >= 7 && bytes[..6].iter().all(u8::is_ascii_digit) && bytes[6] == b' ' {
            return &name[..stop];
        }
        end = start.checked_sub(1);
    }
    ""
}

/// Reads the named pages from a CBZ or CBR in one pass, for issue covers.
pub(crate) fn read_pages(path: &Path, kind: Kind, names: &[String]) -> Result<HashMap<String, Vec<u8>>, String> {
    let mut out = HashMap::new();
    match kind {
        Kind::Cbz => {
            let mut zip = Zip::open(path)?;
            for name in names {
                if let Some(data) = zip.read(name, MAX_ENTRY)? {
                    out.insert(name.clone(), data);
                }
            }
        }
        Kind::Cbr => {
            let mut archive = Rar::open(path, true)?;
            while out.len() < names.len() {
                let Some(entry) = archive.next()? else { break };
                if !entry.directory && names.contains(&entry.name) && !out.contains_key(&entry.name) {
                    let data = archive.read(&entry, MAX_ENTRY)?;
                    out.insert(entry.name.clone(), data);
                } else {
                    archive.skip()?;
                }
            }
        }
        _ => {}
    }
    Ok(out)
}

pub(crate) fn is_comic_info(name: &str) -> bool {
    name.rsplit(['/', '\\']).next().is_some_and(|b| b.eq_ignore_ascii_case("ComicInfo.xml"))
}

/// An image's size from the first bytes of its (decompressed) data.
pub(crate) fn header_size(f: impl Read) -> Result<Option<(u32, u32)>, String> {
    let mut head = Vec::with_capacity(64 << 10);
    f.take(64 << 10).read_to_end(&mut head).map_err(|e| e.to_string())?;
    // A picture over the size limit fails when it's opened, not the whole comic.
    Ok(dimensions(&head).unwrap_or(None))
}

/// An open comic, for reading pages.
pub struct Comic {
    pub names: Vec<String>,
    source: Source,
}

enum Source {
    Zip(PathBuf),
    Tar(PathBuf, HashMap<String, TarMember>),
    Folder(PathBuf),
    Rar(Arc<Extraction>),
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum PageState {
    Ready,
    Extracting,
    Cancelling,
    Cancelled,
    Failed,
}

#[derive(Serialize)]
pub(crate) struct PageStatus {
    pub(crate) state: PageState,
    pub(crate) attempt: u64,
    extracted: usize,
    total: usize,
    pub(crate) message: Option<String>,
}

#[derive(Serialize, Default)]
pub(crate) struct ComicGeometry {
    sizes: Vec<Option<(u32, u32)>>,
    pending: bool,
}

#[derive(Clone, Copy)]
pub(crate) enum ExtractionAction {
    Cancel,
    Retry,
}

struct Extraction {
    order: Arc<[String]>,
    id: String,
    cache: Arc<Cache>,
    kind: Kind,
    state: Mutex<Progress>,
}

struct Progress {
    attempt: u64,
    extracted: usize,
    pages: Vec<Option<Result<(), Arc<str>>>>,
    phase: Phase,
    geometry: Vec<Option<(u32, u32)>>,
}

enum Phase {
    Idle,
    Running { stop: Arc<AtomicBool>, restart: Option<PathBuf> },
    Cancelled,
    Finished,
}

const MISSING_PAGE: &str = "This page is missing from the CBR. Try again or open an intact copy.";
const MISSING_CACHE: &str = "The cached page is missing. Retry to extract it from the CBR again.";

impl Comic {
    /// Opens a comic whose pages the library already lists. A CBR's pages are
    /// extracted to `cache` (a folder for this book).
    pub(crate) fn open(
        path: &Path,
        kind: Kind,
        names: Vec<String>,
        id: &str,
        cache: Arc<Cache>,
    ) -> Result<Self, String> {
        match kind {
            Kind::Cbz => Ok(Self { names, source: Source::Zip(path.to_path_buf()) }),
            Kind::Cbt => Ok(Self { names, source: Source::Tar(path.to_path_buf(), comic_sources::tar_index(path)?) }),
            Kind::ImageFolder => Ok(Self { names, source: Source::Folder(path.to_path_buf()) }),
            Kind::Cbr | Kind::Cb7 => {
                let known = cache.extracted_geometry(id, names.len()).filter(|_| cache.rar_complete(id));
                let complete = known.is_some();
                let extraction = Arc::new(Extraction {
                    order: names.clone().into(),
                    id: id.to_owned(),
                    cache,
                    kind,
                    state: Mutex::new(Progress {
                        attempt: next_attempt(),
                        extracted: if complete { names.len() } else { 0 },
                        pages: vec![complete.then_some(Ok(())); names.len()],
                        phase: if complete { Phase::Finished } else { Phase::Idle },
                        geometry: known.unwrap_or_else(|| vec![None; names.len()]),
                    }),
                });
                Ok(Self { names, source: Source::Rar(extraction) })
            }
            Kind::Epub | Kind::Pdf => Err("not a comic".into()),
        }
    }

    /// An open extraction must never be evicted in favor of a second writer.
    pub(crate) fn extracting(&self) -> bool {
        match &self.source {
            Source::Zip(_) | Source::Tar(..) | Source::Folder(_) => false,
            Source::Rar(job) => matches!(job.lock().phase, Phase::Running { .. }),
        }
    }

    pub(crate) fn geometry(&self) -> Option<ComicGeometry> {
        let Source::Rar(job) = &self.source else { return None };
        let state = job.lock();
        Some(ComicGeometry {
            sizes: state.geometry.clone(),
            pending: matches!(state.phase, Phase::Idle | Phase::Running { .. }),
        })
    }

    pub(crate) fn extraction(
        &self,
        n: usize,
        path: &Path,
        command: Option<(ExtractionAction, u64)>,
    ) -> Option<PageStatus> {
        let Source::Rar(job) = &self.source else { return None };
        let mut state = job.lock();
        if n >= state.pages.len() {
            return None;
        }
        match command {
            None if matches!(state.phase, Phase::Idle)
                || matches!(state.phase, Phase::Finished)
                    && matches!(state.pages[n], Some(Ok(())))
                    && !job.cache.has_rar(&job.id) =>
            {
                job.start(path.to_path_buf(), &mut state)
            }
            Some((action, attempt)) if attempt == state.attempt => match (&mut state.phase, action) {
                (Phase::Running { stop, restart }, ExtractionAction::Cancel) => {
                    *restart = None;
                    stop.store(true, Ordering::Relaxed);
                }
                (Phase::Running { stop, restart }, ExtractionAction::Retry) => {
                    *restart = Some(path.to_path_buf());
                    stop.store(true, Ordering::Relaxed);
                }
                (_, ExtractionAction::Retry) => job.start(path.to_path_buf(), &mut state),
                _ => {}
            },
            _ => {}
        }
        Some(job.status(n, &state))
    }

    /// Page `n` (0-based): its name and bytes, once available.
    pub fn page(&self, n: usize) -> Result<Option<(String, Vec<u8>)>, String> {
        let Some(name) = self.names.get(n) else { return Ok(None) };
        if let Some(error) = unsupported_image(name) {
            return Err(error);
        }
        let body = match &self.source {
            Source::Zip(path) => {
                let Some(data) = Zip::open(path)?.read(name, MAX_ENTRY)? else { return Ok(None) };
                data
            }
            Source::Tar(path, members) => {
                let Some(member) = members.get(name) else {
                    return Ok(None);
                };
                member.read(path, MAX_ENTRY)?
            }
            Source::Folder(path) => crate::archive::read_bounded(comic_sources::folder_file(path, name)?, MAX_ENTRY)?,
            Source::Rar(job) => {
                let state = job.lock();
                let status = job.status(n, &state);
                if status.state != PageState::Ready {
                    return Err(status.message.unwrap_or_else(|| "This CBR page is not ready.".into()));
                }
                job.cache.rar_page(&job.id, n).ok_or(MISSING_CACHE)?
            }
        };
        page_dimensions(name, &body)?;
        Ok(Some((name.clone(), body)))
    }
}

fn next_attempt() -> u64 {
    static ATTEMPT: AtomicU64 = AtomicU64::new(1);
    ATTEMPT.fetch_add(1, Ordering::Relaxed)
}

impl Extraction {
    fn lock(&self) -> std::sync::MutexGuard<'_, Progress> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn status(&self, n: usize, progress: &Progress) -> PageStatus {
        let (state, message) = match &progress.pages[n] {
            Some(Ok(())) if self.cache.rar_has_page(&self.id, n) => (PageState::Ready, None),
            Some(Ok(())) => (PageState::Failed, Some(MISSING_CACHE.into())),
            Some(Err(message)) => (PageState::Failed, Some(message.to_string())),
            None => match &progress.phase {
                Phase::Running { stop, .. } if stop.load(Ordering::Relaxed) => (PageState::Cancelling, None),
                Phase::Idle | Phase::Running { .. } => (PageState::Extracting, None),
                Phase::Cancelled => (PageState::Cancelled, None),
                Phase::Finished => (PageState::Failed, Some(MISSING_PAGE.into())),
            },
        };
        PageStatus { state, message, attempt: progress.attempt, extracted: progress.extracted, total: self.order.len() }
    }

    fn start(self: &Arc<Self>, path: PathBuf, progress: &mut Progress) {
        progress.attempt = next_attempt();
        progress.extracted = 0;
        progress.pages.fill(None);
        progress.geometry.fill(None);
        let stop = Arc::new(AtomicBool::new(false));
        progress.phase = Phase::Running { stop: stop.clone(), restart: None };
        let job = self.clone();
        if let Err(error) =
            std::thread::Builder::new().name("cbr-extraction".into()).spawn(move || job.run(&path, &stop))
        {
            fail_pending(progress, format!("Could not start CBR extraction. Retry the page. {error}").into());
        }
    }

    fn run(self: Arc<Self>, path: &Path, stop: &Arc<AtomicBool>) {
        let writer = self.cache.begin_rar(&self.id, stop);
        let result = match &writer {
            Ok(writer) => self.unpack(path, stop, writer),
            Err(error) => Err(error.clone()),
        };
        let mut state = self.lock();
        if stop.load(Ordering::Relaxed) {
            let phase = std::mem::replace(&mut state.phase, Phase::Cancelled);
            drop(writer);
            if let Phase::Running { restart: Some(path), .. } = phase {
                self.start(path, &mut state);
            }
        } else {
            if result.is_ok()
                && state.extracted == self.order.len()
                && let Ok(writer) = &writer
                && writer.write_geometry(&state.geometry).is_ok()
            {
                writer.complete();
            }
            fail_pending(&mut state, result.err().map_or_else(|| MISSING_PAGE.into(), Arc::from));
            drop(writer);
        }
    }

    fn unpack(&self, path: &Path, stop: &AtomicBool, writer: &RarWrite<'_>) -> Result<(), String> {
        if stop.load(Ordering::Relaxed) {
            return Ok(());
        }
        let index: HashMap<&str, usize> = self.order.iter().enumerate().map(|(i, n)| (n.as_str(), i)).collect();
        if self.kind == Kind::Cb7 {
            return comic_sources::unpack_cb7(path, |name, file, size| {
                if stop.load(Ordering::Relaxed) {
                    return Err("Extraction cancelled.".into());
                }
                if let Some(&i) = index.get(name) {
                    let mut bytes = Vec::new();
                    let mut buf = [0; 16 << 10];
                    loop {
                        if stop.load(Ordering::Relaxed) {
                            return Err("Extraction cancelled.".into());
                        }
                        let count = file.read(&mut buf).map_err(|e| e.to_string())?;
                        if count == 0 {
                            break;
                        }
                        crate::archive::extend_bounded(&mut bytes, &buf[..count], size.min(MAX_ENTRY))?;
                    }
                    self.save_page(i, name, &bytes, writer);
                }
                Ok(())
            });
        }
        let mut archive = Rar::open(path, true)?;
        while !stop.load(Ordering::Relaxed) {
            let Some(entry) = archive.next()? else { break };
            let Some(&i) = index.get(entry.name.as_str()).filter(|_| !entry.directory) else {
                archive.skip_until(Some(stop))?;
                continue;
            };
            let data = archive.read_until(&entry, MAX_ENTRY, Some(stop))?;
            if stop.load(Ordering::Relaxed) {
                break;
            }
            self.save_page(i, &entry.name, &data, writer);
        }
        Ok(())
    }

    fn save_page(&self, i: usize, name: &str, data: &[u8], writer: &RarWrite<'_>) {
        let result = page_dimensions(name, data).and_then(|size| writer.write(i, data).map(|()| size));
        let mut state = self.lock();
        if matches!(state.pages[i], Some(Ok(()))) {
            state.extracted -= 1;
        }
        state.geometry[i] = result.as_ref().ok().copied();
        if result.is_ok() {
            state.extracted += 1;
        }
        state.pages[i] = Some(result.map(|_| ()).map_err(Arc::from));
    }
}

fn fail_pending(progress: &mut Progress, error: Arc<str>) {
    progress.phase = Phase::Finished;
    for page in progress.pages.iter_mut().filter(|page| page.is_none()) {
        *page = Some(Err(error.clone()));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn comic_info() {
        let info = ComicInfo::parse(
            r#"<ComicInfo><Title>Rise</Title><Series>Akira</Series><Number>1</Number><Manga>YesAndRightToLeft</Manga>
            <Pages><Page Image="0" Type="InnerCover"/><Page Image="2" Type="FrontCover"/></Pages></ComicInfo>"#,
        );
        assert_eq!(info.title, "Rise");
        assert_eq!(info.series, "Akira");
        assert!(info.right_to_left());
        assert_eq!(info.front_cover, Some(2));
    }

    #[test]
    fn issue_folders_split_an_archive() {
        let page = |name: &str| PageInfo { name: name.into(), width: 0, height: 0 };
        let pages = [
            page("Spider-Man v1/200408 Amazing Spider-Man v1 050 (Sony)/01.jpg"),
            page("Spider-Man v1/200408 Amazing Spider-Man v1 050 (Sony)/02.jpg"),
            page("Spider-Man v1\\200409 Amazing Spider-Man v1 051\\01.jpg"),
            page("cover.jpg"),
            page("200409 Amazing Spider-Man v1 051/extras/1999 notes/01.jpg"),
        ];
        let found = issues(&pages);
        assert_eq!(
            found,
            vec![
                Issue { dir: "Spider-Man v1/200408 Amazing Spider-Man v1 050 (Sony)".into(), pages: vec![0, 1] },
                Issue { dir: "Spider-Man v1\\200409 Amazing Spider-Man v1 051".into(), pages: vec![2] },
                Issue { dir: String::new(), pages: vec![3] },
                Issue { dir: "200409 Amazing Spider-Man v1 051".into(), pages: vec![4] },
            ]
        );
        assert_eq!(found[1].name(), "200409 Amazing Spider-Man v1 051");
        assert_eq!(found[2].name(), "");
    }

    #[test]
    fn images() {
        assert!(is_image("a/01.JPG"));
        assert!(!is_image("__MACOSX/._01.jpg"));
        assert!(!is_image("ComicInfo.xml"));
    }
}
