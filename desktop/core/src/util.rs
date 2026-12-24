//! Small helpers shared by the EPUB, comic and API modules.

use std::collections::HashMap;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use quick_xml::events::{BytesRef, BytesStart};
use sha2::{Digest, Sha256};

/// 16 random bytes in hex.
pub fn random_id() -> String {
    // A new hasher's keys come from the system's own randomness.
    use std::hash::{BuildHasher, RandomState};
    (0..2).map(|n| format!("{:016x}", RandomState::new().hash_one((n, now_ms())))).collect()
}

/// Milliseconds since the Unix epoch (the API's timestamp unit).
pub fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

/// Identifies file content cheaply, exactly as the server does: SHA-256 over
/// "<size>:", the first 64 KiB and (for files over 128 KiB) the last 64 KiB,
/// as 32 hex characters. It survives renames and moves.
pub fn fingerprint(path: &Path) -> std::io::Result<String> {
    const CHUNK: u64 = 64 << 10;
    let mut f = File::open(path)?;
    let size = f.metadata()?.len();
    let mut h = Sha256::new();
    h.update(format!("{size}:").as_bytes());
    let mut buf = vec![0u8; CHUNK as usize];
    let n = read_full(&mut f, &mut buf)?;
    h.update(&buf[..n]);
    if size > 2 * CHUNK {
        f.seek(SeekFrom::End(-(CHUNK as i64)))?;
        let n = read_full(&mut f, &mut buf)?;
        h.update(&buf[..n]);
    }
    let digest = h.finalize();
    Ok(digest.iter().take(16).map(|b| format!("{b:02x}")).collect())
}

fn read_full(f: &mut File, buf: &mut [u8]) -> std::io::Result<usize> {
    let mut n = 0;
    while n < buf.len() {
        match f.read(&mut buf[n..])? {
            0 => break,
            k => n += k,
        }
    }
    Ok(n)
}

pub fn attrs(e: &BytesStart) -> HashMap<String, String> {
    e.attributes()
        .flatten()
        .map(|a| {
            let key = String::from_utf8_lossy(a.key.local_name().as_ref()).into_owned();
            let value = a.unescape_value().map(|v| v.into_owned()).unwrap_or_default();
            (key, value)
        })
        .collect()
}

/// An entity reference's text: the XML predefined entities and character references
/// (quick-xml reports `&amp;` and `&#8217;` as separate events from the text around them).
pub fn entity(r: &BytesRef) -> String {
    if let Ok(Some(c)) = r.resolve_char_ref() {
        return c.to_string();
    }
    match r.decode().unwrap_or_default().as_ref() {
        "amp" => "&",
        "lt" => "<",
        "gt" => ">",
        "quot" => "\"",
        "apos" => "'",
        "nbsp" => "\u{a0}",
        _ => "",
    }
    .to_string()
}

pub fn parent_dir(path: &str) -> String {
    path.rsplit_once('/').map(|(d, _)| format!("{d}/")).unwrap_or_default()
}

/// Joins an href to its document's folder, decoding %XX and resolving `..`.
pub fn resolve(dir: &str, href: &str) -> String {
    let (path, fragment) = href.split_once('#').map(|(p, f)| (p, Some(f))).unwrap_or((href, None));
    let joined = format!("{dir}{}", percent_decode(path));
    let mut parts: Vec<&str> = Vec::new();
    for part in joined.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            p => parts.push(p),
        }
    }
    let mut out = parts.join("/");
    if let Some(f) = fragment {
        out.push('#');
        out.push_str(f);
    }
    out
}

/// Encodes characters that aren't safe in an href (spaces and the like).
pub fn encode_href(href: &str) -> String {
    let mut out = String::with_capacity(href.len());
    for c in href.chars() {
        match c {
            'A'..='Z'
            | 'a'..='z'
            | '0'..='9'
            | '/'
            | '.'
            | '-'
            | '_'
            | '~'
            | '#'
            | ':'
            | '('
            | ')'
            | '!'
            | '*'
            | '\''
            | ','
            | ';'
            | '='
            | '&'
            | '+'
            | '@'
            | '$' => out.push(c),
            c => {
                let mut buf = [0u8; 4];
                for b in c.encode_utf8(&mut buf).bytes() {
                    out.push_str(&format!("%{b:02X}"));
                }
            }
        }
    }
    out
}

/// Encodes a query-string value (everything but unreserved characters).
pub fn encode_query(value: &str) -> String {
    value
        .bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => (b as char).to_string(),
            b => format!("%{b:02X}"),
        })
        .collect()
}

pub fn percent_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).ok();
            if let Some(b) = hex.and_then(|h| u8::from_str_radix(h, 16).ok()) {
                out.push(b);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Decodes a query string into pairs (`+` is a space there).
pub fn query_pairs(query: &str) -> HashMap<String, String> {
    query
        .split('&')
        .filter(|p| !p.is_empty())
        .map(|p| {
            let (k, v) = p.split_once('=').unwrap_or((p, ""));
            (percent_decode(&k.replace('+', " ")), percent_decode(&v.replace('+', " ")))
        })
        .collect()
}

pub fn mime_for(name: &str) -> &'static str {
    let ext = name.rsplit('.').next().unwrap_or("").to_lowercase();
    match ext.as_str() {
        "html" | "htm" => "text/html",
        "xhtml" => "application/xhtml+xml",
        "css" => "text/css",
        "js" | "mjs" => "text/javascript",
        "json" => "application/json",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "avif" => "image/avif",
        "bmp" => "image/bmp",
        "woff" => "font/woff",
        "woff2" => "font/woff2",
        "ttf" => "font/ttf",
        "otf" => "font/otf",
        "ncx" | "xml" | "opf" => "application/xml",
        "smil" => "application/smil+xml",
        "vtt" => "text/vtt",
        "mp3" => "audio/mpeg",
        "m4a" | "m4b" | "aac" => "audio/mp4",
        "ogg" | "oga" | "opus" => "audio/ogg",
        "wav" => "audio/wav",
        "mp4" | "m4v" => "video/mp4",
        "webm" => "video/webm",
        "ogv" => "video/ogg",
        _ => "application/octet-stream",
    }
}

/// "page 2" before "page 10".
pub fn natural_key(s: &str) -> Vec<(u8, u64, String)> {
    let mut key = Vec::new();
    let mut digits = String::new();
    let mut text = String::new();
    for c in s.to_lowercase().chars() {
        if c.is_ascii_digit() {
            if !text.is_empty() {
                key.push((1, 0, std::mem::take(&mut text)));
            }
            digits.push(c);
        } else {
            if !digits.is_empty() {
                key.push((0, digits.parse().unwrap_or(u64::MAX), String::new()));
                digits.clear();
            }
            text.push(c);
        }
    }
    if !digits.is_empty() {
        key.push((0, digits.parse().unwrap_or(u64::MAX), String::new()));
    }
    if !text.is_empty() {
        key.push((1, 0, text));
    }
    key
}

/// "The Age of Innocence" sorts as "Age of Innocence" (as on the server).
pub fn sort_title(title: &str) -> String {
    let lower = title.to_lowercase();
    for article in ["the ", "a ", "an "] {
        if lower.starts_with(article) {
            return title[article.len()..].trim().to_string();
        }
    }
    title.trim().to_string()
}

/// "George Eliot" sorts as "Eliot, George".
pub fn sort_name(name: &str) -> String {
    let parts: Vec<&str> = name.split_whitespace().collect();
    if parts.len() < 2 || name.contains(',') {
        return name.to_string();
    }
    format!("{}, {}", parts[parts.len() - 1], parts[..parts.len() - 1].join(" "))
}

/// Plain text from an HTML fragment with paragraph breaks, as the server's
/// `plainText`: block tags become line breaks, other tags spaces, blank-line
/// runs one empty line.
pub fn plain_text(html: &str) -> String {
    let mut out = String::new();
    let mut i = 0;
    let lower = html.to_ascii_lowercase();
    while i < html.len() {
        let Some(k) = html[i..].find('<') else {
            out.push_str(&html[i..]);
            break;
        };
        out.push_str(&html[i..i + k]);
        let at = i + k;
        let close = html[at..].find('>').map_or(html.len(), |e| at + e + 1);
        let name: String = lower[at + 1..close.min(lower.len())]
            .trim_start_matches('/')
            .chars()
            .take_while(|c| c.is_ascii_alphanumeric())
            .collect();
        if matches!(name.as_str(), "script" | "style" | "head") {
            let end_tag = format!("</{name}");
            i = lower[close..]
                .find(&end_tag)
                .and_then(|j| lower[close + j..].find('>').map(|e| close + j + e + 1))
                .unwrap_or(html.len());
            out.push(' ');
            continue;
        }
        let block = matches!(name.as_str(), "p" | "br" | "div" | "li" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6");
        out.push(if block { '\n' } else { ' ' });
        i = close;
    }
    let text = unescape_html(&out);
    // Runs of spaces and tabs become one space; lines are trimmed; blank-line runs become one.
    let mut lines: Vec<String> = text
        .split('\n')
        .map(|l| l.split([' ', '\t', '\r', '\x0c', '\x0b']).filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" "))
        .collect();
    let mut result: Vec<String> = Vec::new();
    let mut blank = 0;
    for line in lines.drain(..) {
        if line.trim().is_empty() {
            blank += 1;
            continue;
        }
        if !result.is_empty() && blank > 0 {
            result.push(String::new());
        }
        blank = 0;
        result.push(line.trim().to_string());
    }
    result.join("\n")
}

/// Decodes the common HTML entities and numeric references.
pub fn unescape_html(s: &str) -> String {
    if !s.contains('&') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find('&') {
        out.push_str(&rest[..i]);
        rest = &rest[i..];
        // ';' is ASCII, so slicing at it is always on a character boundary.
        let end = rest.as_bytes().iter().take(12).position(|b| *b == b';');
        let decoded = end.and_then(|e| {
            let name = &rest[1..e];
            let c = match name {
                "amp" => Some('&'),
                "lt" => Some('<'),
                "gt" => Some('>'),
                "quot" => Some('"'),
                "apos" => Some('\''),
                "nbsp" => Some('\u{a0}'),
                "mdash" => Some('—'),
                "ndash" => Some('–'),
                "hellip" => Some('…'),
                "rsquo" => Some('’'),
                "lsquo" => Some('‘'),
                "rdquo" => Some('”'),
                "ldquo" => Some('“'),
                _ if name.starts_with("#x") || name.starts_with("#X") => {
                    u32::from_str_radix(&name[2..], 16).ok().and_then(char::from_u32)
                }
                _ if name.starts_with('#') => name[1..].parse().ok().and_then(char::from_u32),
                _ => None,
            };
            c.map(|c| (c, e))
        });
        match decoded {
            Some((c, e)) => {
                out.push(c);
                rest = &rest[e + 1..];
            }
            None => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

/// Counts words in HTML text the way the server does (CJK characters count one each).
pub fn count_words(html: &str) -> usize {
    let text = strip_markup(html);
    let mut n = 0;
    for word in text.split_whitespace() {
        let cjk = word.chars().filter(|c| is_cjk(*c)).count();
        n += if cjk > 0 { cjk } else { 1 };
    }
    n
}

/// The Han, Hiragana, Katakana and Hangul scripts, as the server's Unicode tables have them. Marks
/// that belong to no one script, such as the long vowel mark and the middle dot, don't count.
fn is_cjk(c: char) -> bool {
    matches!(c as u32,
        0x1100..=0x11FF | 0x3131..=0x318E | 0xA960..=0xA97C | 0xAC00..=0xD7FB // Hangul
        | 0x3005 | 0x3007 | 0x3021..=0x3029 | 0x3038..=0x303B // Han marks and numerals
        | 0x3041..=0x3096 | 0x309D..=0x309F // Hiragana
        | 0x30A1..=0x30FA | 0x30FD..=0x30FF | 0x31F0..=0x31FF | 0xFF66..=0xFF6F | 0xFF71..=0xFF9D // Katakana
        | 0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x20000..=0x323AF) // Han
}

/// Text with tags, `<head>`, `<script>` and `<style>` removed and entities decoded.
pub fn strip_markup(html: &str) -> String {
    let lower = html.to_ascii_lowercase();
    let mut out = String::with_capacity(html.len() / 2);
    let mut i = 0;
    let bytes = html.as_bytes();
    while i < bytes.len() {
        if bytes[i] == b'<' {
            // Skip whole <head>, <script> and <style> elements.
            let mut skipped = false;
            for name in ["head", "script", "style"] {
                let open = format!("<{name}");
                if lower[i..].starts_with(&open)
                    && lower[i + open.len()..].starts_with(|c: char| c == '>' || c.is_whitespace())
                {
                    let close = format!("</{name}");
                    i = match lower[i..].find(&close) {
                        Some(j) => lower[i + j..].find('>').map(|k| i + j + k + 1).unwrap_or(bytes.len()),
                        None => bytes.len(),
                    };
                    skipped = true;
                    break;
                }
            }
            if skipped {
                out.push(' ');
                continue;
            }
            i = html[i..].find('>').map(|k| i + k + 1).unwrap_or(bytes.len());
            out.push(' ');
            continue;
        }
        let next = html[i..].find('<').map(|k| i + k).unwrap_or(bytes.len());
        out.push_str(&html[i..next]);
        i = next;
    }
    unescape_html(&out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn natural_order() {
        let mut v = vec!["p10.jpg", "p2.jpg", "p1.jpg"];
        v.sort_by_key(|n| natural_key(n));
        assert_eq!(v, ["p1.jpg", "p2.jpg", "p10.jpg"]);
    }

    #[test]
    fn hrefs() {
        assert_eq!(resolve("OEBPS/text/", "../img/a%20b.jpg"), "OEBPS/img/a b.jpg");
        assert_eq!(resolve("", "ch1.xhtml#s1"), "ch1.xhtml#s1");
        assert_eq!(encode_href("OEBPS/a b.jpg"), "OEBPS/a%20b.jpg");
        assert_eq!(percent_decode("a%20b"), "a b");
        assert_eq!(percent_decode("100%"), "100%");
    }

    #[test]
    fn words_and_text() {
        assert_eq!(
            count_words(
                "<html><head><title>x y</title></head><body><p>One two&nbsp;three</p><script>a b</script></body></html>"
            ),
            2 + 1
        );
        assert_eq!(count_words("<p>日本語</p>"), 3);
        // The long vowel mark and the middle dot belong to no script; 々 is Han.
        assert_eq!(count_words("<p>ニャーニャー・人々</p>"), 6);
        assert_eq!(plain_text("<p>A &amp; B</p><p>C</p>"), "A & B\n\nC");
        assert_eq!(unescape_html("a & ‣‣‣‣ b &#x2014;"), "a & ‣‣‣‣ b —");
        assert_eq!(sort_title("The Age of Innocence"), "Age of Innocence");
        assert_eq!(sort_name("George Eliot"), "Eliot, George");
    }
}
