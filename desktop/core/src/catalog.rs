//! Desktop-only catalog annotations. The source book and server catalog are
//! read-only, and removing an annotation is itself a versioned change.

use serde::{Deserialize, Serialize};

use crate::model::Book;
use crate::util::sort_title;

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Versioned<T> {
    pub updated_at: i64,
    pub value: T,
}

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Overlay {
    pub title: String,
    pub authors: Vec<String>,
    pub series: String,
    pub series_index: Option<f64>,
    pub tags: Vec<String>,
    pub cover: Option<String>,
}

impl Overlay {
    pub(crate) fn normalize(&mut self) -> bool {
        self.title = self.title.trim().into();
        self.series = self.series.trim().into();
        self.authors.retain_mut(|s| {
            *s = s.trim().into();
            !s.is_empty()
        });
        self.tags.retain_mut(|s| {
            *s = s.trim().into();
            !s.is_empty()
        });
        self.tags.sort_by_cached_key(|tag| tag.to_lowercase());
        self.tags.dedup_by(|a, b| a.to_lowercase() == b.to_lowercase());
        !self.title.is_empty()
            && self.title.len() <= 720
            && self.series.len() <= 480
            && self.authors.len() <= 32
            && self.authors.iter().all(|s| s.len() <= 240)
            && self.tags.len() <= 32
            && self.tags.iter().all(|s| s.len() <= 120)
            && self.series_index.is_none_or(|i| i.is_finite() && i.abs() <= 1_000_000.0)
            && self.cover.as_deref().is_none_or(valid_cover_id)
    }

    pub(crate) fn apply(&self, book: &mut Book, at: i64) {
        book.title.clone_from(&self.title);
        book.sort_title = sort_title(&book.title);
        book.authors.clone_from(&self.authors);
        if self.series != book.series || self.series_index != book.series_index {
            // The number given is the issue's; what the file's name said no longer holds.
            (book.volume, book.chapter, book.special) = (None, None, false);
        }
        book.series.clone_from(&self.series);
        book.series_index = self.series_index;
        book.has_cover |= self.cover.is_some();
        book.updated_at = book.updated_at.max(at);
    }
}

pub(crate) fn valid_cover_id(id: &str) -> bool {
    id.strip_prefix("edit-").is_some_and(|hash| hash.len() == 32 && hash.bytes().all(|b| b.is_ascii_hexdigit()))
}

pub(crate) fn valid_shelf(query: &str) -> bool {
    query.len() <= 4096
        && crate::util::query_pairs(query).keys().all(|key| {
            matches!(
                key.as_str(),
                "shelf" | "sort" | "q" | "source" | "folder" | "format" | "tag" | "series" | "collection"
            )
        })
}
