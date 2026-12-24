//! What the library remembers about a book, saved in library.json.

use std::collections::BTreeMap;
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::series::{Place, Tagged, place_comic};

pub(crate) const REMOTE_PDF_UNAVAILABLE: &str = "Monterrey Desktop can’t open or download server PDFs yet. Read this PDF in your server’s web app, or open a local PDF file.";

/// The file types the reader opens.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Epub,
    Pdf,
    Cbz,
    Cbr,
    Cb7,
    Cbt,
    ImageFolder,
}

impl Kind {
    pub fn from_path(path: &std::path::Path) -> Option<Self> {
        match path.extension()?.to_string_lossy().to_lowercase().as_str() {
            "epub" => Some(Kind::Epub),
            "pdf" => Some(Kind::Pdf),
            "cbz" => Some(Kind::Cbz),
            "cbr" => Some(Kind::Cbr),
            "cb7" => Some(Kind::Cb7),
            "cbt" => Some(Kind::Cbt),
            // Read as the EPUB made of it (convert.rs).
            _ => crate::convert::group(path).map(|_| Kind::Epub),
        }
    }

    /// The archive a comic file really is. Many are misnamed, such as a ZIP called .cbr,
    /// and the server goes by the contents too (server/internal/comics).
    pub(crate) fn inside(self, path: &std::path::Path) -> Self {
        use std::io::Read;
        if !self.is_comic() || self == Self::ImageFolder {
            return self;
        }
        let mut head = Vec::new();
        if std::fs::File::open(path).and_then(|file| file.take(262).read_to_end(&mut head)).is_err() {
            return self;
        }
        match head.as_slice() {
            [b'P', b'K', 3, 4, ..] | [b'P', b'K', 5, 6, ..] => Self::Cbz,
            [b'R', b'a', b'r', b'!', 0x1a, 7, ..] => Self::Cbr,
            [b'7', b'z', 0xbc, 0xaf, 0x27, 0x1c, ..] => Self::Cb7,
            tar if tar.get(257..262) == Some(b"ustar") => Self::Cbt,
            _ => self,
        }
    }

    /// The API presents both comic archive formats as "cbz".
    pub fn format(self) -> &'static str {
        match self {
            Kind::Epub => "epub",
            Kind::Pdf => "pdf",
            Kind::Cbz | Kind::Cbr | Kind::Cb7 | Kind::Cbt | Kind::ImageFolder => "cbz",
        }
    }

    pub fn is_comic(self) -> bool {
        !matches!(self, Self::Epub | Self::Pdf)
    }

    pub(crate) fn extracts_pages(self) -> bool {
        matches!(self, Self::Cbr | Self::Cb7)
    }

    pub(crate) fn comic_label(self) -> &'static str {
        match self {
            Self::Cbr => "CBR",
            Self::Cb7 => "CB7",
            Self::Cbt => "CBT",
            Self::ImageFolder => "Image folder",
            _ => "CBZ",
        }
    }

    /// The version a file's record needs. An EPUB made of another file also has its maker's.
    pub(crate) fn version_of(self, path: &std::path::Path) -> u64 {
        match crate::convert::group(path) {
            Some(_) => self.extract_version() * 100 + crate::textbook::VERSION,
            None => self.extract_version(),
        }
    }

    /// Re-read older cached records of this format on the next scan.
    pub(crate) fn extract_version(self) -> u64 {
        match self {
            // 3: the people and subjects it names (B10.5).
            // 4: which way its pages go, from its language when it doesn't say (B2.9).
            Self::Epub => 4,
            Self::Pdf => 1,
            // 2: comic names read as the server reads them (comic_names.rs).
            // 3: its place in a series, credits and subjects (B10.1, B10.5).
            _ => 3,
        }
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct SpineItem {
    pub href: String,
    pub positions: usize,
    pub words: usize,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct TocEntry {
    pub title: String,
    pub href: String,
    /// How far into its file the entry's #fragment is (0–1), as on the server.
    #[serde(default, skip_serializing_if = "is_zero")]
    pub progression: f64,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub children: Vec<TocEntry>,
}

fn is_zero(v: &f64) -> bool {
    *v == 0.0
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct PageInfo {
    pub name: String,
    pub width: u32,
    pub height: u32,
}

impl PageInfo {
    pub fn spread(&self) -> bool {
        self.width > 0 && self.width > self.height
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Book {
    pub id: String,
    pub path: PathBuf,
    pub kind: Kind,
    pub fingerprint: String,
    pub size: u64,
    pub mtime: i64,
    pub added_at: i64,
    pub updated_at: i64,
    #[serde(default)]
    pub extract_version: u64,
    /// The issue folder inside an archive of several issues, which is listed as one
    /// book per issue (PAR-1, as on the server); "" for a whole file.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub part: String,
    /// The folder (library) it was found in; None for a file opened on its own.
    #[serde(default)]
    pub folder: Option<PathBuf>,

    pub title: String,
    #[serde(default)]
    pub sort_title: String,
    #[serde(default)]
    pub subtitle: String,
    #[serde(default)]
    pub authors: Vec<String>,
    #[serde(default)]
    pub series: String,
    #[serde(default)]
    pub series_index: Option<f64>,
    /// The volume and manga chapter it is, and whether it's an annual, one-shot or extra
    /// (series.rs). `series_index` is the chapter, else the volume, else the issue.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub volume: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chapter: Option<f64>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub special: bool,
    /// What the file itself says of its series.
    #[serde(default, skip_serializing_if = "is_default")]
    pub tagged: Tagged,
    #[serde(default, skip_serializing_if = "is_default")]
    pub credits: Credits,
    #[serde(default)]
    pub year: Option<i64>,
    /// The cover month (1–12) of a comic, when its date has one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub month: Option<i64>,
    /// Where a comic's date came from: "info" (ComicInfo), "name", "year" (a bare
    /// "(2016)" in its name), "hint" (another copy's name or folder), "series"
    /// (its series' nearest dated issue), or "" when undated.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub date_source: String,
    #[serde(default)]
    pub language: String,
    #[serde(default)]
    pub publisher: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub identifiers: Vec<String>,
    /// "ltr" or "rtl".
    pub reading_direction: String,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub fixed_layout: bool,
    pub page_count: usize,
    #[serde(default)]
    pub word_count: usize,
    #[serde(default)]
    pub has_cover: bool,
    #[serde(default)]
    pub spine: Vec<SpineItem>,
    #[serde(default)]
    pub toc: Vec<TocEntry>,
    #[serde(default)]
    pub pages: Vec<PageInfo>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pdf_error: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub pdf_locked: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub pdf_cover_checked: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pdf_title: Option<String>,
    /// On the signed-in server only: no file on this computer (D2).
    #[serde(skip)]
    pub remote: bool,
    /// The server's id for this file (a download, or a local copy of a server
    /// book). The server's ids are its own, not the fingerprint, so a linked
    /// book is shown and synced under this id.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub server_id: Option<String>,
    /// The id this computer files it under (covers, library.json). Set when the
    /// book is shown under its server id; otherwise the same as `id`.
    #[serde(skip)]
    pub local_id: String,
    /// Its series' record: the server's, or one made of its folder and name. Filled in
    /// by `Core::all_books`, with the kind of its library and the server's id for that.
    #[serde(skip)]
    pub series_id: String,
    #[serde(skip)]
    pub library_kind: String,
    #[serde(skip)]
    pub library_id: i64,
    /// The names it's browsed by, for a book on the server only.
    #[serde(skip)]
    pub remote_terms: BTreeMap<String, Vec<String>>,
}

fn is_default<T: Default + PartialEq>(value: &T) -> bool {
    *value == T::default()
}

/// Who made a book and what it's about, as its file says (B10.5); the server's shape.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Credits {
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub writers: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub pencillers: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub inkers: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub colorists: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub letterers: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub cover_artists: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub editors: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub translators: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub characters: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub teams: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub locations: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub story_arcs: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub genres: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub tags: Vec<String>,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub imprint: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub age_rating: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub web: String,
}

/// Roles a book is browsed and filtered by. "person" is anyone who made it.
pub(crate) const TERM_ROLES: [&str; 10] =
    ["person", "author", "artist", "crew", "genre", "tag", "publisher", "character", "team", "arc"];

impl Book {
    pub fn source_available(&self) -> bool {
        std::fs::metadata(&self.path)
            .is_ok_and(|meta| if self.kind == Kind::ImageFolder { meta.is_dir() } else { meta.is_file() })
    }

    pub(crate) fn reading_unavailable(&self) -> Option<&'static str> {
        (self.remote && self.kind == Kind::Pdf && (self.fingerprint.len() != 32 || self.size == 0))
            .then_some(REMOTE_PDF_UNAVAILABLE)
    }

    pub(crate) fn pdf_pending(&self) -> bool {
        self.kind == Kind::Pdf && !self.remote && self.page_count == 0 && !self.pdf_locked() && self.pdf_error.is_none()
    }

    pub(crate) fn pdf_locked(&self) -> bool {
        self.kind == Kind::Pdf
            && (self.pdf_locked
                || self.pdf_error.as_deref()
                    == Some("This PDF is password-protected. Open an unlocked copy to read it here."))
    }

    pub(crate) fn pdf_cover_pending(&self) -> bool {
        self.kind == Kind::Pdf
            && !self.remote
            && self.page_count > 0
            && !self.pdf_cover_checked
            && !self.has_cover
            && self.pdf_error.is_none()
            && !self.pdf_locked()
    }

    /// The names it has in a role (server/internal/store/terms.go), or its language.
    /// `tags` are the reader's own.
    pub(crate) fn terms(&self, role: &str, tags: &[String]) -> Vec<String> {
        let mut out: Vec<String> = Vec::new();
        let mut add = |names: &[String]| {
            for name in names.iter().map(|n| n.trim()).filter(|n| !n.is_empty()) {
                if !out.iter().any(|had| had == name) {
                    out.push(name.to_string());
                }
            }
        };
        if role == "person" {
            for role in ["author", "artist", "crew"] {
                add(&self.terms(role, &[]));
            }
            return out;
        }
        if self.remote {
            add(self.remote_terms.get(role).map(Vec::as_slice).unwrap_or_default());
            return out;
        }
        let c = &self.credits;
        match role {
            "author" => {
                add(&c.writers);
                // A comic's authors are its writers and pencillers; those count as artists.
                let others: Vec<String> = self.authors.iter().filter(|a| !c.pencillers.contains(a)).cloned().collect();
                add(&others);
            }
            "artist" => [&c.pencillers, &c.inkers, &c.colorists, &c.letterers, &c.cover_artists]
                .into_iter()
                .for_each(|n| add(n)),
            "crew" => [&c.editors, &c.translators].into_iter().for_each(|n| add(n)),
            "genre" => add(&c.genres),
            "tag" => {
                add(&c.tags);
                add(tags);
            }
            "publisher" => add(std::slice::from_ref(&self.publisher)),
            "character" => add(&c.characters),
            "team" => add(&c.teams),
            "arc" => add(&c.story_arcs),
            "language" => add(&[self.language.to_lowercase()]),
            _ => {}
        }
        out
    }

    /// Places the book in a series by its folder's kind (server/internal/library/series.go).
    /// `file` is its path in the folder, with `/` between folders.
    pub(crate) fn place(&mut self, kind: &str, file: &str) {
        let at = if self.kind.is_comic() {
            let at = place_comic(kind, file, &self.part, &self.tagged);
            self.title.clone_from(&at.title);
            self.sort_title = crate::util::sort_title(&self.title);
            at
        } else if !self.tagged.series.is_empty() {
            let named =
                Tagged { series: self.tagged.series.clone(), number: self.tagged.number.clone(), ..Tagged::default() };
            let mut at = place_comic(kind, "book", "", &named);
            if kind == "manga" {
                (at.volume, at.chapter) = (at.number, None); // a manga EPUB is a volume
            }
            at
        } else if matches!(kind, "comics" | "manga") {
            Some(place_comic(kind, file, "", &Tagged::default()))
                .filter(|at| at.number.is_some() || at.special)
                .unwrap_or_default()
        } else {
            Place::default()
        };
        self.series = at.series;
        self.series_index = at.number;
        (self.volume, self.chapter, self.special) = (at.volume, at.chapter, at.special);
    }

    /// The book as the API shows it: under its server id when it has one.
    pub fn presented(mut self) -> Self {
        self.local_id = self.id.clone();
        if let Some(server) = self.server_id.clone() {
            self.id = server;
        }
        self
    }
}
