//! Native actions for the reader. Neither endpoint accepts a destination supplied by the webview.

use std::io::{self, Write};
use std::path::Path;

use monterrey_core::Response;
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
        if !(2..=3).contains(&self.edition.len())
            || !self.edition.bytes().all(|b| b.is_ascii_lowercase())
            || self.term.encode_utf16().count() > 60
            || self.term.split_whitespace().count() > 4
            || !self.term.chars().any(char::is_alphabetic)
            || self.term.chars().any(char::is_control)
        {
            return None;
        }
        let mut url = Url::parse(&format!("https://{}.wiktionary.org/w/index.php", self.edition)).ok()?;
        url.query_pairs_mut().append_pair("search", &self.term);
        Some(url)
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

pub(crate) fn lookup(body: &[u8]) -> Response {
    let Some(url) = serde_json::from_slice::<Lookup>(body).ok().and_then(|lookup| lookup.url()) else {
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
    let Some(window) = app.get_webview_window(label) else {
        return Response::error(400, "Open a reader window to save your notes.");
    };
    let file = app
        .dialog()
        .file()
        .set_parent(&window)
        .set_title("Save notes as Markdown")
        .set_file_name(export_name(&notes.title))
        .add_filter("Markdown", &["md"])
        .blocking_save_file();
    let Some(file) = file else {
        return Response::json(&json!({ "saved": false }));
    };
    let Ok(path) = file.into_path() else {
        return Response::error(400, "Choose a local file to save your notes.");
    };
    if write_export(&path, notes.markdown.as_bytes()).is_err() {
        return Response::error(500, "Monterrey could not save your notes. Try another location.");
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
    let mut file = tempfile::NamedTempFile::new_in(parent)?;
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
