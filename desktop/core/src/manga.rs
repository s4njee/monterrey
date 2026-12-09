//! The Manga page (backlog-desktop.md MNG-2 and MNG-4): popular series that
//! publishers offer free, from the curated list in design/manga-free.json, built in.
//! Cards open the series on the publisher's site. Monterrey never downloads or shows
//! their chapters, never scrapes their pages and never calls their APIs.

use std::collections::BTreeSet;
use std::sync::OnceLock;

use serde::Deserialize;
use serde_json::{Value, json};

use crate::api::Response;
use crate::cache::Cache;
use crate::gutenberg_cover::{self, Covers};
use crate::store::Store;

const LIST: &str = include_str!("../../../design/manga-free.json");
/// Covers come only from AniList's image CDN, whatever the list says.
const COVER_PREFIX: &str = "https://s4.anilist.co/file/anilistcdn/media/manga/cover/";

#[derive(Deserialize)]
struct List {
    services: serde_json::Map<String, Value>,
    series: Vec<Series>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Service {
    about: String,
    home: String,
    search: Option<String>,
    regions: Option<Vec<String>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Series {
    title: String,
    publisher: String,
    services: Vec<String>,
    #[serde(default)]
    url: String,
    keep: Option<bool>,
    anilist_id: Option<u32>,
    #[serde(default)]
    anilist_url: String,
    #[serde(default)]
    cover: String,
}

struct Catalog {
    /// Shelf order: each service as it first appears in the series list.
    services: Vec<(String, Service)>,
    series: Vec<Series>,
}

impl Catalog {
    fn parse(text: &str) -> Result<Self, String> {
        let list: List = serde_json::from_str(text).map_err(|e| e.to_string())?;
        let mut services = Vec::new();
        for series in list.series.iter().filter(|s| s.keep != Some(false)) {
            for name in &series.services {
                if services.iter().any(|(known, _)| known == name) {
                    continue;
                }
                let value = list.services.get(name).ok_or_else(|| format!("{}: no service {name}", series.title))?;
                let service: Service = serde_json::from_value(value.clone()).map_err(|e| format!("{name}: {e}"))?;
                services.push((name.clone(), service));
            }
        }
        let series = list.series.into_iter().filter(|s| s.keep != Some(false) && s.anilist_id.is_some()).collect();
        Ok(Self { services, series })
    }

    fn service(&self, name: &str) -> Option<&Service> {
        self.services.iter().find(|(known, _)| known == name).map(|(_, service)| service)
    }

    fn series(&self, id: u32) -> Option<&Series> {
        self.series.iter().find(|s| s.anilist_id == Some(id))
    }

    /// Whether a service offers free chapters in `country` ("" = not chosen).
    fn available(service: &Service, country: &str) -> bool {
        match &service.regions {
            None => true,
            Some(_) if country.is_empty() => true,
            Some(regions) => regions.iter().any(|r| r == country),
        }
    }

    /// The page the reader is sent to: the series on that service when the list
    /// has it, else the service's search for the title, else its front page.
    fn link(&self, id: u32, service: &str) -> Option<String> {
        let series = self.series(id).filter(|s| s.services.iter().any(|name| name == service))?;
        let info = self.service(service)?;
        let url = if https(&series.url) {
            series.url.clone()
        } else if let Some(search) = info.search.as_deref().filter(|s| s.contains("{title}")) {
            search.replace("{title}", &encode(&series.title))
        } else {
            info.home.clone()
        };
        https(&url).then_some(url)
    }
}

fn catalog() -> &'static Catalog {
    static CATALOG: OnceLock<Catalog> = OnceLock::new();
    // The list is checked by the tests below, so a parse failure can't ship.
    CATALOG.get_or_init(|| Catalog::parse(LIST).unwrap_or(Catalog { services: Vec::new(), series: Vec::new() }))
}

fn https(url: &str) -> bool {
    url.strip_prefix("https://").is_some_and(|rest| {
        let host = rest.split(['/', '?', '#']).next().unwrap_or_default();
        !host.is_empty() && !host.contains('@') && url.chars().all(|c| c.is_ascii_graphic())
    })
}

/// Percent-encodes a title for a search address.
fn encode(text: &str) -> String {
    let mut out = String::new();
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-_.~".contains(&byte) {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

/// A country code the reader may pick: two capital letters, or "" to show everything.
pub(crate) fn valid_country(country: &str) -> bool {
    country.is_empty() || (country.len() == 2 && country.bytes().all(|b| b.is_ascii_uppercase()))
}

/// The page that opens a series on its service. `None` unless both are in the list.
pub fn link(id: u32, service: &str) -> Option<String> {
    catalog().link(id, service)
}

pub(crate) struct Manga {
    pub(crate) covers: Covers,
}

impl Default for Manga {
    fn default() -> Self {
        Self { covers: Covers::new("manga-covers") }
    }
}

impl Manga {
    pub(crate) fn listing(&self, store: &Store) -> Response {
        let state = store.manga();
        let list = catalog();
        let country = state.country.as_str();
        let services: Vec<Value> = list
            .services
            .iter()
            .map(|(name, s)| {
                json!({
                    "name": name,
                    "about": s.about,
                    "home": s.home,
                    "regions": s.regions,
                    "available": Catalog::available(s, country),
                })
            })
            .collect();
        let series: Vec<Value> = list
            .series
            .iter()
            .filter_map(|s| {
                let offered: Vec<&String> = s
                    .services
                    .iter()
                    .filter(|name| list.service(name).is_some_and(|info| Catalog::available(info, country)))
                    .collect();
                let id = s.anilist_id?;
                (!offered.is_empty()).then(|| {
                    json!({
                        "id": id,
                        "title": s.title,
                        "publisher": s.publisher,
                        "services": offered,
                        "anilist": s.anilist_url,
                        "cover": s.cover.starts_with(COVER_PREFIX),
                        "followed": state.follows.contains(&id),
                    })
                })
            })
            .collect();
        let countries: BTreeSet<&String> =
            list.services.iter().filter_map(|(_, s)| s.regions.as_ref()).flatten().collect();
        // Newest follow first, for the Following shelf.
        let follows: Vec<u32> = state.follows.iter().rev().copied().filter(|&id| list.series(id).is_some()).collect();
        Response::json(&json!({
            "country": country,
            "countries": countries,
            "follows": follows,
            "services": services,
            "series": series,
        }))
        .no_store()
    }

    pub(crate) fn cover(&self, cache: &Cache, id: u32) -> Response {
        let Some(url) =
            catalog().series(id).map(|s| s.cover.as_str()).filter(|url| url.starts_with(COVER_PREFIX) && https(url))
        else {
            return Response::error(404, "Cover not found.").cached("private, max-age=3600");
        };
        self.covers.get(cache, id.into(), || gutenberg_cover::download(url, true))
    }

    pub(crate) fn set_country(&self, store: &Store, body: Value) -> Response {
        let Some(country) = body.get("country").and_then(Value::as_str).filter(|c| valid_country(c)) else {
            return Response::error(400, "Choose a country.").no_store();
        };
        match store.set_manga_country(country) {
            Ok(()) => self.listing(store),
            Err(e) => Response::error(500, &e).no_store(),
        }
    }

    pub(crate) fn follow(&self, store: &Store, body: Value) -> Response {
        let id = body.get("id").and_then(Value::as_u64).and_then(|id| u32::try_from(id).ok());
        let Some(id) = id.filter(|&id| catalog().series(id).is_some()) else {
            return Response::error(404, "That series isn't on the Manga page.").no_store();
        };
        let follow = body.get("follow").and_then(Value::as_bool).unwrap_or(true);
        match store.follow_manga(id, follow) {
            Ok(()) => self.listing(store),
            Err(e) => Response::error(500, &e).no_store(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The web page's "Somewhere else": only services offered everywhere.
    const ELSEWHERE: &str = "ZZ";

    #[test]
    fn the_built_in_list_is_complete() {
        let list = Catalog::parse(LIST).unwrap();
        assert!(list.series.len() >= 40, "{} series", list.series.len());
        let mut ids = BTreeSet::new();
        for series in &list.series {
            let id = series.anilist_id.unwrap();
            assert!(ids.insert(id), "{} repeats AniList id {id}", series.title);
            assert!(series.cover.starts_with(COVER_PREFIX) && https(&series.cover), "{}: cover", series.title);
            assert!(!series.services.is_empty() && !series.publisher.is_empty(), "{}", series.title);
            for service in &series.services {
                assert!(link(id, service).is_some(), "{} on {service}: no link", series.title);
            }
        }
        for (name, service) in &list.services {
            assert!(https(&service.home), "{name}: home");
            if let Some(search) = &service.search {
                assert!(https(search) && search.contains("{title}"), "{name}: search");
            }
            for region in service.regions.iter().flatten() {
                assert!(valid_country(region) && region != ELSEWHERE, "{name}: {region}");
            }
        }
    }

    #[test]
    fn links_prefer_the_series_page_then_search_then_the_front_page() {
        let list = Catalog::parse(
            r#"{"services": {
                "A": {"about": "", "home": "https://a.example/", "search": "https://a.example/s?q={title}", "regions": ["GB"]},
                "B": {"about": "", "home": "https://b.example/", "search": null, "regions": null}
            }, "series": [
                {"title": "Dr. Stone & Co", "publisher": "P", "services": ["A", "B"], "anilistId": 1, "cover": ""},
                {"title": "Own page", "publisher": "P", "services": ["A"], "url": "https://a.example/own", "anilistId": 2},
                {"title": "Dropped", "publisher": "P", "services": ["A"], "keep": false, "anilistId": 3},
                {"title": "Sneaky", "publisher": "P", "services": ["A"], "url": "javascript:alert(1)", "anilistId": 4}
            ]}"#,
        )
        .unwrap();
        assert_eq!(list.link(1, "A").unwrap(), "https://a.example/s?q=Dr.%20Stone%20%26%20Co");
        assert_eq!(list.link(1, "B").unwrap(), "https://b.example/");
        assert_eq!(list.link(2, "A").unwrap(), "https://a.example/own");
        assert_eq!(list.link(4, "A").unwrap(), "https://a.example/s?q=Sneaky");
        assert!(list.link(2, "B").is_none(), "not offered there");
        assert!(list.link(3, "A").is_none(), "dropped from the list");
        assert!(list.link(9, "A").is_none());
        let (a, b) = (list.service("A").unwrap(), list.service("B").unwrap());
        assert!(Catalog::available(a, "") && Catalog::available(a, "GB"));
        assert!(!Catalog::available(a, "FR") && !Catalog::available(a, ELSEWHERE));
        assert!(Catalog::available(b, "FR"));
    }

    #[test]
    fn country_codes_are_two_capitals() {
        assert!(valid_country("") && valid_country("GB") && valid_country(ELSEWHERE));
        assert!(!valid_country("gb") && !valid_country("GBR") && !valid_country("G1"));
    }
}
