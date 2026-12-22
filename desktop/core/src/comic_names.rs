//! What a comic's file or folder name says about it: cover date, series with its
//! volume, issue number and title. A port of server/internal/comics/names.go, tested
//! against the same cases in design/comic-names.json (backlog-desktop.md PAR-1).

use std::sync::LazyLock;

use regex::{Captures, Regex};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Name {
    /// Cover date: `month` 0 when only the year is known, `year` 0 when neither.
    pub year: i64,
    pub month: i64,
    /// The date is only a year in brackets, such as "(2016)": often the series'
    /// start or the release year rather than the cover date.
    pub year_tag: bool,
    /// With its volume, e.g. "Amazing Spider-Man v1"; "" for a one-off.
    pub series: String,
    /// Without leading zeros, e.g. "50", "700.4", "-1".
    pub number: String,
    /// E.g. "Amazing Spider-Man v1 #50 (Sony Pictures Edition)".
    pub title: String,
    /// Without its date and tags, e.g. "Amazing Spider-Man v1 050".
    pub stem: String,
}

impl Name {
    /// The issue number as a number, for ordering a series.
    pub fn index(&self) -> Option<f64> {
        if self.number.is_empty() { None } else { self.number.parse().ok() }
    }
}

fn re(pattern: &str) -> Regex {
    Regex::new(pattern).expect("comic name pattern")
}

static COMIC_EXT: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)\.(cbz|cbr|cb7|cbt|zip|rar)$"));
static DATE_PREFIX: LazyLock<Regex> = LazyLock::new(|| re(r"^((?:19|20)\d\d)(\d\d)\s+(?:\*\s*)?"));
/// A tag in brackets: (…) or […], including a mismatched "[TPB}".
pub(crate) static TAG: LazyLock<Regex> = LazyLock::new(|| re(r"\s*([(\[])([^()\[\]{}]*)[)\]}]"));
static NOTES: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)\b(fc only|cover only|not yet scanned)\b"));
static COVER_SET: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)\s+\d+ of \d+ covers?$"));
static VOLUME: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)\s+vol(?:ume)?\.?\s*(\d+)\b"));
static ISSUE: LazyLock<Regex> = LazyLock::new(|| re(r"^(.*?)\s+#?(-?\d+(?:\.\d+)?[a-z]?)$"));
pub(crate) static YEAR_LIKE: LazyLock<Regex> = LazyLock::new(|| re(r"^(19|20)\d\d$"));
static TAG_NUMBER: LazyLock<Regex> = LazyLock::new(|| re(r"^#?(\d{1,4})$"));
/// An inline date: "2019-11-27", or a strip's "19781101-19781130".
static INLINE_DATE: LazyLock<Regex> =
    LazyLock::new(|| re(r"[,\s]*\b((?:19|20)\d\d)-?(0[1-9]|1[0-2])-?(?:[0-2]\d|3[01])\b(?:-\d{8}\b)?"));
static RELEASE_TAG: LazyLock<Regex> = LazyLock::new(|| {
    re(r"(?i)digital|webrip|scan|empire|minutemen|dcp|novus|c2c|hybrid|-hd\b|^f$|^of \d+$|^\d+ covers?$")
});
static SPACE_RUNS: LazyLock<Regex> = LazyLock::new(|| re(r"\s+"));
static VOLUME_SHORT: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)\bv(\d+)$"));

/// Reads a comic file or folder name.
pub fn parse(name: &str) -> Name {
    let mut n = Name::default();
    let mut s = COMIC_EXT.replace(name.trim(), "").trim().to_string();
    if let Some(m) = DATE_PREFIX.captures(&s) {
        n.year = m[1].parse().unwrap_or(0);
        let month: i64 = m[2].parse().unwrap_or(0);
        if (1..=12).contains(&month) {
            n.month = month;
        }
        s = s[m[0].len()..].to_string();
    }

    // Tags: dates fill in a missing date, release groups and notes go, editions stay.
    let mut editions = Vec::new();
    let mut number_tag = String::new();
    s = TAG
        .replace_all(&s, |m: &Captures| {
            let (square, body) = (&m[1] == "[", m[2].trim());
            if YEAR_LIKE.is_match(body) {
                if n.year == 0 {
                    n.year = body.parse().unwrap_or(0);
                    n.year_tag = true;
                }
            } else if body.len() == 8 && YEAR_LIKE.is_match(&body[..4]) && body.bytes().all(|b| b.is_ascii_digit()) {
                if n.year == 0 {
                    n.year = body[..4].parse().unwrap_or(0);
                    let month: i64 = body[4..6].parse().unwrap_or(0);
                    if (1..=12).contains(&month) {
                        n.month = month;
                    }
                }
            } else if let Some(number) = TAG_NUMBER.captures(body).filter(|_| !square) {
                number_tag = number[1].to_string();
            } else if !(square || body.is_empty() || RELEASE_TAG.is_match(body) || body.contains('-')) {
                editions.push(body.to_string());
            }
            " "
        })
        .into_owned();
    if let Some(m) = INLINE_DATE.captures(&s) {
        if n.year == 0 {
            n.year = m[1].parse().unwrap_or(0);
            n.month = m[2].parse().unwrap_or(0);
        }
        let whole = m.get(0).expect("match");
        s = format!("{} {}", &s[..whole.start()], &s[whole.end()..]);
    }
    s = NOTES.replace_all(&s, " ").into_owned();
    s = SPACE_RUNS.replace_all(&s, " ").trim().to_string();
    if let Some(m) = COVER_SET.find(&s) {
        s.truncate(m.start());
        editions.push("Covers".into());
    }
    n.stem.clone_from(&s);
    s = VOLUME.replace_all(&s, " v${1}").into_owned();

    if let Some(m) = ISSUE.captures(&s)
        && !(YEAR_LIKE.is_match(&m[2]) && !m[2].starts_with('0') && !VOLUME_SHORT.is_match(&m[1]))
    {
        n.series = m[1].trim().trim_end_matches([' ', '-', '#']).to_string();
        n.number = trim_zeros(&m[2]);
        if n.series.is_empty() {
            n.number.clear();
        }
    }
    if n.number.is_empty() && !number_tag.is_empty() && !s.is_empty() {
        n.series = s.trim_end_matches([' ', '-', ',']).to_string();
        n.number = trim_zeros(&number_tag);
    }
    n.title = if n.number.is_empty() { s } else { format!("{} #{}", n.series, n.number) };
    for edition in editions {
        n.title.push_str(&format!(" ({edition})"));
    }
    n
}

/// "007" is "7", "-01" is "-1" and "000" is "0".
fn trim_zeros(number: &str) -> String {
    let (sign, digits) = match number.strip_prefix('-') {
        Some(rest) => ("-", rest),
        None => ("", number),
    };
    let digits = digits.trim_start_matches('0');
    if digits.is_empty() || digits.starts_with('.') { format!("{sign}0{digits}") } else { format!("{sign}{digits}") }
}

static FOLDER_DAY: LazyLock<Regex> =
    LazyLock::new(|| re(r"^((?:19|20)\d\d)[.\-]?(0[1-9]|1[0-2])[.\-]?(?:[0-2]\d|3[01])\b"));
static FOLDER_MONTH: LazyLock<Regex> = LazyLock::new(|| re(r"\b((?:19|20)\d\d) (0[1-9]|1[0-2])$"));
static FOLDER_YEAR: LazyLock<Regex> = LazyLock::new(|| re(r"(?:[A-Za-z]|\()((?:19|20)\d\d)\)?(?:-Pt\d+)?$"));

/// The date a folder's name gives the comics in it: a release day ("20180124",
/// "2019.02.20 Marvel Week+"), a year and month ("CMC 2012 02"), an issue folder's
/// date prefix, or a year at the end ("Part 12 (2014)"). (0, 0) when none.
pub fn folder_date(name: &str) -> (i64, i64) {
    let name = name.trim();
    for pattern in [&*FOLDER_DAY, &*FOLDER_MONTH, &*DATE_PREFIX] {
        if let Some(m) = pattern.captures(name) {
            let year = m[1].parse().unwrap_or(0);
            let month = m[2].parse().unwrap_or(0);
            return (year, if month > 12 { 0 } else { month });
        }
    }
    FOLDER_YEAR.captures(name).map_or((0, 0), |m| (m[1].parse().unwrap_or(0), 0))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::Deserialize;

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Case {
        name: String,
        input: String,
        year: i64,
        month: i64,
        #[serde(default)]
        series: String,
        #[serde(default)]
        number: String,
        #[serde(default)]
        title: String,
        #[serde(default)]
        year_tag: bool,
    }

    #[derive(Deserialize)]
    struct Spec {
        cases: Vec<Case>,
        folders: Vec<Case>,
    }

    #[test]
    fn names_and_folders_read_as_on_the_server() {
        let spec: Spec = serde_json::from_str(include_str!("../../../design/comic-names.json")).unwrap();
        assert!(spec.cases.len() > 20 && spec.folders.len() > 5);
        for c in &spec.cases {
            let want = Name {
                year: c.year,
                month: c.month,
                year_tag: c.year_tag,
                series: c.series.clone(),
                number: c.number.clone(),
                title: c.title.clone(),
                stem: String::new(),
            };
            assert_eq!(Name { stem: String::new(), ..parse(&c.input) }, want, "{}: {:?}", c.name, c.input);
        }
        for c in &spec.folders {
            assert_eq!(folder_date(&c.input), (c.year, c.month), "{}: {:?}", c.name, c.input);
        }
    }

    #[test]
    fn issue_numbers_order_a_series() {
        assert_eq!(parse("Akira 01").index(), Some(1.0));
        assert_eq!(parse("Saga #12").title, "Saga #12");
        assert_eq!(parse("X-Men 0.5").index(), Some(0.5));
        assert_eq!(parse("1984").index(), None);
        assert_eq!(trim_zeros("000"), "0");
        assert_eq!(trim_zeros("-01"), "-1");
        assert_eq!(trim_zeros("007"), "7");
    }
}
