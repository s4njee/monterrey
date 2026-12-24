//! EPUB → Readium Web Publication Manifest, positions and library metadata.
//!
//! The manifest must agree with the server's (go-toolkit) so Locators and page
//! numbers match on every device. Four rules found in the D0 spike (ADR 0005):
//!
//! 1. Positions: `ceil(compressed zip entry size / 1024)` per reading-order item,
//!    at least one, or exactly one per fixed-layout spine item.
//! 2. `linear="no"` spine items stay out of the reading order.
//! 3. Contents: the EPUB 3 nav, else the NCX the spine names, else any NCX.
//! 4. XML entities in titles arrive as separate events and must be joined.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::LazyLock;

use encoding_rs::{Encoding, UTF_16BE, UTF_16LE};
use quick_xml::Reader;
use quick_xml::events::Event;
use regex::Regex;
use serde_json::{Value, json};

use crate::archive::{MAX_ENTRY, MAX_MARKUP, Part, Zip};
use crate::images::require_dimensions;
use crate::model::{Credits, SpineItem, TocEntry};
use crate::util::{attrs, encode_href, entity, mime_for, parent_dir, percent_decode, plain_text, resolve};

const MAX_LOCATORS: usize = 100_000;
const MAX_POSITION_STORAGE: usize = 32 << 20;
const MAX_SPINE_TEXT: u64 = 128 << 20;
const MAX_TOC_DEPTH: usize = 64;
const MAX_TOC_ENTRIES: usize = 8192;
const RENDITION: &str = "http://www.idpf.org/vocab/rendition/#";

pub struct Epub {
    path: PathBuf,
    /// Readium Web Publication Manifest.
    pub manifest: Value,
    /// `{total, positions: [Locator]}`, as `~readium/positions.json`.
    pub positions: Value,
    pub meta: Meta,
    /// Every page the spine lists, `linear="no"` too: KOReader numbers them all.
    pub(crate) pages: Vec<String>,
}

/// What the library keeps about an EPUB.
#[derive(Default, Debug)]
pub struct Meta {
    pub title: String,
    pub sort_title: String,
    pub subtitle: String,
    pub authors: Vec<String>,
    pub description: String,
    pub language: String,
    pub publisher: String,
    pub year: Option<i64>,
    pub identifiers: Vec<String>,
    pub credits: Credits,
    pub series: String,
    pub series_index: Option<f64>,
    pub rtl: bool,
    pub fixed_layout: bool,
    /// The cover image's path inside the zip.
    pub cover: Option<String>,
    pub spine: Vec<SpineItem>,
    pub toc: Vec<TocEntry>,
    pub word_count: usize,
    pub page_count: usize,
}

/// Sound and film, as large as the server gives in one piece.
const MAX_SOUND: u64 = 256 << 20;

struct Item {
    href: String,
    media_type: String,
    properties: String,
    /// The id of the SMIL file with its recording (B15.6).
    media_overlay: Option<String>,
}

#[derive(Default)]
struct Package {
    items: HashMap<String, Item>,
    resources: Vec<String>,
    order: Vec<String>,
    listed: Vec<String>,
    page_spread: HashMap<String, &'static str>,
    direction: String,
    ncx_id: Option<String>,
    unique_id: Option<String>,
    version: String,
    prefixes: HashMap<String, String>,
}

/// One element inside `<metadata>`: its name, attributes and text.
struct MetaElement {
    name: String,
    attrs: HashMap<String, String>,
    text: String,
}

impl Epub {
    pub fn open(path: &Path) -> Result<Self, String> {
        let mut zip = Zip::open(path).map_err(|error| match fs::metadata(path) {
            Ok(meta) if meta.len() == 0 => EMPTY.to_string(),
            Ok(_) if error.starts_with("invalid Zip archive") => NOT_EPUB.to_string(),
            _ => error,
        })?;
        if protected(&mut zip)? {
            return Err(PROTECTED.into());
        }
        let opf_path = Self::package_path(&mut zip)?;
        let opf = read_markup(&mut zip, &opf_path)?.ok_or("the package document (OPF) is missing")?;
        let opf_dir = parent_dir(&opf_path);

        let (package, metadata) = read_package(&opf, &opf_dir);
        let Package { items, resources, order, listed, page_spread, direction, ncx_id, unique_id, version, prefixes } =
            package;
        let mut meta = read_metadata(&metadata, &items, unique_id.as_deref());
        let languages: Vec<String> = metadata
            .iter()
            .filter(|e| e.name == "language")
            .map(|e| collapse(&e.text))
            .filter(|l| !l.is_empty())
            .collect();
        meta.rtl = right_to_left(&direction, &languages);
        let global_meta = |namespace, name| {
            metadata.iter().find_map(|e| {
                let (prefix, term) = e.attrs.get("property")?.split_once(':')?;
                let vocabulary = match prefixes.get(prefix) {
                    Some(value) => value.as_str(),
                    None if prefix == "rendition" => RENDITION,
                    None if prefix == "dcterms" => "http://purl.org/dc/terms/",
                    _ => return None,
                };
                (e.name == "meta" && !e.attrs.contains_key("refines") && namespace == vocabulary && name == term)
                    .then_some(e.text.as_str())
            })
        };
        let legacy = version.parse::<f64>().unwrap_or_default() < 3.0;
        let layout = if legacy {
            legacy_fixed_layout(&mut zip)?.then_some("fixed")
        } else {
            match global_meta(RENDITION, "layout") {
                Some("pre-paginated")
                    if global_meta(RENDITION, "flow") == Some("scrolled-continuous")
                        && metadata.iter().any(|e| {
                            e.name == "meta"
                                && e.attrs.get("property").is_some_and(|p| p == "scroll-direction")
                                && !e.attrs.contains_key("refines")
                                && e.text == "ttb"
                        }) =>
                {
                    Some("scrolled")
                }
                Some("pre-paginated") => Some("fixed"),
                Some("roll") => Some("scrolled"),
                _ => None,
            }
        };
        meta.fixed_layout = layout == Some("fixed");
        if meta.title.is_empty() {
            meta.title = path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
        }
        if meta.sort_title.is_empty() {
            meta.sort_title = crate::util::sort_title(&meta.title);
        }

        // The printed page numbers (B4.1). A list that can't be read isn't a reason to refuse the book.
        let mut page_list = Vec::new();
        let nav = items.values().find(|i| i.properties.split_whitespace().any(|p| p == "nav"));
        if let Some(nav) = nav {
            if let Some(text) = read_markup(&mut zip, &nav.href)? {
                meta.toc = nav_list(&text, &parent_dir(&nav.href), "toc")?;
                page_list = nav_list(&text, &parent_dir(&nav.href), "page-list").unwrap_or_default();
            }
        } else if let Some(ncx) = ncx_id
            .and_then(|id| items.get(&id))
            .or_else(|| items.values().find(|i| i.media_type == "application/x-dtbncx+xml"))
            && let Some(text) = read_markup(&mut zip, &ncx.href)?
        {
            meta.toc = ncx_list(&text, &parent_dir(&ncx.href), "navPoint")?;
            page_list = ncx_list(&text, &parent_dir(&ncx.href), "pageTarget").unwrap_or_default();
        }
        let mut targets = HashMap::new();
        fragment_targets(&meta.toc, &mut targets);

        // Reading order, positions, words and where element ids sit in each file.
        let mut reading_order = Vec::new();
        let mut in_order = HashSet::new();
        let mut ids: HashMap<String, HashMap<String, f64>> = HashMap::new();
        let mut position_storage = 0usize;
        let mut spine_text = 0u64;
        for idref in &order {
            let Some(item) = items.get(idref) else { continue };
            // Duplicates stay: go-toolkit keeps a file listed twice in the spine.
            in_order.insert(item.href.clone());
            let positions = if meta.fixed_layout {
                1
            } else {
                let compressed = zip.compressed_size(&item.href);
                usize::try_from(compressed.div_ceil(1024).max(1)).unwrap_or(usize::MAX)
            };
            let href = encode_href(&item.href);
            let per_position = href.len().saturating_add(item.media_type.len()).saturating_add(256);
            position_storage = position_storage.saturating_add(per_position.saturating_mul(positions));
            if meta.page_count.saturating_add(positions) > MAX_LOCATORS || position_storage > MAX_POSITION_STORAGE {
                return Err("This EPUB has too many reading positions to index.".into());
            }
            let text = if matches!(item.media_type.as_str(), "text/html" | "application/xhtml+xml")
                || matches!(mime_for(&item.href), "text/html" | "application/xhtml+xml")
            {
                spine_text = spine_text.saturating_add(zip.size(&item.href));
                if spine_text > MAX_SPINE_TEXT {
                    return Err("This EPUB has more than 128 MiB of reading-order text to index.".into());
                }
                read_markup(&mut zip, &item.href)?.unwrap_or_default()
            } else {
                String::new()
            };
            let words = crate::util::count_words(&text);
            if let Some(wanted) = targets.remove(&item.href) {
                ids.insert(item.href.clone(), id_progressions(&text, &wanted));
            }
            meta.spine.push(SpineItem { href: href.clone(), positions, words });
            meta.word_count += words;
            meta.page_count += positions;
            let mut link = publication_link(item, page_spread.get(idref).copied(), meta.cover.as_deref());
            if let Some(smil) = item.media_overlay.as_ref().and_then(|id| items.get(id)) {
                link["alternate"] = json!([{"href": encode_href(&smil.href), "type": smil.media_type}]);
            }
            reading_order.push(link);
        }
        let total = meta.page_count;
        let mut positions = Vec::with_capacity(total);
        let mut n = 0;
        for (link, item) in reading_order.iter().zip(&meta.spine) {
            for i in 0..item.positions {
                n += 1;
                positions.push(json!({
                    "href": link["href"], "type": link["type"],
                    "locations": {
                        "position": n,
                        "progression": if i == 0 { json!(0) } else { json!(i as f64 / item.positions as f64) },
                        "totalProgression": if n == 1 { json!(0) } else { json!((n - 1) as f64 / total.max(1) as f64) },
                    },
                }));
            }
        }
        let pages = listed
            .iter()
            .filter_map(|id| items.get(id))
            .filter(|i| matches!(i.media_type.as_str(), "application/xhtml+xml" | "text/html"))
            .map(|i| i.href.clone())
            .collect();
        let resources: Vec<Value> = resources
            .iter()
            .filter_map(|id| items.get(id))
            .filter(|i| !in_order.contains(&i.href))
            .map(|i| publication_link(i, None, meta.cover.as_deref()))
            .collect();

        place_fragments(&mut meta.toc, &ids);

        if meta.cover.is_none() {
            meta.cover = first_image(&mut zip, order.first().and_then(|id| items.get(id)))?;
        }

        let mut manifest = json!({
            "@context": "https://readium.org/webpub-manifest/context.jsonld",
            "metadata": {
                "@type": "http://schema.org/Book",
                "conformsTo": "https://readium.org/webpub-manifest/profiles/epub",
                "title": meta.title,
                "author": meta.authors,
                "language": if languages.len() > 1 { json!(languages) } else { json!(meta.language) },
            },
            "links": [{"href": "~readium/positions.json", "type": "application/vnd.readium.position-list+json"}],
            "readingOrder": reading_order,
            "resources": resources,
            "toc": toc_json(&meta.toc),
        });
        if !page_list.is_empty() {
            manifest["pageList"] = toc_json(&page_list);
        }
        // Left out when the book doesn't say, as on the server: the reader then goes by the language.
        if matches!(direction.as_str(), "rtl" | "ltr") {
            manifest["metadata"]["readingProgression"] = json!(direction);
        }
        if let Some(layout) = layout {
            manifest["metadata"]["layout"] = json!(layout);
        }
        if meta.fixed_layout {
            let m = manifest["metadata"].as_object_mut().expect("metadata object");
            // The fixed-layout publication follows the server's RWPM serialization.
            m.remove("@type");
            match meta.authors.as_slice() {
                [] => {
                    m.remove("author");
                }
                [author] => {
                    m.insert("author".into(), json!(author));
                }
                _ => {}
            }
            if meta.language.is_empty() {
                m.remove("language");
            }
            m.insert("numberOfPages".into(), json!(total));
            if !version.is_empty() {
                m.insert("http://www.idpf.org/2007/opf#version".into(), json!(version));
            }
            if let Some(identifier) = meta.identifiers.first() {
                m.insert("identifier".into(), json!(identifier));
            }
            if let Some(modified) = global_meta("http://purl.org/dc/terms/", "modified") {
                m.insert("modified".into(), json!(modified));
            }
            if let Some(spread) = global_meta(RENDITION, "spread") {
                m.insert(format!("{RENDITION}spread"), json!(spread));
            }
        }
        Ok(Self {
            path: path.to_path_buf(),
            manifest,
            positions: json!({"total": total, "positions": positions}),
            meta,
            pages,
        })
    }

    /// A file inside the EPUB by its (decoded) path.
    /// Where the package document is.
    pub(crate) fn package_path(zip: &mut Zip) -> Result<String, String> {
        let container = read_markup(zip, "META-INF/container.xml")?.ok_or("no META-INF/container.xml")?;
        first_attr(&container, b"rootfile", "full-path").ok_or_else(|| "no rootfile in container.xml".into())
    }

    pub fn read(&self, href: &str) -> Result<Option<Vec<u8>>, String> {
        let mime = mime_for(href);
        let is_markup =
            matches!(mime, "text/html" | "application/xhtml+xml" | "application/xml" | "image/svg+xml" | "text/css");
        let limit = match mime {
            _ if is_markup => MAX_MARKUP,
            _ if mime.starts_with("audio/") || mime.starts_with("video/") => MAX_SOUND,
            _ => MAX_ENTRY,
        };
        let data = Zip::open(&self.path)?.read(href, limit)?;
        if let Some(bytes) = &data
            && mime.starts_with("image/")
            && mime != "image/svg+xml"
        {
            require_dimensions(bytes)?;
        }
        Ok(data)
    }

    /// Part of a file inside the EPUB: where it starts, the size of the whole file, and its bytes.
    pub(crate) fn read_part(&self, href: &str, part: Part) -> Result<Option<(u64, u64, Vec<u8>)>, String> {
        crate::archive::read_part(&self.path, href, part)
    }

    /// Reading-order files with their text, for search.
    pub(crate) fn documents(&self) -> Result<impl Iterator<Item = Result<(&str, String), String>>, String> {
        let mut zip = Zip::open(&self.path)?;
        Ok(self.meta.spine.iter().map(move |s| {
            let href = percent_decode(&s.href);
            let text = if mime_for(&href).starts_with("image/") {
                String::new()
            } else {
                read_markup(&mut zip, &href)?.unwrap_or_default()
            };
            Ok((s.href.as_str(), text))
        }))
    }
}

impl Package {
    fn element(&mut self, name: &str, e: &quick_xml::events::BytesStart, opf_dir: &str) {
        let a = attrs(e);
        match name {
            "item" => {
                let (Some(id), Some(href)) = (a.get("id"), a.get("href")) else { return };
                if !self.items.contains_key(id) {
                    self.resources.push(id.clone());
                }
                self.items.insert(
                    id.clone(),
                    Item {
                        href: resolve(opf_dir, href),
                        media_type: a.get("media-type").cloned().unwrap_or_default(),
                        properties: a.get("properties").cloned().unwrap_or_default(),
                        media_overlay: a.get("media-overlay").cloned(),
                    },
                );
            }
            "itemref" => {
                let Some(id) = a.get("idref") else { return };
                self.listed.push(id.clone());
                if a.get("linear").is_none_or(|l| l != "no") {
                    self.order.push(id.clone());
                }
                self.page_spread.remove(id);
                if let Some(properties) = a.get("properties") {
                    for p in properties.split_ascii_whitespace() {
                        let page = match p {
                            "page-spread-left" | "rendition:page-spread-left" => "left",
                            "page-spread-right" | "rendition:page-spread-right" => "right",
                            "rendition:page-spread-center" => "center",
                            _ => continue,
                        };
                        self.page_spread.insert(id.clone(), page);
                    }
                }
            }
            "spine" => {
                self.direction = a.get("page-progression-direction").cloned().unwrap_or_default();
                self.ncx_id = a.get("toc").cloned();
            }
            _ => {}
        }
    }
}

/// Which way the pages go. A book that doesn't say goes by its language, if it has only one:
/// the rule of go-toolkit's EffectiveReadingProgression, which the server uses.
fn right_to_left(direction: &str, languages: &[String]) -> bool {
    match (direction, languages) {
        ("rtl", _) => true,
        ("ltr", _) => false,
        (_, [language]) => {
            let language = language.to_ascii_lowercase();
            matches!(language.as_str(), "zh-hant" | "zh-tw")
                || matches!(language.split('-').next(), Some("ar" | "fa" | "he"))
        }
        _ => false,
    }
}

fn publication_link(item: &Item, page: Option<&str>, cover: Option<&str>) -> Value {
    let mut link = json!({"href": encode_href(&item.href), "type": item.media_type});
    let mut rels = Vec::new();
    let mut contains = Vec::new();
    for p in item.properties.split_ascii_whitespace() {
        match p {
            "nav" => rels.push("contents"),
            "scripted" => contains.push("js"),
            "mathml" | "svg" | "xmp" | "remote-resources" => contains.push(p),
            _ => {}
        }
    }
    if cover == Some(item.href.as_str()) {
        rels.push("cover");
    }
    match rels.as_slice() {
        [] => {}
        [rel] => link["rel"] = json!(rel),
        _ => link["rel"] = json!(rels),
    }
    if let Some(page) = page {
        link["properties"] = json!({"page": page});
    }
    if !contains.is_empty() {
        if link["properties"].is_null() {
            link["properties"] = json!({});
        }
        link["properties"]["contains"] = json!(contains);
    }
    link
}

fn legacy_fixed_layout(zip: &mut Zip) -> Result<bool, String> {
    for path in ["META-INF/com.apple.ibooks.display-options.xml", "META-INF/com.kobobooks.display-options.xml"] {
        if let Some(xml) = read_markup(zip, path)?
            && let Some(fixed) = legacy_display_options(&xml)
        {
            return Ok(fixed);
        }
    }
    Ok(false)
}

fn legacy_display_options(xml: &str) -> Option<bool> {
    let mut reader = Reader::from_str(xml);
    let mut depth = 0;
    let mut root = false;
    let mut platform = None;
    let mut fixed = false;
    loop {
        match reader.read_event().ok()? {
            Event::Start(e) => {
                if depth == 0 {
                    if root {
                        return None;
                    }
                    root = true;
                }
                depth += 1;
                match e.local_name().as_ref() {
                    b"platform" if platform.is_none() => platform = Some(depth),
                    b"option" if platform == Some(depth - 1) => {
                        let named = attrs(&e).get("name").is_some_and(|n| n == "fixed-layout");
                        if named {
                            let value = reader.read_text(e.name()).ok()?;
                            if !value.is_empty() {
                                fixed = value == "true";
                            }
                            depth -= 1;
                        }
                    }
                    _ => {}
                }
            }
            Event::Empty(e) => {
                if depth == 0 {
                    if root {
                        return None;
                    }
                    root = true;
                }
                if e.local_name().as_ref() == b"platform" && platform.is_none() {
                    platform = Some(usize::MAX);
                }
            }
            Event::End(_) => {
                if platform == Some(depth) {
                    platform = Some(usize::MAX);
                }
                depth = depth.checked_sub(1)?;
            }
            Event::Eof => return (root && depth == 0).then_some(fixed),
            _ => {}
        }
    }
}

/// Reads a package document's metadata elements, and the rest of what it lists.
fn read_package(opf: &str, opf_dir: &str) -> (Package, Vec<MetaElement>) {
    let mut package = Package::default();
    let mut metadata: Vec<MetaElement> = Vec::new();
    let mut in_metadata = false;
    let mut open: Option<MetaElement> = None;
    let mut reader = Reader::from_str(opf);
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).into_owned();
                if name == "package" {
                    let a = attrs(&e);
                    package.unique_id = a.get("unique-identifier").cloned();
                    package.version = a.get("version").cloned().unwrap_or_default();
                    if let Some(p) = a.get("prefix") {
                        let mut words = p.split_ascii_whitespace();
                        while let (Some(name), Some(vocabulary)) = (words.next(), words.next()) {
                            if let Some(name) = name.strip_suffix(':') {
                                package.prefixes.insert(name.to_string(), vocabulary.to_string());
                            }
                        }
                    }
                } else if name == "metadata" {
                    in_metadata = true;
                } else if in_metadata {
                    open = Some(MetaElement { name, attrs: attrs(&e), text: String::new() });
                } else {
                    package.element(&name, &e, opf_dir);
                }
            }
            Ok(Event::Empty(e)) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).into_owned();
                if in_metadata {
                    metadata.push(MetaElement { name, attrs: attrs(&e), text: String::new() });
                } else {
                    package.element(&name, &e, opf_dir);
                }
            }
            Ok(Event::Text(t)) => {
                if let Some(m) = open.as_mut() {
                    m.text.push_str(&t.decode().unwrap_or_default());
                }
            }
            Ok(Event::CData(t)) => {
                if let Some(m) = open.as_mut() {
                    m.text.push_str(&String::from_utf8_lossy(&t));
                }
            }
            Ok(Event::GeneralRef(r)) => {
                if let Some(m) = open.as_mut() {
                    m.text.push_str(&entity(&r));
                }
            }
            Ok(Event::End(e)) => {
                if e.local_name().as_ref() == b"metadata" {
                    in_metadata = false;
                } else if let Some(mut m) = open.take() {
                    m.text = m.text.trim().to_string();
                    metadata.push(m);
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    (package, metadata)
}

/// A package document that lies beside a book, as Calibre keeps one: its details, and its
/// metadata elements as (name, scheme or meta name, text or content).
pub(crate) fn loose_package(opf: &str) -> (Meta, Vec<(String, String, String)>) {
    let (package, metadata) = read_package(opf, "");
    let meta = read_metadata(&metadata, &package.items, None);
    let elements = metadata
        .into_iter()
        .map(|mut e| {
            let key = e.attrs.remove("scheme").or_else(|| e.attrs.remove("name")).unwrap_or_default();
            let text = e.attrs.remove("content").unwrap_or(e.text);
            (e.name, key, text)
        })
        .collect();
    (meta, elements)
}

/// Dublin Core and the series/cover conventions (EPUB 3 refines, calibre metas).
fn read_metadata(elements: &[MetaElement], items: &HashMap<String, Item>, unique_id: Option<&str>) -> Meta {
    let mut m = Meta::default();
    // EPUB 3 refinements: "#id" -> property -> value.
    // A property can be refined more than once (a creator with several roles).
    let mut refines: HashMap<String, HashMap<String, Vec<String>>> = HashMap::new();
    for e in elements.iter().filter(|e| e.name == "meta") {
        if let (Some(target), Some(property)) = (e.attrs.get("refines"), e.attrs.get("property")) {
            refines
                .entry(target.trim_start_matches('#').to_string())
                .or_default()
                .entry(property.clone())
                .or_default()
                .push(e.text.clone());
        }
    }
    let all = |e: &MetaElement, property: &str| -> Vec<String> {
        e.attrs.get("id").and_then(|id| refines.get(id)).and_then(|r| r.get(property)).cloned().unwrap_or_default()
    };
    let refined = |e: &MetaElement, property: &str| -> Option<String> { all(e, property).into_iter().next() };

    let mut titles: Vec<(&MetaElement, String)> = Vec::new();
    for e in elements {
        let text = collapse(&e.text);
        match e.name.as_str() {
            "title" if !text.is_empty() => titles.push((e, text)),
            "creator" if !text.is_empty() => {
                // go-toolkit files creators with these roles elsewhere; any other is an author.
                let mut roles = all(e, "role");
                roles.extend(e.attrs.get("role").cloned());
                let elsewhere = ["trl", "edt", "art", "ill", "clr", "nrt", "pbl"];
                if roles.iter().any(|r| r == "aut") || !roles.iter().any(|r| elsewhere.contains(&r.as_str())) {
                    m.authors.push(text.clone());
                }
                credit(&mut m.credits, &roles, &text);
            }
            "contributor" if !text.is_empty() => {
                let mut roles = all(e, "role");
                roles.extend(e.attrs.get("role").cloned());
                credit(&mut m.credits, &roles, &text);
            }
            "subject" if !text.is_empty() && !m.credits.genres.contains(&text) && m.credits.genres.len() < 50 => {
                m.credits.genres.push(text);
            }
            "description" if m.description.is_empty() => m.description = plain_text(&e.text),
            "language" if m.language.is_empty() => m.language = text,
            "publisher" if m.publisher.is_empty() => m.publisher = text,
            "date" if m.year.is_none() => m.year = text.get(..4).and_then(|y| y.parse().ok()),
            "identifier" if !text.is_empty() => {
                // The package's unique identifier comes first, as on the server.
                if unique_id.is_some() && e.attrs.get("id").map(String::as_str) == unique_id {
                    m.identifiers.retain(|i| *i != text);
                    m.identifiers.insert(0, text);
                } else if !m.identifiers.contains(&text) {
                    m.identifiers.push(text);
                }
            }
            "meta" => {
                let name = e.attrs.get("name").map(String::as_str).unwrap_or("");
                let content = e.attrs.get("content").cloned().unwrap_or_default();
                match (name, e.attrs.get("property").map(String::as_str)) {
                    ("cover", _) => {
                        if let Some(item) = items.get(&content).filter(|i| i.media_type.starts_with("image/")) {
                            m.cover.get_or_insert(item.href.clone());
                        }
                    }
                    ("calibre:series", _) if m.series.is_empty() => m.series = content,
                    ("calibre:series_index", _) => m.series_index = m.series_index.or(content.parse().ok()),
                    ("calibre:title_sort", _) => m.sort_title = content,
                    (_, Some("belongs-to-collection")) if m.series.is_empty() && !text.is_empty() => {
                        m.series = text;
                        m.series_index = refined(e, "group-position").and_then(|p| p.parse().ok());
                    }
                    _ => {}
                }
            }
            _ => {}
        }
    }
    // The main title, and a subtitle if the package marks one.
    let kind = |e: &MetaElement| refined(e, "title-type").unwrap_or_default();
    m.title = titles
        .iter()
        .find(|(e, _)| kind(e) == "main")
        .or_else(|| titles.first())
        .map(|(_, t)| t.clone())
        .unwrap_or_default();
    m.subtitle = titles.iter().find(|(e, _)| kind(e) == "subtitle").map(|(_, t)| t.clone()).unwrap_or_default();
    if let Some((e, _)) = titles.iter().find(|(_, t)| *t == m.title)
        && let Some(sort) = refined(e, "file-as")
    {
        m.sort_title = sort;
    }
    if m.series.is_empty() {
        m.series_index = None;
    }
    if let Some(item) = items.values().find(|i| i.properties.split_whitespace().any(|p| p == "cover-image")) {
        m.cover = Some(item.href.clone());
    }
    m
}

/// Files someone under what they did, by their MARC relator codes.
fn credit(credits: &mut Credits, roles: &[String], name: &str) {
    for role in roles {
        let list = match role.as_str() {
            "art" | "ill" => &mut credits.pencillers,
            "clr" => &mut credits.colorists,
            "edt" => &mut credits.editors,
            "trl" => &mut credits.translators,
            _ => continue,
        };
        if !list.iter().any(|had| had == name) {
            list.push(name.to_string());
        }
    }
}

/// The first image the first reading-order document shows (the server's fallback cover).
fn first_image(zip: &mut Zip, first: Option<&Item>) -> Result<Option<String>, String> {
    let Some(item) = first else { return Ok(None) };
    if item.media_type.starts_with("image/") {
        return Ok(Some(item.href.clone()));
    }
    let Some(doc) = read_markup(zip, &item.href)? else { return Ok(None) };
    let dir = parent_dir(&item.href);
    let mut reader = Reader::from_str(&doc);
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) | Ok(Event::Empty(e)) => {
                let a = attrs(&e);
                let src = match e.local_name().as_ref() {
                    b"img" => a.get("src"),
                    b"image" => a.get("href"),
                    _ => None,
                };
                if let Some(src) = src {
                    return Ok(Some(resolve(&dir, src)));
                }
            }
            Ok(Event::Eof) | Err(_) => return Ok(None),
            _ => {}
        }
    }
}

/// Where each element id sits in an XHTML file (0–1 of its bytes). Readium
/// spreads a file's positions evenly over its bytes, so this is also how far
/// through the file's positions the element falls.
fn id_progressions(doc: &str, wanted: &HashSet<String>) -> HashMap<String, f64> {
    let mut out = HashMap::new();
    let bytes = doc.as_bytes();
    let len = bytes.len();
    let mut i = 0;
    while let Some(k) = doc[i..].find("id") {
        let at = i + k;
        i = at + 2;
        if at == 0 || !bytes[at - 1].is_ascii_whitespace() {
            continue;
        }
        let mut j = at + 2;
        while j < len && bytes[j].is_ascii_whitespace() {
            j += 1;
        }
        if j >= len || bytes[j] != b'=' {
            continue;
        }
        j += 1;
        while j < len && bytes[j].is_ascii_whitespace() {
            j += 1;
        }
        if j >= len || (bytes[j] != b'"' && bytes[j] != b'\'') {
            continue;
        }
        let quote = bytes[j];
        let start = j + 1;
        let Some(end) = bytes[start..].iter().position(|b| *b == quote) else { break };
        let id = &doc[start..start + end];
        if wanted.contains(id) {
            out.entry(id.to_string()).or_insert((at - 1) as f64 / len as f64);
        }
        i = start + end;
    }
    out
}

fn fragment_targets(entries: &[TocEntry], targets: &mut HashMap<String, HashSet<String>>) {
    for entry in entries {
        if let Some((file, fragment)) = entry.href.split_once('#')
            && !fragment.is_empty()
        {
            targets.entry(percent_decode(file)).or_default().insert(percent_decode(fragment));
        }
        fragment_targets(&entry.children, targets);
    }
}

fn place_fragments(entries: &mut [TocEntry], ids: &HashMap<String, HashMap<String, f64>>) {
    for e in entries.iter_mut() {
        if let Some((file, fragment)) = e.href.split_once('#')
            && !fragment.is_empty()
        {
            let file = percent_decode(file);
            e.progression = ids.get(&file).and_then(|m| m.get(&percent_decode(fragment))).copied().unwrap_or(0.0);
        }
        place_fragments(&mut e.children, ids);
    }
}

/// Trims and collapses runs of ASCII whitespace (no-break spaces stay, as on the server).
fn collapse(s: &str) -> String {
    s.split(|c: char| c.is_ascii_whitespace()).filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" ")
}

fn toc_json(entries: &[TocEntry]) -> Value {
    Value::Array(
        entries
            .iter()
            .map(|e| {
                let mut v = json!({"href": e.href, "title": e.title});
                if !e.children.is_empty() {
                    v["children"] = toc_json(&e.children);
                }
                v
            })
            .collect(),
    )
}

/// Messages for files that can't be read as EPUBs (backlog-v1.md L7.2).
pub const EMPTY: &str = "This file is empty. Copy the book again.";
pub const NOT_EPUB: &str =
    "This file isn't a readable EPUB. It may be damaged, cut short or another kind of file. Open a complete copy.";
pub const PROTECTED: &str =
    "This book is protected by DRM, and Monterrey doesn't open protected books. Open a copy without DRM.";

/// Whether the container says the book is encrypted with anything but font
/// obfuscation, which only scrambles embedded fonts and is undone as they load.
/// An LCP licence alone also means the book is protected.
fn protected(zip: &mut Zip) -> Result<bool, String> {
    if zip.read("META-INF/license.lcpl", MAX_MARKUP)?.is_some() {
        return Ok(true);
    }
    let Some(xml) = read_markup(zip, "META-INF/encryption.xml")? else {
        return Ok(false);
    };
    const FONTS: [&str; 2] = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"];
    let mut reader = Reader::from_str(&xml);
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) | Ok(Event::Empty(e)) if e.local_name().as_ref() == b"EncryptionMethod" => {
                if attrs(&e).get("Algorithm").is_none_or(|a| !FONTS.contains(&a.as_str())) {
                    return Ok(true);
                }
            }
            Ok(Event::Eof) | Err(_) => return Ok(false),
            _ => {}
        }
    }
}

fn read_markup(zip: &mut Zip, name: &str) -> Result<Option<String>, String> {
    Ok(zip.read(name, MAX_MARKUP)?.map(decode_markup))
}

/// The encoding an XML declaration names.
static DECLARED: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"^\s*<\?xml[^>]*?\sencoding\s*=\s*["']([A-Za-z0-9._:-]+)["']"#).expect("a valid pattern")
});

/// Markup as text. A UTF-16 byte order mark decides, then text that is valid UTF-8 is read as
/// that whatever it says it is, and otherwise the XML declaration decides, its label read as
/// browsers do (ISO-8859-1 means Windows-1252). The rules are the server's
/// (server/internal/rwpm/encoding.go), and design/epub-encodings.json holds both to them.
pub(crate) fn decode_markup(bytes: Vec<u8>) -> String {
    match bytes.as_slice() {
        [0xFF, 0xFE, rest @ ..] => return UTF_16LE.decode_without_bom_handling(rest).0.into_owned(),
        [0xFE, 0xFF, rest @ ..] => return UTF_16BE.decode_without_bom_handling(rest).0.into_owned(),
        _ => {}
    }
    String::from_utf8(bytes).unwrap_or_else(|e| {
        let bytes = e.as_bytes();
        let head = String::from_utf8_lossy(&bytes[..bytes.len().min(1024)]);
        let named = DECLARED
            .captures(&head)
            .and_then(|m| Encoding::for_label(m[1].as_bytes()))
            // A document in UTF-16 can't be read far enough to find that it says so.
            .filter(|named| *named != UTF_16LE && *named != UTF_16BE);
        match named {
            Some(encoding) => encoding.decode_without_bom_handling(bytes).0.into_owned(),
            None => String::from_utf8_lossy(bytes).into_owned(),
        }
    })
}

pub(crate) fn first_attr(xml: &str, tag: &[u8], attr: &str) -> Option<String> {
    let mut reader = Reader::from_str(xml);
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) | Ok(Event::Empty(e)) if e.local_name().as_ref() == tag => {
                return attrs(&e).get(attr).cloned();
            }
            Ok(Event::Eof) | Err(_) => return None,
            _ => {}
        }
    }
}

/// EPUB 3 nav: the list of the `<nav>` whose `epub:type` is `kind`, nested `ol > li > a`.
fn nav_list(xhtml: &str, dir: &str, kind: &str) -> Result<Vec<TocEntry>, String> {
    let mut reader = Reader::from_str(xhtml);
    let mut in_toc = 0usize;
    let mut stack: Vec<Vec<TocEntry>> = Vec::new();
    let mut current: Option<(String, String)> = None;
    let mut entries = 0;
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let name = e.local_name().as_ref().to_vec();
                if name == b"nav" {
                    if in_toc > 0 || attrs(&e).get("type").is_some_and(|t| t.split_whitespace().any(|t| t == kind)) {
                        in_toc += 1;
                    }
                } else if in_toc > 0 {
                    match name.as_slice() {
                        b"ol" => {
                            if stack.len() == MAX_TOC_DEPTH {
                                return Err("This EPUB table of contents is nested too deeply.".into());
                            }
                            stack.push(Vec::new());
                        }
                        b"a" | b"span" => {
                            let href = attrs(&e).get("href").map(|h| resolve(dir, h)).unwrap_or_default();
                            current = Some((href, String::new()));
                        }
                        _ => {}
                    }
                }
            }
            Ok(Event::Text(t)) => {
                if let Some((_, text)) = current.as_mut() {
                    text.push_str(&t.decode().unwrap_or_default());
                }
            }
            Ok(Event::GeneralRef(r)) => {
                if let Some((_, text)) = current.as_mut() {
                    text.push_str(&entity(&r));
                }
            }
            Ok(Event::End(e)) => {
                if in_toc == 0 {
                    continue;
                }
                match e.local_name().as_ref() {
                    b"nav" => {
                        in_toc -= 1;
                        if in_toc == 0 {
                            break;
                        }
                    }
                    b"a" | b"span" => {
                        if let (Some((href, text)), Some(top)) = (current.take(), stack.last_mut()) {
                            entries += 1;
                            if entries > MAX_TOC_ENTRIES {
                                return Err("This EPUB table of contents has too many entries.".into());
                            }
                            let title = collapse(&text);
                            top.push(TocEntry { title, href: encode_href(&href), ..Default::default() });
                        }
                    }
                    b"ol" => {
                        let children = stack.pop().unwrap_or_default();
                        match stack.last_mut().and_then(|top| top.last_mut()) {
                            Some(parent) => parent.children = children,
                            None => return Ok(children),
                        }
                    }
                    _ => {}
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    Ok(stack.into_iter().next().unwrap_or_default())
}

/// EPUB 2 NCX: nested navPoints (or the printed pages' pageTargets) with navLabel/text and content@src.
fn ncx_list(xml: &str, dir: &str, entry: &str) -> Result<Vec<TocEntry>, String> {
    let mut reader = Reader::from_str(xml);
    let mut stack: Vec<(TocEntry, Vec<TocEntry>)> = vec![(TocEntry::default(), Vec::new())];
    let mut in_text = false;
    let mut entries = 0;
    let set_src = |stack: &mut Vec<(TocEntry, Vec<TocEntry>)>, e: &quick_xml::events::BytesStart| {
        if let (Some((entry, _)), Some(src)) = (stack.last_mut(), attrs(e).get("src")) {
            entry.href = encode_href(&resolve(dir, src));
        }
    };
    let append = |stack: &mut Vec<(TocEntry, Vec<TocEntry>)>, piece: &str| {
        if let Some((entry, _)) = stack.last_mut() {
            entry.title.push_str(piece);
        }
    };
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => match e.local_name().as_ref() {
                name if name == entry.as_bytes() => {
                    if stack.len() > MAX_TOC_DEPTH {
                        return Err("This EPUB table of contents is nested too deeply.".into());
                    }
                    entries += 1;
                    if entries > MAX_TOC_ENTRIES {
                        return Err("This EPUB table of contents has too many entries.".into());
                    }
                    stack.push((TocEntry::default(), Vec::new()));
                }
                b"text" if stack.len() > 1 => in_text = true,
                b"content" => set_src(&mut stack, &e),
                _ => {}
            },
            Ok(Event::Empty(e)) if e.local_name().as_ref() == b"content" => set_src(&mut stack, &e),
            Ok(Event::Text(t)) if in_text => append(&mut stack, &t.decode().unwrap_or_default()),
            Ok(Event::GeneralRef(r)) if in_text => append(&mut stack, &entity(&r)),
            Ok(Event::End(e)) => match e.local_name().as_ref() {
                b"text" => in_text = false,
                name if name == entry.as_bytes() && stack.len() > 1 => {
                    let (mut entry, children) = stack.pop().unwrap();
                    entry.title = collapse(&entry.title);
                    entry.children = children;
                    stack.last_mut().unwrap().1.push(entry);
                }
                _ => {}
            },
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    Ok(stack.into_iter().next().map(|(_, c)| c).unwrap_or_default())
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{Engine, engine::general_purpose::STANDARD};

    #[test]
    fn a_book_that_names_no_direction_goes_by_its_only_language() {
        let rtl = |direction: &str, languages: &[&str]| {
            right_to_left(direction, &languages.iter().map(|l| l.to_string()).collect::<Vec<_>>())
        };
        assert!(rtl("rtl", &["en"]) && !rtl("ltr", &["ar"]));
        assert!(rtl("", &["he"]) && rtl("default", &["ar-EG"]) && rtl("", &["zh-Hant"]));
        assert!(!rtl("", &["ja"]) && !rtl("", &["zh"]) && !rtl("", &["ar", "en"]) && !rtl("", &[]));
    }

    #[test]
    fn ids_in_file() {
        let doc = r#"<html><body><h1 id="a">A</h1><p data-id="x" id = 'b'>B</p></body></html>"#;
        let ids = id_progressions(doc, &HashSet::from(["a".into(), "b".into()]));
        assert!(ids["a"] > 0.0 && ids["a"] < ids["b"]);
        assert!(!ids.contains_key("x"));
    }

    #[test]
    fn bounds_navigation_tree_depth_before_building_a_nested_toc() {
        let nested =
            format!("<nav type='toc'>{}{}</nav>", "<ol>".repeat(MAX_TOC_DEPTH + 1), "</ol>".repeat(MAX_TOC_DEPTH + 1));
        assert!(nav_list(&nested, "", "toc").unwrap_err().contains("nested too deeply"));
        let nested = format!("{}{}", "<navPoint>".repeat(MAX_TOC_DEPTH + 1), "</navPoint>".repeat(MAX_TOC_DEPTH + 1));
        assert!(ncx_list(&nested, "", "navPoint").unwrap_err().contains("nested too deeply"));
    }

    #[test]
    fn a_chapter_links_to_its_recording() {
        use std::io::Write;

        let file = std::env::temp_dir().join(format!("cafe-narrated-{}.epub", std::process::id()));
        let mut zip = zip::ZipWriter::new(fs::File::create(&file).unwrap());
        let page = "<html xmlns='http://www.w3.org/1999/xhtml'><body><p id='p1'>One.</p></body></html>";
        for (name, text) in [
            (
                "META-INF/container.xml",
                "<container><rootfiles><rootfile full-path='OEBPS/book.opf'/></rootfiles></container>",
            ),
            (
                "OEBPS/book.opf",
                "<package version='3.0'><metadata><title>Read</title></metadata><manifest>\
                <item id='a' href='a.xhtml' media-type='application/xhtml+xml' media-overlay='s'/>\
                <item id='b' href='b.xhtml' media-type='application/xhtml+xml'/>\
                <item id='s' href='smil/a%20one.smil' media-type='application/smil+xml'/></manifest>\
                <spine><itemref idref='a'/><itemref idref='b'/></spine></package>",
            ),
            ("OEBPS/a.xhtml", page),
            ("OEBPS/b.xhtml", page),
            ("OEBPS/smil/a one.smil", "<smil/>"),
        ] {
            zip.start_file(name, zip::write::SimpleFileOptions::default()).unwrap();
            zip.write_all(text.as_bytes()).unwrap();
        }
        zip.finish().unwrap();
        let book = Epub::open(&file).unwrap();
        let links = json!([{"href": "OEBPS/smil/a%20one.smil", "type": "application/smil+xml"}]);
        assert_eq!(book.manifest["readingOrder"][0]["alternate"], links);
        assert_eq!(book.manifest["readingOrder"][1].get("alternate"), None);
        assert_eq!(book.read("OEBPS/smil/a one.smil").unwrap().as_deref(), Some(&b"<smil/>"[..]));
        fs::remove_file(file).unwrap();
    }

    #[test]
    fn lists_the_printed_pages_of_both_kinds_of_epub() {
        let nav = "<nav epub:type='toc'><ol><li><a href='c.xhtml'>One</a></li></ol></nav>\
            <nav epub:type='page-list'><ol><li><a href='c.xhtml#p1'>iv</a></li><li><a href='c.xhtml#p2'>5</a></li></ol></nav>";
        let ncx = "<ncx><navMap><navPoint><navLabel><text>One</text></navLabel><content src='c.xhtml'/></navPoint></navMap>\
            <pageList><pageTarget value='4'><navLabel><text>iv</text></navLabel><content src='c.xhtml#p1'/></pageTarget>\
            <pageTarget><navLabel><text>5</text></navLabel><content src='c.xhtml#p2'/></pageTarget></pageList></ncx>";
        for (toc, pages) in [
            (nav_list(nav, "t/", "toc"), nav_list(nav, "t/", "page-list")),
            (ncx_list(ncx, "t/", "navPoint"), ncx_list(ncx, "t/", "pageTarget")),
        ] {
            assert_eq!(toc_json(&toc.unwrap()), json!([{"href": "t/c.xhtml", "title": "One"}]));
            let expected = json!([{"href": "t/c.xhtml#p1", "title": "iv"}, {"href": "t/c.xhtml#p2", "title": "5"}]);
            assert_eq!(toc_json(&pages.unwrap()), expected);
        }
    }

    #[test]
    fn reads_details_in_older_encodings() {
        #[derive(serde::Deserialize)]
        struct Case {
            name: String,
            base64: String,
            title: String,
        }
        #[derive(serde::Deserialize)]
        struct Shared {
            cases: Vec<Case>,
        }
        let shared: Shared = serde_json::from_str(include_str!("../../../design/epub-encodings.json")).unwrap();
        for case in shared.cases {
            let text = decode_markup(STANDARD.decode(&case.base64).unwrap());
            let mut reader = Reader::from_str(&text);
            let mut title = None;
            loop {
                match reader.read_event().unwrap() {
                    Event::Text(t) if title.is_none() && !t.trim_ascii().is_empty() => {
                        title = Some(t.decode().unwrap().into_owned());
                    }
                    Event::Eof => break,
                    _ => {}
                }
            }
            assert_eq!(title.as_deref(), Some(case.title.as_str()), "{}", case.name);
        }
    }
}
