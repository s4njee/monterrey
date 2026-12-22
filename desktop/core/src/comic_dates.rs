//! Dates for comics whose own names and ComicInfo don't give one, after a folder is
//! scanned: from other names and placeholder folders in the walk ("hints"), then from
//! their series' nearest dated issue. A port of server/internal/library/dates.go
//! (backlog-comics C2.2, backlog-desktop.md PAR-1).

use std::cmp::Ordering;
use std::collections::HashMap;
use std::path::Path;
use std::sync::LazyLock;

use regex::Regex;

use crate::comic_names;
use crate::model::Book;

#[derive(Clone, Copy, Debug, PartialEq)]
struct Hint {
    year: i64,
    month: i64,
    /// The volume number from "v1", or 0 when the name has none.
    volume: u32,
}

/// The dates comics' names and folders give, gathered as a folder is walked, by
/// series and issue number (see `hint_key`). The Marvel chronology keeps an empty
/// placeholder, under its date, for each comic moved elsewhere.
#[derive(Default)]
pub(crate) struct Hints(HashMap<String, Vec<Hint>>);

impl Hints {
    /// Records the date a comic file's name gives it. A placeholder (an empty file)
    /// may take its date from its folders instead, up to `root`.
    pub(crate) fn add(&mut self, root: &Path, file: &Path, placeholder: bool) {
        let Some(base) = file.file_name() else { return };
        let name = comic_names::parse(&base.to_string_lossy());
        let Some((key, volume)) = hint_key(&name.series, name.index()) else { return };
        let (mut year, mut month) = if name.year_tag { (0, 0) } else { (name.year, name.month) };
        if year == 0 && placeholder {
            for dir in file.ancestors().skip(1).take_while(|dir| dir.starts_with(root) && *dir != root) {
                (year, month) = comic_names::folder_date(&dir.file_name().unwrap_or_default().to_string_lossy());
                if year > 0 {
                    break;
                }
            }
        }
        if year > 0 {
            self.0.entry(key).or_default().push(Hint { year, month, volume });
        }
    }
}

static VOLUME_SUFFIX: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)\s+v(\d+)$").expect("pattern"));

/// Matches comics across differently written names: "The Amazing Spider-Man v1" #50
/// and "Amazing Spider-Man" #050 are both "amazingspiderman#50". The volume comes
/// back apart, since many names leave it out.
fn hint_key(series: &str, number: Option<f64>) -> Option<(String, u32)> {
    let number = number?;
    if series.is_empty() {
        return None;
    }
    let (key, volume) = series_key(series);
    Some((format!("{key}#{number}"), volume))
}

fn series_key(series: &str) -> (String, u32) {
    let mut s = series.to_lowercase();
    let mut volume = 0;
    if let Some(m) = VOLUME_SUFFIX.captures(&s) {
        volume = m[1].parse().unwrap_or(0);
        s.truncate(m.get(0).expect("match").start());
    }
    let s = s.strip_prefix("the ").unwrap_or(&s);
    (s.chars().filter(|c| c.is_alphanumeric()).collect(), volume)
}

fn earlier(a: &Hint, b: &Hint) -> Ordering {
    (a.year, a.month).cmp(&(b.year, b.month))
}

/// A comic's date from the hints for its series and number. With a year already
/// (from a "(2016)" in its name, or an earlier hint), only a hint within a year of
/// it counts. Without one, the hints must agree within a year: the same series and
/// number in several volumes can't be told apart.
fn pick_hint(candidates: &[Hint], volume: u32, year: Option<i64>) -> Option<Hint> {
    let same: Vec<Hint> = candidates.iter().copied().filter(|h| h.volume == volume).collect();
    let candidates = if volume != 0 && !same.is_empty() { same } else { candidates.to_vec() };
    if let Some(year) = year {
        let distance = |h: &Hint| (h.year - year).abs();
        return candidates
            .iter()
            .filter(|h| distance(h) <= 1)
            .min_by(|a, b| distance(a).cmp(&distance(b)).then_with(|| earlier(a, b)))
            .copied();
    }
    let first = candidates.iter().min_by(|a, b| earlier(a, b))?;
    let last = candidates.iter().max_by(|a, b| earlier(a, b))?;
    (last.year - first.year <= 1).then_some(*first)
}

/// Dates comics from hints, then from their series. Returns how many changed.
pub(crate) fn date_all(comics: &mut [&mut Book], hints: &Hints) -> usize {
    let before: Vec<(Option<i64>, Option<i64>, String)> =
        comics.iter().map(|b| (b.year, b.month, b.date_source.clone())).collect();
    // Series dates are worked out again each time, from the issues dated otherwise.
    for book in comics.iter_mut().filter(|b| b.date_source == "series") {
        (book.year, book.month, book.date_source) = (None, None, String::new());
    }
    for book in comics.iter_mut() {
        if !matches!(book.date_source.as_str(), "" | "year" | "hint") {
            continue;
        }
        let Some((key, volume)) = hint_key(&book.series, book.series_index) else { continue };
        let Some(found) = hints.0.get(&key).and_then(|hints| pick_hint(hints, volume, book.year)) else { continue };
        book.year = Some(found.year);
        book.month = (found.month > 0).then_some(found.month);
        book.date_source = "hint".into();
    }
    date_from_series(comics);
    comics
        .iter()
        .zip(before)
        .filter(|(b, (year, month, source))| b.year != *year || b.month != *month || b.date_source != *source)
        .count()
}

/// Gives an undated issue the date of its series' nearest dated issue before it,
/// or else after it.
fn date_from_series(comics: &mut [&mut Book]) {
    let mut series: HashMap<String, Vec<usize>> = HashMap::new();
    for (i, book) in comics.iter().enumerate() {
        if !book.series.is_empty() && book.series_index.is_some() {
            series.entry(book.series.to_lowercase()).or_default().push(i);
        }
    }
    let index = |book: &Book| book.series_index.unwrap_or_default();
    for mut issues in series.into_values() {
        issues.sort_by(|&a, &b| index(comics[a]).total_cmp(&index(comics[b])));
        let dated: Vec<(f64, Option<i64>, Option<i64>)> = issues
            .iter()
            .filter(|&&i| comics[i].year.is_some())
            .map(|&i| (index(comics[i]), comics[i].year, comics[i].month))
            .collect();
        if dated.is_empty() || dated.len() == issues.len() {
            continue;
        }
        for i in issues {
            let book = &mut comics[i];
            if book.year.is_some() {
                continue;
            }
            // The last dated issue numbered at or before this one, or the first after it.
            let at = dated.partition_point(|(n, _, _)| *n <= index(book));
            let (_, year, month) = dated[at.saturating_sub(1)];
            (book.year, book.month, book.date_source) = (year, month, "series".into());
        }
    }
}

static VOLUME_WORD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\bv\d+\b").expect("pattern"));

/// Lists each issue once when local folders hold it more than once, as the server
/// does (backlog-comics C2.3): the same title, apart from its volume, and the same
/// cover date. A copy that has been opened is kept, so its place stays in reach, then
/// the one with the most pages, then the larger file. `taking_part` leaves out books
/// that aren't in a local folder.
pub(crate) fn hide_copies(books: &mut Vec<Book>, taking_part: impl Fn(&Book) -> bool, opened: impl Fn(&Book) -> bool) {
    let mut issues: HashMap<(i64, i64, String), Vec<usize>> = HashMap::new();
    for (i, book) in books.iter().enumerate() {
        let Some(year) = book.year.filter(|_| book.kind.is_comic() && book.date_source != "series") else { continue };
        if !taking_part(book) {
            continue;
        }
        let title = VOLUME_WORD
            .replace_all(&book.title.to_lowercase(), "")
            .chars()
            .filter(|c| c.is_alphabetic() || c.is_numeric() || *c == '#')
            .collect();
        issues.entry((year, book.month.unwrap_or(0), title)).or_default().push(i);
    }
    let mut hidden = std::collections::HashSet::new();
    for copies in issues.into_values().filter(|copies| copies.len() > 1) {
        // An issue inside an archive has the archive's size, which says nothing of its own.
        let rank = |&i: &usize| {
            let b = &books[i];
            (opened(b), b.page_count, if b.part.is_empty() { b.size } else { 0 }, std::cmp::Reverse(b.id.clone()))
        };
        let keep = copies.iter().copied().max_by_key(rank);
        hidden.extend(copies.into_iter().filter(|&i| Some(i) != keep));
    }
    let mut i = 0;
    books.retain(|_| {
        i += 1;
        !hidden.contains(&(i - 1))
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn comic(name: &str) -> Book {
        let mut book: Book = serde_json::from_value(serde_json::json!({
            "id": name, "path": format!("/lib/{name}.cbz"), "kind": "cbz", "fingerprint": "",
            "size": 1, "mtime": 0, "addedAt": 0, "updatedAt": 0, "title": name,
            "readingDirection": "ltr", "pageCount": 1,
        }))
        .unwrap();
        let parsed = comic_names::parse(name);
        book.series = parsed.series.clone();
        book.series_index = parsed.index();
        if parsed.year > 0 {
            book.year = Some(parsed.year);
            book.month = (parsed.month > 0).then_some(parsed.month);
            book.date_source = if parsed.year_tag { "year" } else { "name" }.into();
        }
        book
    }

    fn dates(books: &[Book]) -> Vec<(Option<i64>, Option<i64>, &str)> {
        books.iter().map(|b| (b.year, b.month, b.date_source.as_str())).collect()
    }

    #[test]
    fn hints_then_series_date_the_undated() {
        let root = PathBuf::from("/lib");
        let mut hints = Hints::default();
        // A dated chronology name for #1, and a placeholder dated by its weekly folder for #3.
        hints.add(&root, &root.join("Chronology/197406 Amazing Spider-Man v1 001.cbr"), false);
        hints.add(&root, &root.join("Chronology/2018/20180124/Amazing Spider-Man v1 003.cbr"), true);
        // Not a placeholder: its folder says nothing.
        hints.add(&root, &root.join("20190101/Amazing Spider-Man v1 004.cbr"), false);
        let mut books = vec![
            comic("The Amazing Spider-Man 001"),
            comic("Amazing Spider-Man v1 002"),
            comic("Amazing Spider-Man v1 003 (2017)"),
            comic("Amazing Spider-Man v1 004"),
            comic("Captain Marvel 001 (1999)"),
            comic("Watchmen"),
        ];
        let mut refs: Vec<&mut Book> = books.iter_mut().collect();
        assert_eq!(date_all(&mut refs, &hints), 4);
        assert_eq!(
            dates(&books),
            vec![
                (Some(1974), Some(6), "hint"),
                // Nothing dated before #2 in its series, so the first after it.
                (Some(2018), Some(1), "series"),
                (Some(2018), Some(1), "hint"),
                (Some(2018), Some(1), "series"),
                (Some(1999), None, "year"),
                (None, None, ""),
            ]
        );
        let mut refs: Vec<&mut Book> = books.iter_mut().collect();
        assert_eq!(date_all(&mut refs, &hints), 0, "a second pass changes nothing");
    }

    #[test]
    fn hints_must_agree_or_be_near_the_years_tag() {
        let a = Hint { year: 1963, month: 3, volume: 1 };
        let b = Hint { year: 1999, month: 1, volume: 2 };
        assert_eq!(pick_hint(&[a, b], 0, None), None, "volumes disagree");
        assert_eq!(pick_hint(&[a, b], 2, None), Some(b), "the volume decides");
        assert_eq!(pick_hint(&[a, b], 0, Some(1998)), Some(b), "near the name's year");
        assert_eq!(pick_hint(&[a], 0, Some(2016)), None, "too far from it");
        assert_eq!(series_key("The Amazing Spider-Man v1"), ("amazingspiderman".into(), 1));
    }
}
