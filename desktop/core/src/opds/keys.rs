//! Catalog addresses that are secrets (B13.1). Kavita puts each reader's key in the
//! address (`/api/opds/<key>`), and other servers put tokens in the query. The full
//! address goes in the OS keychain. Everything the page sees and everything on disk
//! has a stand-in (`__key0__`) where the key was.
//!
//! Any part of an address that isn't an ordinary word for a catalog counts as a key:
//! hiding too much costs nothing, because every stand-in is put back before a request.

use url::Url;

use super::{Feed, Link};

const MARK: &str = "__key";

/// The parts of one catalog's address that are kept out of files, lists and links.
#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Keys(Vec<String>);

/// Whether `word` is a usual part of a catalog address, and so no secret.
fn ordinary(word: &str) -> bool {
    let word = word.to_ascii_lowercase();
    let version = word.strip_prefix('v').unwrap_or(&word);
    word.is_empty()
        || (version.len() <= 4 && version.chars().all(|c| c.is_ascii_digit() || c == '.'))
        || matches!(
            word.as_str(),
            "api"
                | "opds"
                | "opds2"
                | "opds.php"
                | "opds.xml"
                | "opds.json"
                | "ebooks.opds"
                | "catalog"
                | "catalog.xml"
                | "catalog.json"
                | "catalogs"
                | "feed"
                | "feeds"
                | "feed.php"
                | "atom"
                | "atom.xml"
                | "index.php"
                | "index.xml"
                | "root"
                | "root.xml"
                | "public"
                | "library"
                | "libraries"
                | "books"
                | "ebooks"
                | "comics"
                | "manga"
                | "calibre"
                | "calibre-web"
                | "kavita"
                | "komga"
                | "cafe"
                | "monterrey"
        )
}

impl Keys {
    pub(super) fn of(address: &Url) -> Self {
        let mut keys: Vec<String> = Vec::new();
        let path = address.path().split('/');
        let query =
            address.query().unwrap_or_default().split('&').map(|pair| pair.split_once('=').map_or(pair, |p| p.1));
        for part in path.chain(query) {
            if !ordinary(part) && !keys.iter().any(|k| k == part) {
                keys.push(part.to_string());
            }
        }
        Self(keys)
    }

    pub(super) fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// `link` with a stand-in for each key. A stand-in already in the text came from
    /// somewhere else, and is broken so it can't be turned into a key.
    pub(super) fn hide(&self, link: &str) -> String {
        let mut order: Vec<usize> = (0..self.0.len()).collect();
        order.sort_by_key(|&i| std::cmp::Reverse(self.0[i].len()));
        let mut out = link.replace(MARK, "__Key");
        for i in order {
            out = replace_whole(&out, &self.0[i], &format!("{MARK}{i}__"));
        }
        out
    }

    /// `link` with its keys back in place.
    pub(super) fn show(&self, link: &str) -> String {
        let mut out = link.to_string();
        for (i, key) in self.0.iter().enumerate() {
            out = out.replace(&format!("{MARK}{i}__"), key);
        }
        out
    }

    /// Text shown to the reader: a key in it is taken out. Short parts are left, since
    /// they're also ordinary words.
    fn scrub(&self, text: &mut String) {
        for key in self.0.iter().filter(|k| k.len() >= 12) {
            if text.contains(key.as_str()) {
                *text = text.replace(key.as_str(), "…");
            }
        }
    }

    pub(super) fn hide_feed(&self, feed: &mut Feed) {
        let link = |href: &mut String| *href = self.hide(href);
        let optional = |href: &mut Option<String>| {
            if let Some(href) = href {
                *href = self.hide(href);
            }
        };
        let place = |place: &mut Link| {
            link(&mut place.href);
            self.scrub(&mut place.title);
            self.scrub(&mut place.about);
        };
        link(&mut feed.url);
        self.scrub(&mut feed.title);
        optional(&mut feed.next);
        optional(&mut feed.previous);
        optional(&mut feed.search);
        feed.navigation.iter_mut().for_each(place);
        for facet in &mut feed.facets {
            self.scrub(&mut facet.title);
            facet.links.iter_mut().for_each(place);
        }
        for group in &mut feed.groups {
            self.scrub(&mut group.title);
            optional(&mut group.href);
            group.navigation.iter_mut().for_each(place);
        }
        for entry in feed.entries.iter_mut().chain(feed.groups.iter_mut().flat_map(|g| &mut g.entries)) {
            for text in [&mut entry.id, &mut entry.title, &mut entry.summary] {
                self.scrub(text);
            }
            optional(&mut entry.cover);
            optional(&mut entry.open);
            entry.related.iter_mut().for_each(place);
            for format in &mut entry.formats {
                link(&mut format.href);
                self.scrub(&mut format.label);
            }
            if let Some(pages) = &mut entry.pages {
                link(&mut pages.href);
            }
        }
    }
}

/// Replaces `key` where it stands alone, not inside a longer word.
fn replace_whole(text: &str, key: &str, with: &str) -> String {
    let inside = |c: char| c.is_ascii_alphanumeric() || matches!(c, '-' | '_');
    let mut out = String::with_capacity(text.len());
    let mut from = 0;
    for (at, found) in text.match_indices(key) {
        let before = text[..at].chars().next_back().is_some_and(inside);
        let after = text[at + found.len()..].chars().next().is_some_and(inside);
        if !before && !after {
            out.push_str(&text[from..at]);
            out.push_str(with);
            from = at + found.len();
        }
    }
    out.push_str(&text[from..]);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn keys(address: &str) -> Keys {
        Keys::of(&Url::parse(address).unwrap())
    }

    #[test]
    fn ordinary_addresses_have_no_keys() {
        for address in [
            "https://www.gutenberg.org/ebooks.opds/",
            "https://standardebooks.org/feeds/opds",
            "http://192.168.1.20:25600/opds/v1.2/catalog",
            "http://192.168.1.20:8080/opds",
            "https://books.example.org/opds/v2/",
        ] {
            assert!(keys(address).is_empty(), "{address}");
        }
    }

    #[test]
    fn keys_in_paths_and_queries_are_hidden_and_put_back() {
        let kavita = keys("http://nas.local:5000/api/opds/1f0c-9a7e");
        let link = "http://nas.local:5000/api/image/cover?chapterId=17&apiKey=1f0c-9a7e";
        assert_eq!(kavita.hide(link), "http://nas.local:5000/api/image/cover?chapterId=17&apiKey=__key0__");
        assert_eq!(kavita.show(&kavita.hide(link)), link);
        let query = keys("https://x.org/opds?token=s3cret&lang=2");
        assert_eq!(query.hide("https://x.org/opds/new?token=s3cret"), "https://x.org/opds/new?token=__key0__");
        // A part of a longer word isn't the key.
        assert_eq!(query.hide("https://x.org/s3cretary"), "https://x.org/s3cretary");
    }

    #[test]
    fn a_feed_cannot_ask_for_the_key() {
        let kavita = keys("http://nas.local:5000/api/opds/1f0c-9a7e");
        let hostile = "https://elsewhere.example/__key0__";
        assert!(!kavita.show(&kavita.hide(hostile)).contains("1f0c-9a7e"));
    }
}
