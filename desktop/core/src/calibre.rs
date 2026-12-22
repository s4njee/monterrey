//! What Calibre keeps beside each of its books: the details in metadata.opf and the cover in
//! cover.jpg (backlog B11.6). A book there takes its details from them, not from the file,
//! which Calibre leaves as it was. The rules are the server's too:
//! design/calibre-metadata.json and server/internal/library/calibre.go.

use std::fs::{self, File};
use std::io::Read;
use std::path::Path;
use std::time::UNIX_EPOCH;

use crate::model::Book;
use crate::util::sort_title;

/// Leaves room under a sidecar's time for the format's own version.
pub(crate) const STEPS: u64 = 1000;

#[derive(Debug, Default, PartialEq)]
#[cfg_attr(test, derive(serde::Deserialize), serde(rename_all = "camelCase"))]
pub(crate) struct CalibreBook {
    pub title: String,
    pub sort_title: String,
    pub authors: Vec<String>,
    pub series: String,
    pub number: String,
    pub tags: Vec<String>,
    pub publisher: String,
    pub year: i64,
    pub description: String,
    pub isbn: String,
    /// 1 to 5, or 0 for none.
    pub rating: i64,
}

/// When the files beside a book last changed, in seconds, or 0 when it isn't in a Calibre
/// library. A newer time reads the book again.
pub(crate) fn version(path: &Path) -> u64 {
    let at = |name: &str| {
        let meta = fs::metadata(path.with_file_name(name)).ok().filter(|m| m.is_file())?;
        Some(meta.modified().ok()?.duration_since(UNIX_EPOCH).map_or(1, |d| d.as_secs().max(1)))
    };
    at("metadata.opf").map_or(0, |opf| opf.max(at("cover.jpg").unwrap_or(0)))
}

fn sidecar(path: &Path, name: &str, limit: u64) -> Option<Vec<u8>> {
    let file = File::open(path.with_file_name(name)).ok()?;
    if !file.metadata().is_ok_and(|m| m.is_file() && m.len() <= limit) {
        return None;
    }
    let mut data = Vec::new();
    file.take(limit).read_to_end(&mut data).ok()?;
    Some(data)
}

pub(crate) fn beside(path: &Path) -> Option<CalibreBook> {
    parse(&String::from_utf8_lossy(&sidecar(path, "metadata.opf", 4 << 20)?))
}

pub(crate) fn cover(path: &Path) -> Option<Vec<u8>> {
    sidecar(path, "cover.jpg", 32 << 20).filter(|data| !data.is_empty())
}

/// Reads a metadata.opf, or returns None when Calibre didn't write it.
fn parse(opf: &str) -> Option<CalibreBook> {
    let (meta, elements) = crate::epub::loose_package(opf);
    let clean = |s: &str| s.split_whitespace().collect::<Vec<_>>().join(" ");
    let known = |s: &String| !s.is_empty() && s != "Unknown";
    let named = |name: &str, key: &str| {
        elements.iter().find(|(n, k, _)| n == name && k.eq_ignore_ascii_case(key)).map(|(_, _, text)| clean(text))
    };
    named("identifier", "calibre")?;
    let number = |key: &str| named("meta", key).and_then(|s| s.parse::<f64>().ok()).filter(|n| n.is_finite());
    let title = Some(meta.title).filter(known).unwrap_or_default();
    let mut authors: Vec<String> = Vec::new();
    for name in meta.authors.into_iter().filter(known) {
        if !authors.contains(&name) {
            authors.push(name);
        }
    }
    Some(CalibreBook {
        sort_title: if title.is_empty() { String::new() } else { meta.sort_title },
        number: if meta.series.is_empty() { None } else { number("calibre:series_index") }
            .map(|n| n.to_string())
            .unwrap_or_default(),
        title,
        authors,
        series: meta.series,
        tags: meta.credits.genres,
        publisher: Some(meta.publisher).filter(known).unwrap_or_default(),
        // Calibre writes the year 101 for "no date".
        year: meta.year.filter(|y| *y > 101).unwrap_or(0),
        description: meta.description,
        isbn: named("identifier", "isbn").unwrap_or_default(),
        // Out of 10.
        rating: number("calibre:rating").filter(|r| *r > 0.0 && *r <= 10.0).map_or(0, |r| (r + 1.0) as i64 / 2),
    })
}

impl CalibreBook {
    /// Gives a book these details. Its place in a series is worked out after.
    pub(crate) fn apply(&self, book: &mut Book) {
        let comic = book.kind.is_comic();
        if comic {
            // A comic is titled by its series and number (B10.1).
            let mut title = self.title.clone();
            if !self.series.is_empty() {
                (book.tagged.series, book.tagged.number) = (self.series.clone(), self.number.clone());
                (book.tagged.volume, book.tagged.title, book.tagged.folder) = Default::default();
                if title.to_lowercase().contains(&self.series.to_lowercase()) {
                    title.clear();
                }
            }
            if !title.is_empty() && (!self.series.is_empty() || book.tagged.series.is_empty()) {
                book.tagged.title = title;
            }
        } else {
            if !self.title.is_empty() {
                book.title.clone_from(&self.title);
                book.sort_title =
                    if self.sort_title.is_empty() { sort_title(&self.title) } else { self.sort_title.clone() };
            }
            if !self.series.is_empty() {
                (book.tagged.series, book.tagged.number) = (self.series.clone(), self.number.clone());
            }
        }
        if !self.authors.is_empty() {
            book.authors.clone_from(&self.authors);
        }
        if !self.tags.is_empty() {
            book.credits.genres.clone_from(&self.tags);
        }
        if !self.publisher.is_empty() {
            book.publisher.clone_from(&self.publisher);
        }
        if self.year != 0 && (book.year.is_none() || !comic) {
            book.year = Some(self.year);
        }
        if !self.description.is_empty() {
            book.description.clone_from(&self.description);
        }
        if !self.isbn.is_empty() && !book.identifiers.iter().any(|id| id.contains(&self.isbn)) {
            book.identifiers.push(format!("urn:isbn:{}", self.isbn));
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn metadata_matches_the_shared_cases() {
        #[derive(serde::Deserialize)]
        struct Case {
            name: String,
            opf: String,
            want: Option<super::CalibreBook>,
        }
        #[derive(serde::Deserialize)]
        struct Shared {
            cases: Vec<Case>,
        }
        let shared: Shared = serde_json::from_str(include_str!("../../../design/calibre-metadata.json")).unwrap();
        for case in shared.cases {
            assert_eq!(super::parse(&case.opf), case.want, "{}", case.name);
        }
    }
}
