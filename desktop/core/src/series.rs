//! Where a comic belongs in a series: from its ComicInfo, then its name, then its folder
//! (backlog B10.1). A port of server/internal/comics/series.go, tested against the same
//! cases in design/series-names.json.

use std::path::Path;
use std::sync::LazyLock;

use regex::Regex;
use serde::{Deserialize, Serialize};

use crate::comic_names::{Name, TAG, YEAR_LIKE, parse};

/// What a file says about its place in a series, kept with the book so that it can be
/// placed again when its folder's kind changes.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Tagged {
    #[serde(skip_serializing_if = "String::is_empty")]
    pub series: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub number: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub volume: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub format: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub title: String,
    /// The one issue folder inside the archive, which names it better than the file does.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub folder: String,
}

/// A place in a series, and the title that goes with it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Place {
    /// "" for a one-off.
    pub series: String,
    pub volume: Option<f64>,
    /// Set for a manga chapter, not for a comic's issue number.
    pub chapter: Option<f64>,
    /// The place in the series: the chapter, else the volume, else the issue.
    pub number: Option<f64>,
    /// An annual, one-shot or extra, listed apart from the numbered ones.
    pub special: bool,
    pub title: String,
}

fn re(pattern: &str) -> Regex {
    Regex::new(pattern).expect("series pattern")
}

/// "(v02)" beside a chapter.
static VOLUME_TAG: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)[(\[]\s*v(?:ol(?:ume)?)?\.?\s*(\d+(?:\.\d+)?)\s*[)\]]"));
static VOLUME_ANY: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)(?:^|[\s,_-])(?:v|vol\.?|volume)\s*(\d+(?:\.\d+)?)\b"));
/// A collected volume of a western comic: "v01" or "Vol. 1", at the end or before
/// " - " and its own title.
static VOLUME_COLLECTED: LazyLock<Regex> =
    LazyLock::new(|| re(r"(?i)(?:^|[\s,_-])(?:v(0\d|\d\d+)|(?:vol\.?|volume)\s*(\d+))(?:$|\s+-\s)"));
static CHAPTER_MANGA: LazyLock<Regex> =
    LazyLock::new(|| re(r"(?i)(?:^|[\s,_-])(?:c|ch\.?|chap\.?|chapter)\s*(\d+(?:\.\d+)?)\b"));
static CHAPTER_ANY: LazyLock<Regex> =
    LazyLock::new(|| re(r"(?i)(?:^|[\s,_-])(?:c(\d{3,}(?:\.\d+)?)|(?:ch\.?|chap\.?|chapter)\s*(\d+(?:\.\d+)?))\b"));
static NUMBER_ALONE: LazyLock<Regex> = LazyLock::new(|| re(r"^#?(\d+(?:\.\d+)?)$"));
static NUMBER_LAST: LazyLock<Regex> = LazyLock::new(|| re(r"^#?(\d+(?:\.\d+)?)\b"));
static SPECIAL_NUMBER: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)(?:^|[\s,_-])sp\s?(\d+)$"));
static SPECIAL_WORD: LazyLock<Regex> =
    LazyLock::new(|| re(r"(?i)(?:^|[\s,_-]+)(?:specials?|one-?\s?shot|omake|extras?|side stor(?:y|ies)|art ?book)$"));
static FIRST_VOLUME: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)\s+v0*1$"));
static NAMED_VOLUME: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)(?:\sv\d+|\(\d{4}\))$"));

const SPECIAL_FORMATS: [&str; 9] =
    ["special", "annual", "one-shot", "one shot", "oneshot", "omake", "side story", "artbook", "art book"];
const EDGES: [char; 5] = [' ', '-', ',', '_', '#'];

fn number(s: &str) -> Option<f64> {
    s.trim().parse().ok().filter(|n: &f64| n.is_finite())
}

fn is_special(s: &str) -> bool {
    SPECIAL_FORMATS.contains(&s.trim().to_lowercase().as_str())
}

/// The first group that matched, and where the whole match is.
fn found(pattern: &Regex, s: &str) -> Option<(usize, usize, Option<f64>)> {
    let m = pattern.captures(s)?;
    let whole = m.get(0)?;
    Some((whole.start(), whole.end(), m.iter().skip(1).flatten().next().and_then(|g| number(g.as_str()))))
}

/// The series a comic's folder names: "" at the top of the library.
fn folder_series(file: &str) -> String {
    let Some(dir) = Path::new(file).parent().and_then(Path::file_name) else { return String::new() };
    let mut stem = parse(&dir.to_string_lossy()).stem;
    if let Some((at, ..)) = found(&VOLUME_ANY, &stem).filter(|(at, ..)| *at > 0) {
        stem.truncate(at);
    }
    stem.trim_matches(EDGES).to_string()
}

/// Places a comic by its ComicInfo, then its name, then its folder. `file` is its path in
/// the library, with `/` between folders; `part`, when set, is its folder inside an
/// archive of several.
pub fn place_comic(kind: &str, file: &str, part: &str, info: &Tagged) -> Place {
    let manga = kind == "manga";
    let part = if part.is_empty() { &info.folder } else { part };
    let mut file = file.to_string();
    if !part.is_empty() {
        let inside = part.replace('\\', "/");
        let inside = inside.trim_end_matches('/').rsplit('/').next().unwrap_or_default();
        let name = file.rsplit('/').next().unwrap_or_default();
        let whole = name.rfind('.').map_or(file.len(), |dot| file.len() - name.len() + dot);
        file = format!("{}/{inside}", &file[..whole]);
    }
    let name = file.rsplit('/').next().unwrap_or_default().to_string();
    let n = parse(&name);
    let mut p = by_name(manga, &name, &file, &n);
    let (had_volume, had_chapter) = (p.volume, p.chapter);

    if !info.series.is_empty() {
        p.series = info.series.trim().to_string();
        // A number the name gave stands when ComicInfo has none.
        let volume = number(&info.volume).filter(|v| *v > 0.0);
        if let Some(num) = number(&info.number) {
            (p.number, p.chapter, p.special) = (Some(num), None, false);
            let volume_only = had_chapter.is_none() && had_volume == Some(num);
            if manga && (volume.is_some() || had_chapter.is_some()) && !volume_only {
                p.chapter = Some(num);
            }
        }
        if let Some(volume) = volume {
            if manga {
                if volume < 1000.0 {
                    p.volume = Some(volume);
                    p.number = p.number.or(Some(volume));
                }
            } else if !NAMED_VOLUME.is_match(&p.series) {
                if volume >= 1000.0 {
                    p.series.push_str(&format!(" ({volume})"));
                } else if volume > 1.0 {
                    p.series.push_str(&format!(" v{volume}"));
                }
            }
        }
    } else if let Some(num) = number(&info.number).filter(|_| !p.series.is_empty()) {
        p.number = Some(num);
        p.chapter = p.chapter.map(|_| num);
    }
    let special = is_special(&info.format)
        || info.series.is_empty() && TAG.captures_iter(&n.title).any(|tag| is_special(&tag[2]));
    if special && !p.series.is_empty() {
        (p.special, p.volume, p.chapter) = (true, None, None);
    }

    if !info.series.is_empty() && p.number.is_some() {
        p.title = numbered(&info.series, info.number.trim(), &p);
        if !info.title.is_empty() {
            p.title.push_str(&format!(": {}", info.title));
        }
    } else if !info.title.is_empty() {
        p.title.clone_from(&info.title);
    }
    if p.title.is_empty() {
        p.title = "Untitled".into();
    }
    p
}

/// A title made of a series and a number: "One Piece Ch. 12".
fn numbered(series: &str, issue: &str, p: &Place) -> String {
    match (p.chapter, p.volume) {
        (Some(chapter), _) => format!("{series} Ch. {chapter}"),
        (_, Some(volume)) => format!("{series} Vol. {volume}"),
        _ if !issue.is_empty() => format!("{series} #{issue}"),
        _ => format!("{series} #{}", p.number.unwrap_or_default()),
    }
}

fn by_name(manga: bool, name: &str, file: &str, n: &Name) -> Place {
    let stem = n.stem.as_str();

    // A special beside the series it belongs to.
    if manga {
        if let Some((at, _, num)) = found(&SPECIAL_NUMBER, stem) {
            let own = stem[..at].trim_matches(EDGES).to_string();
            let series = if own.is_empty() { folder_series(file) } else { own };
            if !series.is_empty() {
                return Place { series, special: true, number: num, title: n.title.clone(), ..Place::default() };
            }
        }
        if let Some(word) = SPECIAL_WORD.find(stem) {
            let folder = folder_series(file);
            let own = stem[..word.start()].trim_matches(EDGES);
            if !folder.is_empty() && (own.is_empty() || series_key(own) == series_key(&folder)) {
                return Place { series: folder, special: true, title: n.title.clone(), ..Place::default() };
            }
        }
    }

    // Where the volume and chapter are written.
    let (mut volume, mut chapter) = (None, None);
    let (mut start, mut end) = (stem.len(), 0);
    if let Some((from, to, num)) = found(if manga { &CHAPTER_MANGA } else { &CHAPTER_ANY }, stem) {
        chapter = num;
        (start, end) = (start.min(from), end.max(to));
    }
    if manga {
        if let Some((from, to, num)) = found(&VOLUME_ANY, stem) {
            volume = num;
            (start, end) = (start.min(from), end.max(to));
        } else if let Some((.., num)) = found(&VOLUME_TAG, name) {
            volume = num;
            if chapter.is_none() {
                (start, end) = (stem.len(), stem.len());
            }
        }
    } else if chapter.is_none()
        && let Some((from, to, num)) = found(&VOLUME_COLLECTED, stem)
        // With an issue number after it, it's a relaunch and part of the series' name.
        && (to == stem.len() || n.index().is_none())
    {
        volume = num;
        (start, end) = (start.min(from), end.max(to));
    }
    if volume.is_some() || chapter.is_some() {
        let mut rest = stem[end.min(stem.len())..].trim_start_matches(EDGES);
        if manga
            && chapter.is_none()
            && let Some((_, to, num)) = found(&NUMBER_LAST, rest)
        {
            // "Naruto v1 003": what follows the volume is the chapter.
            chapter = num;
            rest = rest[to..].trim_start_matches(EDGES);
        }
        let own = stem[..start].trim_matches(EDGES).to_string();
        let series = if own.is_empty() { folder_series(file) } else { own };
        if !series.is_empty() {
            let mut p = Place { series, volume, chapter, number: chapter.or(volume), ..Place::default() };
            p.title = numbered(&p.series, "", &p);
            let rest = rest.trim_matches(EDGES);
            if !rest.is_empty() {
                p.title.push_str(&format!(": {rest}"));
            }
            return p;
        }
    }

    // "012.cbz" in a folder named for its series.
    if let Some((.., num)) = found(&NUMBER_ALONE, stem).filter(|_| !YEAR_LIKE.is_match(stem)) {
        let series = folder_series(file);
        if !series.is_empty() {
            let mut p = Place { series, number: num, ..Place::default() };
            p.title = numbered(&p.series, "", &p);
            return p;
        }
    }
    let number = n.index().filter(|_| !n.series.is_empty());
    Place { series: n.series.clone(), number, title: n.title.clone(), ..Place::default() }
}

/// What two names of the same series have in common. A first volume's "v1" is left out,
/// since most names don't have it.
pub fn series_key(name: &str) -> String {
    let name = name.trim().to_lowercase();
    let name = FIRST_VOLUME.replace(&name, "");
    let key: String = name.chars().filter(|c| c.is_alphanumeric()).collect();
    if key.is_empty() { name.into_owned() } else { key }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Deserialize)]
    struct Case {
        name: String,
        kind: String,
        path: String,
        #[serde(default)]
        info: Tagged,
        series: String,
        volume: Option<f64>,
        chapter: Option<f64>,
        number: Option<f64>,
        #[serde(default)]
        special: bool,
        title: String,
    }

    #[derive(Deserialize)]
    struct Keys {
        names: [String; 2],
        same: bool,
    }

    #[derive(Deserialize)]
    struct Spec {
        cases: Vec<Case>,
        keys: Vec<Keys>,
    }

    #[test]
    fn comics_are_placed_as_on_the_server() {
        let spec: Spec = serde_json::from_str(include_str!("../../../design/series-names.json")).unwrap();
        assert!(spec.cases.len() > 20 && !spec.keys.is_empty());
        for c in spec.cases {
            let want = Place {
                series: c.series,
                volume: c.volume,
                chapter: c.chapter,
                number: c.number,
                special: c.special,
                title: c.title,
            };
            assert_eq!(place_comic(&c.kind, &c.path, "", &c.info), want, "{}: {}", c.name, c.path);
        }
        for k in spec.keys {
            assert_eq!(series_key(&k.names[0]) == series_key(&k.names[1]), k.same, "{:?}", k.names);
        }
    }

    #[test]
    fn an_issue_inside_an_archive_goes_by_its_folder() {
        let p = place_comic("comics", "Boxes/Marvel 1964.cbr", "x\\196403 Thor v1 102", &Tagged::default());
        assert_eq!((p.series.as_str(), p.number), ("Thor v1", Some(102.0)));
        let p = place_comic("manga", "Yona.cbz", "Yona/c012", &Tagged::default());
        assert_eq!((p.series.as_str(), p.chapter), ("Yona", Some(12.0)));
    }
}
