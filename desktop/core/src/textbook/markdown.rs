//! A Markdown reader for books: the server's (server/internal/textbook/markdown.go),
//! line for line. design/text-books.json holds both to the same answers.

use std::collections::HashMap;
use std::sync::LazyLock;

use regex::Regex;

use super::escape;

fn re(pattern: &str) -> Regex {
    Regex::new(pattern).expect("a valid pattern")
}

static REF: LazyLock<Regex> =
    LazyLock::new(|| re(r#"^ {0,3}\[([^\]^][^\]]*)\]:\s*<?([^\s>]+)>?(?:\s+["'(].*["')])?\s*$"#));
static ATX: LazyLock<Regex> = LazyLock::new(|| re(r"^ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$"));
static ITEM: LazyLock<Regex> = LazyLock::new(|| re(r"^( {0,3})([-*+]|[0-9]{1,9}[.)])( +|$)"));
static SETEXT: LazyLock<Regex> = LazyLock::new(|| re(r"^ {0,3}(=+|-+)[ \t]*$"));
static TABLE_RULE: LazyLock<Regex> = LazyLock::new(|| re(r"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"));
static HTML: LazyLock<Regex> = LazyLock::new(|| re(r"^ {0,3}<(?:[a-zA-Z/!?])"));
static TAG: LazyLock<Regex> = LazyLock::new(|| re(r"^(?:</?[a-zA-Z][^<>]*>|<!--.*?-->)"));
static AUTOLINK: LazyLock<Regex> = LazyLock::new(|| re(r"^<((?:https?|mailto):[^\s<>]*)>"));
static ENTITY: LazyLock<Regex> =
    LazyLock::new(|| re(r"^&(?:[a-zA-Z][a-zA-Z0-9]{1,31}|#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6});"));

const PUNCTUATION: &[u8] = b"!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~";

struct Markdown {
    /// Link addresses by name.
    refs: HashMap<String, String>,
}

pub fn html(src: &str) -> String {
    let src = src.replace('\t', "    ");
    let mut refs = HashMap::new();
    let mut kept = Vec::new();
    let mut fence = String::new();
    for l in src.split('\n') {
        if fence.is_empty() && !fence_of(l).is_empty() {
            fence = fence_of(l).to_owned();
        } else if !fence.is_empty() && closes_fence(l, &fence) {
            fence.clear();
        } else if fence.is_empty()
            && let Some(m) = REF.captures(l)
        {
            refs.entry(ref_name(&m[1])).or_insert_with(|| m[2].to_owned());
            continue;
        }
        kept.push(l);
    }
    Markdown { refs }.blocks(&kept)
}

fn ref_name(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase()
}

pub fn blank(s: &str) -> bool {
    s.trim().is_empty()
}

fn indent(s: &str) -> usize {
    s.len() - s.trim_start_matches(' ').len()
}

/// The ``` or ~~~ that opens a code block, or "".
fn fence_of(l: &str) -> &str {
    if indent(l) > 3 {
        return "";
    }
    let t = l.trim_start_matches(' ');
    for c in ['`', '~'] {
        let n = t.len() - t.trim_start_matches(c).len();
        if n >= 3 && (c == '~' || !t[n..].contains('`')) {
            return &t[..n];
        }
    }
    ""
}

fn closes_fence(l: &str, fence: &str) -> bool {
    let t = l.trim();
    let mark = fence.chars().next().unwrap_or('`');
    indent(l) <= 3 && t.len() >= fence.len() && t.trim_matches(mark).is_empty()
}

fn is_rule(l: &str) -> bool {
    if indent(l) > 3 {
        return false;
    }
    let t = l.trim().replace(' ', "");
    t.len() >= 3 && ['-', '*', '_'].iter().any(|c| t.trim_matches(*c).is_empty())
}

fn is_quote(l: &str) -> bool {
    indent(l) <= 3 && l.trim_start_matches(' ').starts_with('>')
}

fn is_html(l: &str) -> bool {
    HTML.is_match(l) && TAG.is_match(l.trim_start_matches(' '))
}

/// Whether a line ends the paragraph before it.
fn interrupts(l: &str) -> bool {
    if !fence_of(l).is_empty() || ATX.is_match(l) || is_rule(l) || is_quote(l) || is_html(l) {
        return true;
    }
    ITEM.captures(l).is_some_and(|m| !m[3].is_empty() && (m[2].len() == 1 || &m[2] == "1." || &m[2] == "1)"))
}

fn write_code(out: &mut String, code: &[&str]) {
    out.push_str("<pre><code>");
    out.push_str(&escape(&code.join("\n")));
    out.push_str("</code></pre>\n");
}

/// The last character of a list's marker: its kind.
fn marker(m: &str) -> &str {
    &m[m.len() - 1..]
}

/// An item whose last line is part of a list inside it, so a gap there belongs to that one.
fn nested(item: &[&str]) -> bool {
    item.iter().skip(1).rev().find(|l| !blank(l)).is_some_and(|l| indent(l) > 0 || ITEM.is_match(l))
}

/// Drops the paragraph around the text of an item in a list without gaps.
fn tight(body: &str) -> String {
    match body.strip_prefix("<p>") {
        Some(rest) => rest.replacen("</p>", "", 1),
        None => body.to_owned(),
    }
}

impl Markdown {
    fn blocks(&self, lines: &[&str]) -> String {
        let mut out = String::new();
        let mut i = 0;
        while i < lines.len() {
            let l = lines[i];
            if blank(l) {
                i += 1;
            } else if !fence_of(l).is_empty() {
                let (fence, from) = (fence_of(l), indent(l));
                i += 1;
                let mut code = Vec::new();
                while i < lines.len() && !closes_fence(lines[i], fence) {
                    code.push(&lines[i][from.min(indent(lines[i]))..]);
                    i += 1;
                }
                i += 1;
                write_code(&mut out, &code);
            } else if indent(l) >= 4 {
                let mut code = Vec::new();
                while i < lines.len() && (blank(lines[i]) || indent(lines[i]) >= 4) {
                    code.push(&lines[i][indent(lines[i]).min(4)..]);
                    i += 1;
                }
                while code.last().is_some_and(|l| blank(l)) {
                    code.pop();
                }
                write_code(&mut out, &code);
            } else if let Some(m) = ATX.captures(l) {
                let level = m[1].len();
                let text = self.inline(m.get(2).map_or("", |t| t.as_str()).trim());
                out.push_str(&format!("<h{level}>{text}</h{level}>\n"));
                i += 1;
            } else if is_rule(l) {
                out.push_str("<hr>\n");
                i += 1;
            } else if is_quote(l) {
                let mut inner = Vec::new();
                while i < lines.len() && !blank(lines[i]) && (is_quote(lines[i]) || !interrupts(lines[i])) {
                    let mut t = lines[i];
                    if is_quote(t) {
                        t = t.trim_start_matches(' ');
                        t = t.strip_prefix('>').unwrap_or(t);
                        t = t.strip_prefix(' ').unwrap_or(t);
                    }
                    inner.push(t);
                    i += 1;
                }
                out.push_str(&format!("<blockquote>\n{}</blockquote>\n", self.blocks(&inner)));
            } else if ITEM.is_match(l) {
                i = self.list(&mut out, lines, i);
            } else if is_html(l) {
                while i < lines.len() && !blank(lines[i]) {
                    out.push_str(lines[i]);
                    out.push('\n');
                    i += 1;
                }
            } else if l.contains('|')
                && lines.get(i + 1).is_some_and(|next| next.contains('|') && TABLE_RULE.is_match(next))
            {
                i = self.table(&mut out, lines, i);
            } else {
                let mut para = Vec::new();
                let mut tag = "p";
                while i < lines.len() && !blank(lines[i]) {
                    if !para.is_empty() {
                        if let Some(m) = SETEXT.captures(lines[i]) {
                            tag = if m[1].starts_with('-') { "h2" } else { "h1" };
                            i += 1;
                            break;
                        }
                        if interrupts(lines[i]) {
                            break;
                        }
                    }
                    para.push(lines[i].trim_start_matches(' '));
                    i += 1;
                }
                let text = self.inline(para.join("\n").trim_end_matches(' '));
                out.push_str(&format!("<{tag}>{text}</{tag}>\n"));
            }
        }
        out
    }

    /// Writes the list that starts at line i and returns the line after it.
    fn list(&self, out: &mut String, lines: &[&str], mut i: usize) -> usize {
        let first = ITEM.captures(lines[i]).expect("the line starts a list")[2].to_owned();
        let kind = marker(&first);
        let ordered = first.len() > 1;
        let mut loose = false;
        let mut items: Vec<Vec<&str>> = Vec::new();
        while i < lines.len() {
            let Some(m) = ITEM.captures(lines[i]) else { break };
            if marker(&m[2]) != kind || (m[2].len() > 1) != ordered || is_rule(lines[i]) {
                break;
            }
            let width = match m[3].len() {
                1..=4 => m[0].len(),
                _ => m[1].len() + m[2].len() + 1,
            };
            let mut item = vec![&lines[i][width.min(lines[i].len())..]];
            let mut gap = false;
            i += 1;
            while i < lines.len() {
                let l = lines[i];
                if blank(l) {
                    gap = true;
                    item.push("");
                } else if indent(l) >= width {
                    loose = loose || gap && !nested(&item);
                    gap = false;
                    item.push(&l[width..]);
                } else if gap || ITEM.is_match(l) || interrupts(l) {
                    break;
                } else {
                    item.push(l); // the paragraph goes on without its indent
                }
                i += 1;
            }
            while item.last().is_some_and(|l| blank(l)) {
                item.pop();
            }
            items.push(item);
            if gap
                && lines.get(i).is_some_and(|l| !is_rule(l) && ITEM.captures(l).is_some_and(|n| marker(&n[2]) == kind))
            {
                loose = true;
            }
        }
        let tag = if ordered { "ol" } else { "ul" };
        out.push_str(&format!("<{tag}"));
        let start: u32 = first.trim_end_matches(['.', ')']).parse().unwrap_or(0);
        if ordered && start != 1 {
            out.push_str(&format!(" start=\"{start}\""));
        }
        out.push_str(">\n");
        for item in &items {
            let body = self.blocks(item);
            let body = body.strip_suffix('\n').unwrap_or(&body);
            let body = if loose { body.to_owned() } else { tight(body) };
            out.push_str(&format!("<li>{body}</li>\n"));
        }
        out.push_str(&format!("</{tag}>\n"));
        i
    }

    fn table(&self, out: &mut String, lines: &[&str], mut i: usize) -> usize {
        let row = |out: &mut String, l: &str, cell: &str| {
            let mut l = l.trim();
            l = l.strip_prefix('|').unwrap_or(l);
            if l.ends_with('|') && !l.ends_with(r"\|") {
                l = &l[..l.len() - 1];
            }
            out.push_str("<tr>");
            for c in l.replace(r"\|", "\0").split('|') {
                out.push_str(&format!("<{cell}>{}</{cell}>", self.inline(c.replace('\0', "|").trim())));
            }
            out.push_str("</tr>\n");
        };
        out.push_str("<table>\n<thead>\n");
        row(out, lines[i], "th");
        out.push_str("</thead>\n<tbody>\n");
        i += 2;
        while i < lines.len() && !blank(lines[i]) && lines[i].contains('|') {
            row(out, lines[i], "td");
            i += 1;
        }
        out.push_str("</tbody>\n</table>\n");
        i
    }

    fn inline(&self, s: &str) -> String {
        let b = s.as_bytes();
        let mut out = String::new();
        let mut i = 0;
        while i < b.len() {
            let c = b[i];
            match c {
                b'\\' if b.get(i + 1).is_some_and(|n| PUNCTUATION.contains(n)) => {
                    out.push_str(&escape(&s[i + 1..i + 2]));
                    i += 2;
                }
                b'\\' if b.get(i + 1) == Some(&b'\n') => {
                    out.push_str("<br>\n");
                    i += 2;
                }
                b' ' if s[i..].trim_start_matches(' ').starts_with('\n') => {
                    let n = indent(&s[i..]);
                    if n >= 2 {
                        out.push_str("<br>");
                    }
                    i += n;
                }
                b'`' => {
                    let n = run(b, i);
                    let Some(end) = close_code(b, i + n, n) else {
                        out.push_str(&s[i..i + n]);
                        i += n;
                        continue;
                    };
                    let code = s[i + n..end].replace('\n', " ");
                    let mut code = code.as_str();
                    if code.len() > 2 && code.starts_with(' ') && code.ends_with(' ') && !blank(code) {
                        code = &code[1..code.len() - 1];
                    }
                    out.push_str(&format!("<code>{}</code>", escape(code)));
                    i = end + n;
                }
                b'<' => {
                    if let Some(m) = AUTOLINK.captures(&s[i..]) {
                        let text = m[1].strip_prefix("mailto:").unwrap_or(&m[1]);
                        out.push_str(&format!("<a href=\"{}\">{}</a>", escape(&m[1]), escape(text)));
                        i += m[0].len();
                    } else if let Some(tag) = TAG.find(&s[i..]) {
                        out.push_str(tag.as_str());
                        i += tag.len();
                    } else {
                        out.push_str("&lt;");
                        i += 1;
                    }
                }
                b'&' => {
                    if let Some(e) = ENTITY.find(&s[i..]) {
                        out.push_str(e.as_str());
                        i += e.len();
                    } else {
                        out.push_str("&amp;");
                        i += 1;
                    }
                }
                b'!' if b.get(i + 1) == Some(&b'[') => {
                    if let Some((text, to, end)) = self.link(s, i + 1) {
                        out.push_str(&format!("<img src=\"{}\" alt=\"{}\">", escape(&to), escape(text)));
                        i = end;
                    } else {
                        out.push('!');
                        i += 1;
                    }
                }
                b'[' => {
                    if let Some((text, to, end)) = self.link(s, i) {
                        out.push_str(&format!("<a href=\"{}\">{}</a>", escape(&to), self.inline(text)));
                        i = end;
                    } else {
                        out.push('[');
                        i += 1;
                    }
                }
                b'*' | b'_' | b'~' => {
                    let n = run(b, i);
                    let found = [3, 2, 1]
                        .into_iter()
                        .filter(|k| n >= *k && (c != b'~' || *k == 2) && opens(b, i, n))
                        .find_map(|k| closing(b, i + n, c, k).map(|end| (k, end)));
                    let Some((k, end)) = found else {
                        out.push_str(&s[i..i + n]);
                        i += n;
                        continue;
                    };
                    let text = self.inline(&s[i + k..end]);
                    out.push_str(&match (c, k) {
                        (b'~', _) => format!("<del>{text}</del>"),
                        (_, 3) => format!("<em><strong>{text}</strong></em>"),
                        (_, 2) => format!("<strong>{text}</strong>"),
                        _ => format!("<em>{text}</em>"),
                    });
                    i = end + k;
                }
                _ => {
                    let ch = s[i..].chars().next().expect("i is within the text");
                    out.push_str(&escape(&s[i..i + ch.len_utf8()]));
                    i += ch.len_utf8();
                }
            }
        }
        out
    }

    /// A link's text and address from its [ on, and where it ends.
    fn link<'a>(&self, s: &'a str, i: usize) -> Option<(&'a str, String, usize)> {
        let b = s.as_bytes();
        let at = matching(b, i, b'[', b']')?;
        let text = &s[i + 1..at];
        if b.get(at + 1) == Some(&b'(') {
            let end = matching(b, at + 1, b'(', b')')?;
            return Some((text, address(&s[at + 2..end]), end + 1));
        }
        let (mut name, mut end) = (text, at + 1);
        if b.get(end) == Some(&b'[')
            && let Some(k) = s[end..].find(']')
        {
            let inner = &s[end + 1..end + k];
            if !blank(inner) {
                name = inner;
            }
            end += k + 1;
        }
        self.refs.get(&ref_name(name)).map(|to| (text, to.clone(), end))
    }
}

/// Where the bracket that closes the one at i is.
fn matching(b: &[u8], i: usize, open: u8, close: u8) -> Option<usize> {
    let mut depth = 0;
    let mut k = i;
    while k < b.len() {
        if b[k] == b'\\' {
            k += 1;
        } else if b[k] == open {
            depth += 1;
        } else if b[k] == close {
            depth -= 1;
            if depth == 0 {
                return Some(k);
            }
        }
        k += 1;
    }
    None
}

/// A link's address without its title.
fn address(s: &str) -> String {
    let s = s.trim();
    if let Some(rest) = s.strip_prefix('<')
        && let Some(k) = rest.find('>')
    {
        return rest[..k].to_owned();
    }
    s.split([' ', '\n']).next().unwrap_or(s).to_owned()
}

/// How many times the character at i repeats.
fn run(b: &[u8], i: usize) -> usize {
    b[i..].iter().take_while(|c| **c == b[i]).count()
}

fn close_code(b: &[u8], mut i: usize, n: usize) -> Option<usize> {
    while i < b.len() {
        if b[i] != b'`' {
            i += 1;
            continue;
        }
        let k = run(b, i);
        if k == n {
            return Some(i);
        }
        i += k;
    }
    None
}

fn space(c: u8) -> bool {
    c == b' ' || c == b'\n'
}

/// A byte of a word: letters, digits and anything that isn't ASCII.
fn word(c: u8) -> bool {
    c >= 0x80 || c.is_ascii_alphanumeric()
}

/// Whether the n marks at i can start emphasis.
fn opens(b: &[u8], i: usize, n: usize) -> bool {
    b.get(i + n).is_some_and(|c| !space(*c)) && (b[i] != b'_' || i == 0 || !word(b[i - 1]))
}

/// The k marks that end emphasis, from i on.
fn closing(b: &[u8], mut i: usize, c: u8, k: usize) -> Option<usize> {
    while i < b.len() {
        if b[i] == b'\\' {
            i += 2;
        } else if b[i] == b'`' {
            let n = run(b, i);
            i = close_code(b, i + n, n).unwrap_or(i) + n;
        } else if b[i] == c {
            let n = run(b, i);
            let ends = !space(b[i - 1]) && (c != b'_' || b.get(i + n).is_none_or(|next| !word(*next)));
            if ends && n >= k {
                return Some(i + n - k); // the inner marks close first
            }
            i += n;
        } else {
            i += 1;
        }
    }
    None
}
