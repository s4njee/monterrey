//! Turns plain text, Markdown and web pages into EPUBs with chapters (backlog B11.5).
//!
//! The rules are the server's (server/internal/textbook); design/text-books.json has
//! cases both must answer alike. The same file always gives the same EPUB, because
//! places and highlights point into it.

mod markdown;

use std::collections::HashMap;
use std::io::{Seek, Write};
use std::path::Path;
use std::sync::LazyLock;

use base64::Engine;
use dom_query::{Document, NodeRef};
use regex::{Captures, Regex};
use zip::write::SimpleFileOptions;

use markdown::blank;

/// Changes when the EPUBs made from the same file change.
pub const VERSION: u64 = 1;
const MAX_BYTES: usize = 32 << 20;
const MAX_IMAGE: usize = 32 << 20;
/// About how much one file of the EPUB holds: readers lay out a file at a time.
const FILE_BYTES: usize = 200 << 10;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Text,
    Markdown,
    Html,
}

pub fn kind_of(name: &str) -> Option<Kind> {
    match Path::new(name).extension()?.to_string_lossy().to_lowercase().as_str() {
        "txt" | "text" => Some(Kind::Text),
        "md" | "markdown" => Some(Kind::Markdown),
        "html" | "htm" | "xhtml" => Some(Kind::Html),
        _ => None,
    }
}

#[derive(Default, Debug)]
pub struct TextBook {
    pub title: String,
    pub author: String,
    pub language: String,
    pub chapters: Vec<Chapter>,
    pub images: Vec<Picture>,
}

/// One file of the EPUB. One without a title goes on from the one before, which was
/// too long for a single file.
#[derive(Debug)]
pub struct Chapter {
    pub title: String,
    pub html: String,
}

#[derive(Debug)]
pub struct Picture {
    pub name: String,
    pub media_type: &'static str,
    pub data: Vec<u8>,
}

/// Reads a picture the text names by a path relative to its own folder.
pub type Load<'a> = &'a dyn Fn(&str) -> Option<Vec<u8>>;

/// A paragraph, heading, list, table and so on, as XHTML.
#[derive(Default)]
struct Block {
    html: String,
    /// Of a heading; 0 for the rest.
    level: usize,
    text: String,
}

impl Block {
    fn anchor(&self) -> bool {
        self.html.ends_with("></div>")
    }
}

/// Reads a file. `name` is its file name.
pub fn read(name: &str, data: &[u8], load: Load) -> Result<TextBook, String> {
    if data.len() > MAX_BYTES {
        return Err("The text is larger than 32 MB.".into());
    }
    let kind = kind_of(name).ok_or("This isn’t a text, Markdown or HTML file.")?;
    let mut b = TextBook::default();
    let blocks = match kind {
        Kind::Text => b.plain(&decode(data)),
        Kind::Markdown => {
            let src = decode(data);
            let src = b.front_matter(&src);
            b.page(&markdown::html(src), load)
        }
        Kind::Html => b.page(&decode_html(data), load),
    };
    if blocks.is_empty() {
        return Err("The file has no text.".into());
    }
    if b.title.is_empty()
        && kind != Kind::Text
        && let Some(first) = blocks.iter().find(|bl| bl.level > 0).filter(|bl| bl.level == 1)
    {
        b.title = first.text.clone();
    }
    if b.title.is_empty() {
        let stem = name.rsplit_once('.').map_or(name, |(stem, _)| stem);
        b.title = stem.replace('_', " ").trim().to_owned();
    }
    b.split(blocks, (kind == Kind::Text).then_some(1));
    Ok(b)
}

fn lines_only(s: &str) -> String {
    s.replace("\r\n", "\n").replace('\r', "\n")
}

/// Text as UTF-8 or UTF-16, or as Windows-1252 when it is neither.
fn decode(data: &[u8]) -> String {
    let units = |of: fn([u8; 2]) -> u16| {
        String::from_utf16_lossy(&data[2..].as_chunks::<2>().0.iter().map(|c| of(*c)).collect::<Vec<_>>())
    };
    let s = match data {
        [0xFF, 0xFE, ..] => units(u16::from_le_bytes),
        [0xFE, 0xFF, ..] => units(u16::from_be_bytes),
        _ => match std::str::from_utf8(data) {
            Ok(s) => s.strip_prefix('\u{feff}').unwrap_or(s).to_owned(),
            Err(_) => encoding_rs::WINDOWS_1252.decode_without_bom_handling(data).0.into_owned(),
        },
    };
    lines_only(&s)
}

static CHARSET: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"(?i)<meta[^>]*charset\s*=\s*["']?\s*([a-z0-9_:-]+)"#).expect("a valid pattern"));

/// Also goes by the encoding a page names.
fn decode_html(data: &[u8]) -> String {
    if std::str::from_utf8(data).is_err() && !matches!(data, [0xFF, 0xFE, ..] | [0xFE, 0xFF, ..]) {
        let head = String::from_utf8_lossy(&data[..data.len().min(1024)]);
        if let Some(encoding) = CHARSET.captures(&head).and_then(|m| encoding_rs::Encoding::for_label(m[1].as_bytes()))
        {
            return lines_only(&encoding.decode_without_bom_handling(data).0);
        }
    }
    decode(data)
}

/// Text for XHTML, without the characters XML can't hold.
fn escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\t' | '\n' => out.push(c),
            '\0'..='\x1f' | '\x7f' | '\u{fffe}' | '\u{ffff}' => {}
            _ => out.push(c),
        }
    }
    out
}

// --- plain text ----------------------------------------------------------------------

static HEADINGS: LazyLock<[Regex; 3]> = LazyLock::new(|| {
    const WORDS: &str = "one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|(?:twenty|thirty|forty|fifty|sixty)(?:[- ](?:one|two|three|four|five|six|seven|eight|nine))?|the first|the second|the third|the last";
    [
        format!(
            r"(?i)^(?:chapter|part|book|volume|section|act|scene|canto|letter|stave|episode)\s+(?:the\s+)?(?:[0-9]{{1,4}}|[ivxlcdm]{{1,8}}|{WORDS})(?:$|[\s.:,;)\]–—-].*$)"
        ),
        r"(?i)^(?:prologue|epilogue|introduction|preface|foreword|afterword|conclusion|interlude|appendix(?:\s+[0-9a-z]{1,3})?)(?:$|[.:–—-].*$)".into(),
        r"^第\s*[0-9０-９零〇一二三四五六七八九十百千两]+\s*[章回卷节節部話话].*$".into(),
    ]
    .map(|p| Regex::new(&p).expect("a valid pattern"))
});
static BARE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(?:[0-9]{1,3}|[IVXLC]{1,7})\.?$").expect("a valid pattern"));
static CREDIT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(Title|Author|Language):\s+(.+)$").expect("a valid pattern"));

fn heading(s: &str) -> bool {
    s.chars().count() <= 80 && HEADINGS.iter().any(|h| h.is_match(s))
}

fn titled(p: &[&str]) -> bool {
    p.len() <= 2 && heading(p[0]) && (p.len() == 1 || !heading(p[1]) && p[1].chars().count() <= 60)
}

fn numbered(p: &[&str]) -> bool {
    p.len() == 1 && BARE.is_match(p[0])
}

impl TextBook {
    fn plain(&mut self, s: &str) -> Vec<Block> {
        let s = s.replace('\x0c', "\n\n");
        let lines: Vec<&str> = s.split('\n').collect();
        for l in lines.iter().take(60) {
            // Project Gutenberg's texts say what they are at the top.
            if let Some(m) = CREDIT.captures(l.trim()) {
                match &m[1] {
                    "Title" if self.title.is_empty() => self.title = m[2].trim().to_owned(),
                    "Author" if self.author.is_empty() => self.author = m[2].trim().to_owned(),
                    _ => {}
                }
            }
        }
        // Without empty lines between them, each line is a paragraph.
        let gaps = lines.iter().filter(|l| blank(l)).count();
        let full = lines.len() - gaps;
        let each = full > 20 && gaps * 20 < full;
        let paras: Vec<Vec<&str>> = lines
            .split(|l| blank(l))
            .filter(|p| !p.is_empty())
            .flat_map(|p| {
                let p: Vec<&str> = p.iter().map(|l| l.trim()).collect();
                if each { p.into_iter().map(|l| vec![l]).collect() } else { vec![p] }
            })
            .collect();

        // Some books number their chapters and no more.
        let by_number = !paras.iter().any(|p| titled(p)) && paras.iter().filter(|p| numbered(p)).count() >= 3;
        let is_heading = if by_number { numbered } else { titled };
        let joined = |p: &[&str], sep: &str| p.iter().map(|l| escape(l)).collect::<Vec<_>>().join(sep);
        paras
            .iter()
            .map(|p| {
                if is_heading(p) {
                    let mut text = p[0].to_owned();
                    if let Some(more) = p.get(1) {
                        text.push_str(if text.ends_with(['.', ':']) { " " } else { ": " });
                        text.push_str(more);
                    }
                    return Block { html: format!("<h2>{}</h2>", joined(p, "<br/>")), level: 1, text };
                }
                // Lines cut to a width are one paragraph; short ones are verse, or a list.
                let verse = p[..p.len() - 1].iter().any(|l| l.chars().count() < 45);
                Block { html: format!("<p>{}</p>", joined(p, if verse { "<br/>" } else { " " })), ..Block::default() }
            })
            .collect()
    }

    /// Takes the title and author from the --- block some Markdown starts with.
    fn front_matter<'a>(&mut self, s: &'a str) -> &'a str {
        let Some((head, body)) = s.strip_prefix("---\n").and_then(|rest| rest.split_once("\n---\n")) else { return s };
        for l in head.split('\n') {
            let Some((key, value)) = l.split_once(':') else { continue };
            let value = value.trim().trim_matches(['"', '\'']);
            if value.is_empty() {
                continue;
            }
            match key.trim().to_lowercase().as_str() {
                "title" => self.title = value.to_owned(),
                "author" => self.author = value.to_owned(),
                "lang" | "language" => self.language = value.to_owned(),
                _ => {}
            }
        }
        body
    }
}

// --- web pages -----------------------------------------------------------------------

#[derive(Clone, Copy, PartialEq, Eq)]
enum Tag {
    Inline,
    Block,
    Container,
    Dropped,
    /// Kept only within the block it belongs to.
    Inside,
    Unknown,
}

fn tag_kind(name: &str) -> Tag {
    match name {
        "a" | "em" | "strong" | "b" | "i" | "u" | "s" | "del" | "ins" | "sub" | "sup" | "code" | "small" | "mark"
        | "q" | "cite" | "abbr" | "kbd" | "samp" | "var" | "br" | "img" | "ruby" | "rt" | "rp" | "bdi" | "bdo"
        | "wbr" => Tag::Inline,
        "p" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "blockquote" | "ul" | "ol" | "dl" | "pre" | "table"
        | "figure" | "hr" => Tag::Block,
        "html" | "body" | "div" | "section" | "article" | "main" | "header" | "footer" | "aside" | "center"
        | "form" | "fieldset" | "details" | "summary" | "hgroup" | "address" => Tag::Container,
        "head" | "script" | "style" | "template" | "noscript" | "iframe" | "object" | "embed" | "svg" | "math"
        | "canvas" | "video" | "audio" | "button" | "input" | "select" | "textarea" | "nav" | "link" | "meta"
        | "dialog" | "title" | "map" | "area" => Tag::Dropped,
        "li" | "dt" | "dd" | "thead" | "tbody" | "tfoot" | "tr" | "td" | "th" | "caption" | "figcaption" => Tag::Inside,
        _ => Tag::Unknown,
    }
}

fn name_of(n: &NodeRef) -> String {
    n.node_name().map(|name| name.to_string()).unwrap_or_default()
}

fn attr(n: &NodeRef, key: &str) -> String {
    n.attr(key).map(|v| v.to_string()).unwrap_or_default()
}

/// What an element says, on one line.
fn text_of(n: &NodeRef) -> String {
    let mut out = String::new();
    for d in n.descendants_it() {
        if d.is_text() {
            out.push_str(&d.text());
        } else if d.is_element() && name_of(&d) == "br" {
            out.push(' ');
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

struct Page<'a> {
    book: &'a mut TextBook,
    load: Load<'a>,
    /// Pictures' names by address; empty for one that can't be had.
    pictures: HashMap<String, String>,
    blocks: Vec<Block>,
    /// Text outside any paragraph.
    line: String,
}

impl TextBook {
    /// Reads a web page's text. A page that marks its main part is only that part.
    fn page(&mut self, src: &str, load: Load) -> Vec<Block> {
        let doc = Document::from(src);
        let (mut mains, mut articles, mut body) = (Vec::new(), Vec::new(), None);
        for n in doc.root().descendants() {
            if !n.is_element() {
                continue;
            }
            match name_of(&n).as_str() {
                "html" if self.language.is_empty() => self.language = attr(&n, "lang"),
                "title" if self.title.is_empty() && n.parent().is_some_and(|p| name_of(&p) == "head") => {
                    self.title = text_of(&n);
                }
                "meta" if self.author.is_empty() && attr(&n, "name").eq_ignore_ascii_case("author") => {
                    self.author = attr(&n, "content").trim().to_owned();
                }
                "body" => body = Some(n),
                "main" => mains.push(n),
                "article" => articles.push(n),
                _ => {}
            }
        }
        let root = match (mains.as_slice(), articles.as_slice()) {
            ([main], _) => Some(*main),
            (_, [article]) => Some(*article),
            _ => body,
        };
        let Some(root) = root else { return Vec::new() };
        let mut p = Page { book: self, load, pictures: HashMap::new(), blocks: Vec::new(), line: String::new() };
        p.flatten(&root);
        p.flush();
        p.blocks
    }
}

impl Page<'_> {
    fn flush(&mut self) {
        let line = std::mem::take(&mut self.line);
        let line = line.trim();
        if !line.is_empty() {
            self.blocks.push(Block { html: format!("<p>{line}</p>"), ..Block::default() });
        }
    }

    /// Takes the paragraphs out of the containers around them.
    fn flatten(&mut self, n: &NodeRef) {
        for c in n.children() {
            if c.is_text() {
                self.line.push_str(&escape(&c.text()));
                continue;
            }
            if !c.is_element() {
                continue;
            }
            let name = name_of(&c);
            match tag_kind(&name) {
                Tag::Dropped => {}
                Tag::Inline => {
                    let mut line = std::mem::take(&mut self.line);
                    self.render(&mut line, &c);
                    self.line = line;
                }
                Tag::Block => {
                    self.flush();
                    let mut b = Block::default();
                    self.render(&mut b.html, &c);
                    let level = name.strip_prefix('h').and_then(|l| l.parse::<usize>().ok());
                    if let Some(level) = level {
                        b.text = text_of(&c);
                        if !b.text.is_empty() {
                            b.level = level;
                        } else if !b.html.contains("<img") {
                            continue;
                        }
                    } else if name == "p"
                        && text_of(&c).is_empty()
                        && !b.html.contains("<img")
                        && attr(&c, "id").is_empty()
                    {
                        continue; // spacing
                    }
                    self.blocks.push(b);
                }
                Tag::Container => {
                    self.flush();
                    let id = attr(&c, "id");
                    if !id.is_empty() {
                        self.blocks
                            .push(Block { html: format!("<div id=\"{}\"></div>", escape(&id)), ..Block::default() });
                    }
                    self.flatten(&c);
                    self.flush();
                }
                // span, font and tags nobody knows
                Tag::Inside | Tag::Unknown => self.flatten(&c),
            }
        }
    }

    fn render(&mut self, out: &mut String, n: &NodeRef) {
        if n.is_text() {
            out.push_str(&escape(&n.text()));
            return;
        }
        if !n.is_element() {
            return;
        }
        let name = name_of(n);
        let mut tag = match name.as_str() {
            "strike" => "s",
            "tt" => "code",
            name => name,
        };
        let kind = tag_kind(tag);
        match kind {
            Tag::Dropped => return,
            Tag::Container => tag = "div",
            _ => {}
        }
        if tag == "img" {
            self.picture(out, n);
            return;
        }
        let keep = kind != Tag::Unknown;
        if keep {
            out.push('<');
            out.push_str(tag);
            for key in ["id", "lang", "dir", "title", "href", "colspan", "rowspan", "start"] {
                let v = attr(n, key);
                let fits = match key {
                    "href" => tag == "a" && linked(&v),
                    "colspan" | "rowspan" => (tag == "td" || tag == "th") && number(&v),
                    "start" => tag == "ol" && number(&v),
                    _ => true,
                };
                if fits && !v.is_empty() {
                    out.push_str(&format!(" {key}=\"{}\"", escape(&v)));
                }
            }
            if matches!(tag, "br" | "hr" | "wbr") {
                out.push_str("/>");
                return;
            }
            out.push('>');
        }
        for c in n.children() {
            self.render(out, &c);
        }
        if keep {
            out.push_str(&format!("</{tag}>"));
        }
    }

    /// An image that comes with the text, or what it shows when it doesn't.
    fn picture(&mut self, out: &mut String, n: &NodeRef) {
        let (src, alt) = (attr(n, "src"), attr(n, "alt"));
        let alt = alt.trim();
        if !self.pictures.contains_key(&src) {
            let mut name = String::new();
            if let Some(data) = self.fetch(&src)
                && let Some((ext, media_type)) = image_type(&data)
            {
                name = format!("images/{}.{ext}", self.book.images.len() + 1);
                self.book.images.push(Picture { name: name.clone(), media_type, data });
            }
            self.pictures.insert(src.clone(), name);
        }
        let name = &self.pictures[&src];
        if !name.is_empty() {
            out.push_str(&format!("<img src=\"{name}\" alt=\"{}\"/>", escape(alt)));
        } else if !alt.is_empty() {
            out.push_str(&format!("[{}]", escape(alt)));
        }
    }

    fn fetch(&self, src: &str) -> Option<Vec<u8>> {
        if let Some(rest) = src.strip_prefix("data:") {
            let (head, body) = rest.split_once(',')?;
            head.strip_suffix(";base64")?;
            let body: String = body.split_whitespace().collect();
            return base64::engine::general_purpose::STANDARD.decode(body).ok();
        }
        let path = src.split(['?', '#']).next().unwrap_or(src);
        let path = crate::util::percent_decode(path).replace('\\', "/");
        // Only from the text's own folder and those in it.
        if path.is_empty() || path.starts_with('/') || path.split('/').next().is_some_and(|first| first.contains(':')) {
            return None;
        }
        let mut parts: Vec<&str> = Vec::new();
        for part in path.split('/') {
            match part {
                "" | "." => {}
                ".." => {
                    parts.pop()?;
                }
                part => parts.push(part),
            }
        }
        (self.load)(&parts.join("/")).filter(|data| data.len() <= MAX_IMAGE)
    }
}

fn number(v: &str) -> bool {
    !v.starts_with('+') && v.parse::<u16>().is_ok()
}

fn linked(href: &str) -> bool {
    let l = href.to_lowercase();
    ["http://", "https://", "mailto:"].iter().any(|s| l.starts_with(s)) || l.len() > 1 && l.starts_with('#')
}

fn image_type(data: &[u8]) -> Option<(&'static str, &'static str)> {
    match data {
        [0xFF, 0xD8, 0xFF, ..] => Some(("jpg", "image/jpeg")),
        [0x89, b'P', b'N', b'G', b'\r', b'\n', 0x1a, b'\n', ..] => Some(("png", "image/png")),
        [b'G', b'I', b'F', b'8', ..] => Some(("gif", "image/gif")),
        [b'R', b'I', b'F', b'F', _, _, _, _, b'W', b'E', b'B', b'P', _, ..] => Some(("webp", "image/webp")),
        _ => None,
    }
}

// --- chapters ------------------------------------------------------------------------

static ID: LazyLock<Regex> = LazyLock::new(|| Regex::new(r#" id="([^"]*)""#).expect("a valid pattern"));
static HREF: LazyLock<Regex> = LazyLock::new(|| Regex::new(r##" href="#([^"]*)""##).expect("a valid pattern"));

pub fn chapter_file(i: usize) -> String {
    format!("c{}.xhtml", i + 1)
}

impl TextBook {
    /// Makes chapters of the blocks: at the highest level of heading there are two or more of.
    fn split(&mut self, blocks: Vec<Block>, level: Option<usize>) {
        let level = level
            .or_else(|| (1..=3).find(|l| blocks.iter().filter(|b| b.level == *l).count() >= 2))
            .unwrap_or(usize::MAX);
        let mut chapters: Vec<Vec<Block>> = Vec::new();
        let mut now: Vec<Block> = Vec::new();
        for b in blocks {
            // Headings alone go with what follows them.
            if b.level == level && now.iter().any(|n| n.level == 0 && !n.anchor()) {
                chapters.push(std::mem::take(&mut now));
            }
            now.push(b);
        }
        chapters.push(now);

        for (i, c) in chapters.iter().enumerate() {
            let mut title = String::new();
            let mut run = 0;
            for b in c {
                if b.level == 0 {
                    if b.anchor() {
                        continue;
                    }
                    break;
                }
                run += 1;
                if run == 2 && c.len() > 2 && title.chars().count() + b.text.chars().count() <= 80 {
                    title = format!("{title} – {}", b.text);
                } else {
                    title = b.text.clone(); // a contents list ends with the chapter it leads to
                }
            }
            if title.is_empty()
                && i > 0
                && let Some(b) = c.iter().find(|b| b.level > 0)
            {
                title = b.text.clone();
            }
            if title.is_empty() {
                title = self.title.clone();
            }
            let mut html = String::new();
            for b in c {
                if !html.is_empty() && html.len() + b.html.len() > FILE_BYTES {
                    self.chapters.push(Chapter { title: std::mem::take(&mut title), html: std::mem::take(&mut html) });
                }
                html.push_str(&b.html);
                html.push('\n');
            }
            self.chapters.push(Chapter { title, html });
        }

        // Links within the text may lead to another file now, and to nothing at all.
        let mut files: HashMap<String, usize> = HashMap::new();
        for (i, c) in self.chapters.iter_mut().enumerate() {
            c.html = ID
                .replace_all(&c.html, |m: &Captures| {
                    if files.contains_key(&m[1]) || m[1].contains([' ', '\t', '\n']) {
                        return String::new();
                    }
                    files.insert(m[1].to_owned(), i);
                    m[0].to_owned()
                })
                .into_owned();
        }
        for (i, c) in self.chapters.iter_mut().enumerate() {
            c.html = HREF
                .replace_all(&c.html, |m: &Captures| match files.get(&m[1]) {
                    None => String::new(),
                    Some(to) if *to == i => m[0].to_owned(),
                    Some(to) => format!(" href=\"{}#{}\"", chapter_file(*to), &m[1]),
                })
                .into_owned();
        }
    }

    /// Writes the book as an EPUB 3. `id` names it for good.
    pub fn write_epub(&self, w: impl Write + Seek, id: &str) -> Result<(), String> {
        let (mut manifest, mut spine, mut nav) = (String::new(), String::new(), String::new());
        for (i, c) in self.chapters.iter().enumerate() {
            let (n, file) = (i + 1, chapter_file(i));
            manifest
                .push_str(&format!("    <item id=\"c{n}\" href=\"{file}\" media-type=\"application/xhtml+xml\"/>\n"));
            spine.push_str(&format!("    <itemref idref=\"c{n}\"/>\n"));
            if !c.title.is_empty() {
                nav.push_str(&format!("<li><a href=\"{file}\">{}</a></li>\n", escape(&c.title)));
            }
        }
        for (i, img) in self.images.iter().enumerate() {
            manifest.push_str(&format!(
                "    <item id=\"i{}\" href=\"{}\" media-type=\"{}\"/>\n",
                i + 1,
                img.name,
                img.media_type
            ));
        }
        let title = escape(&self.title);
        let lang = escape(&self.language);
        let (lang_attr, lang) = if lang.is_empty() {
            (String::new(), "und".to_owned())
        } else {
            (format!(" lang=\"{lang}\" xml:lang=\"{lang}\""), lang)
        };
        let creator = if self.author.is_empty() {
            String::new()
        } else {
            format!("    <dc:creator>{}</dc:creator>\n", escape(&self.author))
        };
        let opf = format!(
            r#"<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="id">{}</dc:identifier>
    <dc:title>{title}</dc:title>
{creator}    <dc:language>{lang}</dc:language>
    <meta property="dcterms:modified">2000-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="css" href="style.css" media-type="text/css"/>
{manifest}  </manifest>
  <spine>
{spine}  </spine>
</package>
"#,
            escape(id)
        );
        let page = |attrs: &str, title: &str, link: &str, body: &str| {
            format!(
                "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"{attrs}>\n<head><title>{title}</title>{link}</head>\n<body>\n{body}</body>\n</html>\n"
            )
        };
        let contents = page(
            &format!(" xmlns:epub=\"http://www.idpf.org/2007/ops\"{lang_attr}"),
            &title,
            "",
            &format!("<nav epub:type=\"toc\"><ol>\n{nav}</ol></nav>\n"),
        );

        let mut z = zip::ZipWriter::new(w);
        let mut put = |name: &str, method, data: &[u8]| -> Result<(), String> {
            // No date: the same book is the same file.
            let options =
                SimpleFileOptions::default().compression_method(method).last_modified_time(zip::DateTime::default());
            z.start_file(name, options).map_err(|e| e.to_string())?;
            z.write_all(data).map_err(|e| e.to_string())
        };
        use zip::CompressionMethod::{Deflated, Stored};
        put("mimetype", Stored, b"application/epub+zip")?;
        put("META-INF/container.xml", Deflated, CONTAINER.as_bytes())?;
        put("EPUB/package.opf", Deflated, opf.as_bytes())?;
        put("EPUB/nav.xhtml", Deflated, contents.as_bytes())?;
        put("EPUB/style.css", Deflated, STYLE.as_bytes())?;
        for (i, c) in self.chapters.iter().enumerate() {
            let title = escape(if c.title.is_empty() { &self.title } else { &c.title });
            let link = "<link rel=\"stylesheet\" type=\"text/css\" href=\"style.css\"/>";
            put(&format!("EPUB/{}", chapter_file(i)), Deflated, page(&lang_attr, &title, link, &c.html).as_bytes())?;
        }
        for img in &self.images {
            put(&format!("EPUB/{}", img.name), Stored, &img.data)?;
        }
        z.finish().map_err(|e| e.to_string())?;
        Ok(())
    }
}

const CONTAINER: &str = r#"<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="EPUB/package.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
"#;

const STYLE: &str = "pre { white-space: pre-wrap; overflow-wrap: anywhere; }
table { border-collapse: collapse; }
td, th { border: 1px solid; padding: 0.25em 0.5em; text-align: start; vertical-align: top; }
img { max-width: 100%; }
";

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    /// The cases the server answers the same (server/internal/textbook).
    #[test]
    fn shared_cases() {
        let cases: Vec<Value> =
            serde_json::from_str(include_str!("../../../../design/text-books.json")).expect("the cases");
        assert!(cases.len() >= 9);
        let load = |name: &str| (name == "pic.png").then(|| b"\x89PNG\r\n\x1a\nnot really".to_vec());
        for c in &cases {
            let s = |key: &str| c[key].as_str().unwrap_or_default();
            let b = read(s("file"), s("input").as_bytes(), &load).unwrap_or_else(|e| panic!("{}: {e}", s("name")));
            let got = json!({
                "title": b.title, "author": b.author, "language": b.language,
                "images": b.images.iter().map(|i| &i.name).collect::<Vec<_>>(),
                "chapters": b.chapters.iter().map(|c| json!({"title": c.title, "html": c.html})).collect::<Vec<_>>(),
            });
            for key in ["title", "author", "language", "images", "chapters"] {
                assert_eq!(got[key], c[key], "{}: {key}", s("name"));
            }
        }
    }

    #[test]
    fn encodings() {
        assert_eq!(decode(b"caf\xe9 \x93x\x94\r\nb"), "café “x”\nb");
        assert_eq!(decode(b"\xff\xfeh\0i\0"), "hi");
        assert_eq!(decode(b"\xef\xbb\xbfhi"), "hi");
        assert_eq!(decode_html(b"<meta charset=shift_jis><p>\x93\xfa\x96{"), "<meta charset=shift_jis><p>日本");
    }
}
