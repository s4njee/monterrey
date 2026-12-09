//! What the library remembers about a book, saved in library.json.

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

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
            _ => None,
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

    /// Re-read older cached records of this format on the next scan.
    pub(crate) fn extract_version(self) -> u32 {
        match self {
            Self::Epub => 2,
            Self::Pdf => 1,
            // 2: comic names read as the server reads them (comic_names.rs).
            _ => 2,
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
    pub extract_version: u32,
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
}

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

    /// The book as the API shows it: under its server id when it has one.
    pub fn presented(mut self) -> Self {
        self.local_id = self.id.clone();
        if let Some(server) = self.server_id.clone() {
            self.id = server;
        }
        self
    }
}
