//! Native actions for the reader. Neither endpoint accepts a destination supplied by the webview.

use std::io::{self, Write};
use std::path::Path;

use monterrey_core::{Core, Response};
use serde::Deserialize;
use serde_json::json;
use tauri::{AppHandle, Manager, Url};
use tauri_plugin_dialog::DialogExt;

#[derive(Deserialize)]
struct Lookup {
    term: String,
    edition: String,
}

impl Lookup {
    fn url(&self) -> Option<Url> {
        if !self.valid_term() || !language(&self.edition) {
            return None;
        }
        let mut url = Url::parse(&format!("https://{}.wiktionary.org/w/index.php", self.edition)).ok()?;
        url.query_pairs_mut().append_pair("search", &self.term);
        Some(url)
    }

    /// The word in macOS's Dictionary app.
    #[cfg(any(target_os = "macos", test))]
    fn dictionary_app(&self) -> Option<Url> {
        self.valid_term().then(|| Url::parse(&format!("dict://{}", encode(&self.term))).ok())?
    }

    fn valid_term(&self) -> bool {
        !(self.term.encode_utf16().count() > 60
            || self.term.split_whitespace().count() > 4
            || !self.term.chars().any(char::is_alphabetic)
            || self.term.chars().any(char::is_control))
    }
}

/// A two or three letter language, as the web readers send it.
fn language(tag: &str) -> bool {
    (2..=3).contains(&tag.len()) && tag.bytes().all(|b| b.is_ascii_lowercase())
}

/// As JavaScript's encodeURIComponent.
fn encode(text: &str) -> String {
    text.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' => char::from(b).to_string(),
            b'-' | b'_' | b'.' | b'!' | b'~' | b'*' | b'\'' | b'(' | b')' => char::from(b).to_string(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}

#[derive(Deserialize)]
struct Translate {
    service: String,
    text: String,
    to: String,
}

impl Translate {
    /// A translation service's page for the text (B4.6). The services are the
    /// ones in design/lookup.json; the page only names one.
    fn url(&self) -> Option<Url> {
        let to = &self.to;
        if !language(to) || self.text.trim().is_empty() || self.text.encode_utf16().count() > 1500 {
            return None;
        }
        let text = encode(&self.text);
        let address = match self.service.as_str() {
            "google" => format!("https://translate.google.com/?sl=auto&tl={to}&op=translate&text={text}"),
            "deepl" => format!("https://www.deepl.com/translator#auto/{to}/{text}"),
            "bing" => format!("https://www.bing.com/translator?from=auto&to={to}&text={text}"),
            _ => return None,
        };
        Url::parse(&address).ok()
    }
}

/// Opens a translation service with the selected text. The page asked the
/// reader before the first time.
pub(crate) fn translate(body: &[u8]) -> Response {
    let Some(url) = serde_json::from_slice::<Translate>(body).ok().and_then(|translate| translate.url()) else {
        return Response::error(400, "Choose a passage to translate.");
    };
    if open_browser(&url) {
        Response::no_content()
    } else {
        Response::error(500, "Monterrey could not open your default browser.")
    }
}

/// Adds a StarDict dictionary the reader picks (B4.6).
pub(crate) fn pick_dictionary(app: &AppHandle, label: &str, core: &Core) -> Response {
    let Some(window) = app.get_webview_window(label) else {
        return Response::error(400, "Open a Monterrey window to add a dictionary.");
    };
    let picked = app
        .dialog()
        .file()
        .set_parent(&window)
        .set_title("Add a StarDict dictionary")
        .add_filter("StarDict dictionaries", &["zip", "gz", "tgz", "bz2", "tbz2", "xz", "txz", "tar", "ifo"])
        .blocking_pick_file();
    let Some(picked) = picked else { return Response::json(&serde_json::Value::Null) };
    let Ok(path) = picked.into_path() else { return Response::error(400, "Choose a local dictionary file.") };
    match core.dictionaries.add(&path) {
        Ok(info) => Response::json(&json!(info)),
        Err(error) => Response::error(400, &error),
    }
}

/// Opens a Manga page series on its service. The page names the series and the
/// service; the address comes from the built-in list.
pub(crate) fn open_manga(body: &[u8]) -> Response {
    #[derive(Deserialize)]
    struct Open {
        id: u32,
        service: String,
    }
    let link =
        serde_json::from_slice::<Open>(body).ok().and_then(|open| monterrey_core::manga::link(open.id, &open.service));
    let Some(url) = link.and_then(|link| Url::parse(&link).ok()) else {
        return Response::error(404, "That series isn't on the Manga page.");
    };
    if open_browser(&url) {
        Response::no_content()
    } else {
        Response::error(500, "Monterrey could not open your default browser.")
    }
}

/// Opens the licence or the source of a shelf of free comics, from the built-in list.
pub(crate) fn open_comics(body: &[u8]) -> Response {
    #[derive(Deserialize)]
    struct Open {
        id: String,
        licence: bool,
    }
    let link = serde_json::from_slice::<Open>(body)
        .ok()
        .and_then(|open| monterrey_core::free_comics::link(&open.id, open.licence));
    let Some(url) = link.and_then(|link| Url::parse(link).ok()) else {
        return Response::error(404, "Those comics aren't on the Manga page.");
    };
    if open_browser(&url) {
        Response::no_content()
    } else {
        Response::error(500, "Monterrey could not open your default browser.")
    }
}

pub(crate) fn lookup(body: &[u8]) -> Response {
    let lookup = serde_json::from_slice::<Lookup>(body).ok();
    #[cfg(target_os = "macos")]
    if lookup.as_ref().and_then(Lookup::dictionary_app).is_some_and(|url| open_browser(&url)) {
        return Response::no_content();
    }
    let Some(url) = lookup.and_then(|lookup| lookup.url()) else {
        return Response::error(400, "Choose a word or short phrase to look up.");
    };
    if open_browser(&url) {
        Response::no_content()
    } else {
        Response::error(500, "Monterrey could not open your default browser.")
    }
}

#[cfg(target_os = "linux")]
pub(crate) fn open_browser(url: &Url) -> bool {
    use webkit2gtk::gio::{AppInfo, AppLaunchContext};
    AppInfo::launch_default_for_uri(url.as_str(), None::<&AppLaunchContext>).is_ok()
}

#[cfg(target_os = "macos")]
pub(crate) fn open_browser(url: &Url) -> bool {
    std::process::Command::new("/usr/bin/open").arg(url.as_str()).status().is_ok_and(|status| status.success())
}

#[cfg(target_os = "windows")]
pub(crate) fn open_browser(url: &Url) -> bool {
    use std::ptr::{null, null_mut};
    use windows_sys::Win32::System::Com::{
        COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE, CoInitializeEx, CoUninitialize,
    };
    use windows_sys::Win32::UI::Shell::ShellExecuteW;
    let target: Vec<u16> = url.as_str().encode_utf16().chain([0]).collect();
    // This request runs on its own worker thread. Shell extensions may need COM.
    // SAFETY: COM is paired on this thread. The URL is a live, NUL-terminated UTF-16 buffer.
    unsafe {
        if CoInitializeEx(null(), (COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE) as u32) < 0 {
            return false;
        }
        let result = ShellExecuteW(null_mut(), null(), target.as_ptr(), null(), null(), 1);
        CoUninitialize();
        result as isize > 32
    }
}

#[derive(Deserialize)]
struct Notes {
    title: String,
    markdown: String,
}

pub(crate) fn export(app: &AppHandle, label: &str, body: &[u8]) -> Response {
    let Ok(notes) = serde_json::from_slice::<Notes>(body) else {
        return Response::error(400, "Markdown export needs a title and notes.");
    };
    save(
        app,
        label,
        "Save notes as Markdown",
        &export_name(&notes.title),
        ("Markdown", "md"),
        notes.markdown.as_bytes(),
    )
}

/// Saves every book's notes, which the page has zipped (B7.1).
pub(crate) fn export_all(app: &AppHandle, label: &str, zip: &[u8]) -> Response {
    if !zip.starts_with(b"PK") {
        return Response::error(400, "There are no notes to export.");
    }
    save(app, label, "Save all notes", "Cafe notes.zip", ("Zip archive", "zip"), zip)
}

#[derive(Deserialize)]
struct Csv {
    csv: String,
}

/// Saves the kept words for Anki (B4.7).
pub(crate) fn export_words(app: &AppHandle, label: &str, body: &[u8]) -> Response {
    let Ok(words) = serde_json::from_slice::<Csv>(body) else {
        return Response::error(400, "There are no words to export.");
    };
    save(app, label, "Save words for Anki", "Cafe words.csv", ("CSV", "csv"), words.csv.as_bytes())
}

/// Saves every book's highlights for Readwise (B7.4).
pub(crate) fn export_csv(app: &AppHandle, label: &str, body: &[u8]) -> Response {
    let Ok(notes) = serde_json::from_slice::<Csv>(body) else {
        return Response::error(400, "There are no notes to export.");
    };
    save(app, label, "Save highlights for Readwise", "Cafe highlights.csv", ("CSV", "csv"), notes.csv.as_bytes())
}

/// Saves a quote's picture, which the page has drawn (B7.7). The page's name for it is a suggestion.
pub(crate) fn export_picture(app: &AppHandle, label: &str, query: &str, png: &[u8]) -> Response {
    if !png.starts_with(b"\x89PNG") {
        return Response::error(400, "There is no picture to save.");
    }
    let name = Url::parse(&format!("app:///?{query}"))
        .ok()
        .and_then(|url| url.query_pairs().find(|(key, _)| key == "name").map(|(_, name)| name.into_owned()))
        .and_then(|name| name.rsplit(['/', '\\']).next().map(|name| name.trim_start_matches('.').to_owned()))
        .filter(|name| name.ends_with(".png"))
        .unwrap_or_else(|| "Quote.png".into());
    save(app, label, "Save quote as a picture", &name, ("PNG picture", "png"), png)
}

/// Saves the reader's own statistics as CSV (B10.9).
pub(crate) fn export_stats(app: &AppHandle, label: &str, core: &Core, body: &[u8]) -> Response {
    #[derive(Deserialize)]
    struct Export {
        of: String,
        /// The page writes the reading history itself (B11.8).
        #[serde(default)]
        csv: String,
    }
    let Ok(export) = serde_json::from_slice::<Export>(body) else {
        return Response::error(400, "Choose what to export.");
    };
    if export.of == "history" {
        return save(
            app,
            label,
            "Save your reading history",
            "Cafe reading history.csv",
            ("CSV", "csv"),
            export.csv.as_bytes(),
        );
    }
    let csv = match core.export_stats(&export.of) {
        Ok(csv) => csv,
        Err(error) => return Response::error(400, &error),
    };
    let name = if export.of == "finished" { "Cafe books finished.csv" } else { "Cafe reading.csv" };
    save(app, label, "Save your reading", name, ("CSV", "csv"), &csv)
}

/// Saves the books a shelf shows as a CSV file (B17.10). `query` is the shelf's.
pub(crate) fn export_list(app: &AppHandle, label: &str, core: &Core, body: &[u8]) -> Response {
    let request: serde_json::Value = serde_json::from_slice(body).unwrap_or_default();
    match core.list_csv(request["query"].as_str().unwrap_or_default()) {
        Ok(csv) => save(app, label, "Save this list of books", "Cafe books.csv", ("CSV", "csv"), &csv),
        Err(error) => Response::error(400, &error),
    }
}

fn save(app: &AppHandle, label: &str, title: &str, name: &str, kind: (&str, &str), bytes: &[u8]) -> Response {
    let Some(window) = app.get_webview_window(label) else {
        return Response::error(400, "Open a Monterrey window to save this file.");
    };
    let file = app
        .dialog()
        .file()
        .set_parent(&window)
        .set_title(title)
        .set_file_name(name)
        .add_filter(kind.0, &[kind.1])
        .blocking_save_file();
    let Some(file) = file else {
        return Response::json(&json!({ "saved": false }));
    };
    let Ok(path) = file.into_path() else {
        return Response::error(400, "Choose a local file to save to.");
    };
    if write_export(&path, bytes).is_err() {
        return Response::error(500, "Monterrey could not save that file. Try another location.");
    }
    Response::json(&json!({ "saved": true }))
}

fn export_name(title: &str) -> String {
    let cleaned: String = title
        .chars()
        .filter(|c| !c.is_control() && !matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|'))
        .take(60)
        .collect();
    let title = cleaned.trim().trim_start_matches('.').trim();
    format!("{} - notes.md", if title.is_empty() { "Book" } else { title })
}

pub(crate) fn write_export(path: &Path, bytes: &[u8]) -> io::Result<()> {
    // The Flatpak file chooser can grant access to just one document, not its containing folder.
    #[cfg(all(target_os = "linux", feature = "flatpak"))]
    if std::env::var_os("XDG_RUNTIME_DIR").is_some_and(|dir| path.starts_with(Path::new(&dir).join("doc"))) {
        return std::fs::write(path, bytes);
    }
    let parent = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
    let mut builder = tempfile::Builder::new();
    // As readable as any new file, not only by its owner: other programs sync these.
    #[cfg(unix)]
    builder.permissions(std::os::unix::fs::PermissionsExt::from_mode(0o666));
    let mut file = builder.tempfile_in(parent)?;
    file.write_all(bytes)?;
    file.as_file().sync_all()?;
    file.persist(path)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dictionary_url_has_only_the_expected_edition_path_and_search_term() {
        let action = Lookup { edition: "fr".into(), term: "été & soleil#".into() };
        let url = action.url().unwrap();
        assert_eq!(url.scheme(), "https");
        assert_eq!(url.host_str(), Some("fr.wiktionary.org"));
        assert_eq!(url.path(), "/w/index.php");
        assert_eq!(url.fragment(), None);
        assert_eq!(url.query_pairs().collect::<Vec<_>>(), vec![("search".into(), action.term.clone().into())]);
        for edition in ["fr.de", "fr/", "EN", "", "en@site", "en:80"] {
            assert!(Lookup { edition: edition.into(), term: action.term.clone() }.url().is_none());
        }
        for term in ["123", "", "one two three four five", "hi\nthere", &"a".repeat(61)] {
            assert!(Lookup { edition: action.edition.clone(), term: term.into() }.url().is_none());
        }
    }

    #[test]
    fn translation_and_dictionary_addresses_are_made_here() {
        let spec: serde_json::Value = serde_json::from_str(include_str!("../../../design/lookup.json")).unwrap();
        let mut checked = 0;
        for case in spec["translateUrl"].as_array().unwrap() {
            let to = case["to"].as_str().unwrap_or_default();
            if !language(to) {
                continue; // The page sends a plain language.
            }
            let field = |name: &str| case[name].as_str().unwrap_or_default().to_owned();
            let action = Translate { service: field("service"), text: field("text"), to: to.into() };
            assert_eq!(action.url().map(String::from).as_deref(), case["url"].as_str(), "{}", case["name"]);
            checked += 1;
        }
        assert!(checked > 1);
        for (text, to) in [(" ".to_owned(), "en"), ("a".repeat(1501), "en"), ("a".into(), "en&x=1"), ("a".into(), "EN")]
        {
            assert!(Translate { service: "google".into(), text, to: to.into() }.url().is_none());
        }
        let word = |term: &str| Lookup { edition: "en".into(), term: term.into() };
        assert_eq!(word("fox’s den/?#").dictionary_app().unwrap().as_str(), "dict://fox%E2%80%99s%20den%2F%3F%23");
        assert!(word("one\ntwo").dictionary_app().is_none());
    }

    #[test]
    fn export_uses_a_filename_suggestion_and_preserves_utf8() {
        assert_eq!(export_name("../.../new: café\n"), "new café - notes.md");
        assert_eq!(export_name(".../"), "Book - notes.md");
        assert_eq!(export_name(&"🧭".repeat(90)).len(), 60 * 4 + " - notes.md".len());
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("notes.md");
        write_export(&path, b"old").unwrap();
        let markdown = "# Reading\n\n> été 🧭\n";
        write_export(&path, markdown.as_bytes()).unwrap();
        assert_eq!(std::fs::read_to_string(path).unwrap(), markdown);
        assert!(write_export(&dir.path().join("missing/notes.md"), b"not saved").is_err());
    }
}
