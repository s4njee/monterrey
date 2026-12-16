//! Device-local, single-face SFNT fonts. API callers only supply bytes or a
//! verified content identifier, never a path or a CSS family name.

use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use monterrey_core::{Response, google_fonts};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use tauri::{AppHandle, Manager};
use tauri_plugin_dialog::DialogExt;

const MAX_FONT: u64 = 12 << 20;
const MAX_FONTS: usize = 24;
static IMPORT: Mutex<()> = Mutex::new(());

fn name_and_mime(bytes: &[u8]) -> Option<(String, &'static str)> {
    if bytes.len() as u64 > MAX_FONT {
        return None;
    }
    let mime = match bytes.get(..4)? {
        b"\x00\x01\x00\x00" => "font/ttf",
        b"OTTO" => "font/otf",
        _ => return None,
    };
    let face = ttf_parser::Face::parse(bytes, 0).ok()?;
    if face.number_of_glyphs() < 2
        || (face.tables().glyf.is_none() && face.tables().cff.is_none() && face.tables().cff2.is_none())
    {
        return None;
    }
    let name = [ttf_parser::name_id::TYPOGRAPHIC_FAMILY, ttf_parser::name_id::FAMILY]
        .iter()
        .find_map(|&id| face.names().into_iter().filter(|name| name.name_id == id).find_map(|name| name.to_string()));
    let name = name.unwrap_or_else(|| "Custom font".into());
    let visible: String = name.chars().filter(|c| !c.is_control()).take(72).collect();
    Some((if visible.trim().is_empty() { "Custom font".into() } else { visible.trim().into() }, mime))
}

fn directory(root: &Path) -> PathBuf {
    root.join("reading-fonts")
}

fn file(root: &Path, id: &str) -> Option<PathBuf> {
    let key = id.strip_prefix("local-").or_else(|| id.strip_prefix("google-"))?;
    (key.len() == 24 && key.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)))
        .then(|| directory(root).join(format!("{id}.font")))
}

fn safe_dir(root: &Path) -> bool {
    directory(root).symlink_metadata().is_ok_and(|meta| meta.is_dir())
}

fn bytes(path: &Path) -> Option<Vec<u8>> {
    if !path.symlink_metadata().is_ok_and(|meta| meta.is_file() && meta.len() <= MAX_FONT) {
        return None;
    }
    let mut data = Vec::new();
    File::open(path).ok()?.take(MAX_FONT + 1).read_to_end(&mut data).ok()?;
    (data.len() as u64 <= MAX_FONT).then_some(data)
}

fn response(value: &Value) -> Response {
    Response { cache: Some("no-store"), ..Response::json(value) }
}

fn font_info(id: &str, parsed_name: &str) -> Value {
    if id.starts_with("google-") {
        let name = google_fonts::get(id).map_or(parsed_name, |font| font.name());
        json!({ "id": id, "name": name, "source": "google" })
    } else {
        json!({ "id": id, "name": parsed_name })
    }
}

pub(crate) fn list(root: &Path) -> Response {
    let mut fonts = Vec::new();
    if safe_dir(root)
        && let Ok(entries) = fs::read_dir(directory(root))
    {
        for entry in entries.flatten().take(MAX_FONTS * 3) {
            let path = entry.path();
            if let Some(id) = path.file_stem().and_then(|name| name.to_str())
                && file(root, id).as_ref() == Some(&path)
                && let Some((name, _)) = bytes(&path).and_then(|data| name_and_mime(&data))
            {
                fonts.push(font_info(id, &name));
            }
        }
    }
    fonts.sort_by(|a, b| {
        a["name"].as_str().cmp(&b["name"].as_str()).then_with(|| a["id"].as_str().cmp(&b["id"].as_str()))
    });
    response(&json!({ "fonts": fonts }))
}

pub(crate) fn google_catalog() -> Response {
    let fonts =
        google_fonts::families().iter().map(|font| json!({ "id": font.id(), "name": font.name() })).collect::<Vec<_>>();
    response(&json!({ "fonts": fonts }))
}

pub(crate) fn install_google(root: &Path, body: &[u8]) -> Response {
    let Ok(id) = serde_json::from_slice::<String>(body) else {
        return Response::error(400, "Choose a Google font from the search results.");
    };
    install_catalog_font(root, &id, |font| font.download())
}

fn install_catalog_font(
    root: &Path,
    id: &str,
    download: impl FnOnce(&google_fonts::GoogleFont) -> Result<Vec<u8>, &'static str>,
) -> Response {
    let Some(font) = google_fonts::get(id) else {
        return Response::error(404, "This font is not in the Google Fonts catalog.");
    };
    if safe_dir(root) && file(root, id).and_then(|path| bytes(&path)).and_then(|data| name_and_mime(&data)).is_some() {
        return response(&font_info(id, font.name()));
    }
    match download(font) {
        Ok(data) => import_managed(root, &data, Some(id)),
        Err(reason) => Response::error(502, reason),
    }
}

pub(crate) fn pick_and_import(app: &AppHandle, label: &str, root: &Path) -> Response {
    let Some(window) = app.get_webview_window(label) else {
        return Response::error(400, "Open a Monterrey window to import a font.");
    };
    let selected = app
        .dialog()
        .file()
        .set_parent(&window)
        .set_title("Import reading font")
        .add_filter("TrueType and OpenType fonts", &["ttf", "otf"])
        .blocking_pick_file();
    let Some(selected) = selected else { return response(&Value::Null) };
    let Ok(path) = selected.into_path() else { return Response::error(400, "Choose a local font file.") };
    let Ok(file) = File::open(path) else { return Response::error(400, "Could not open the selected font.") };
    let Ok(meta) = file.metadata() else { return Response::error(400, "Could not read the selected font.") };
    if !meta.is_file() || meta.len() > MAX_FONT {
        return Response::error(413, "Choose a regular font file up to 12 MiB.");
    }
    let mut data = Vec::new();
    if file.take(MAX_FONT + 1).read_to_end(&mut data).is_err() {
        return Response::error(400, "Could not read the selected font.");
    }
    import(root, &data)
}

fn import(root: &Path, data: &[u8]) -> Response {
    import_managed(root, data, None)
}

fn import_managed(root: &Path, data: &[u8], catalog_id: Option<&str>) -> Response {
    if data.len() as u64 > MAX_FONT {
        return Response::error(413, "Choose a font file up to 12 MiB.");
    }
    let Some((name, _)) = name_and_mime(data) else {
        return Response::error(400, "Choose a valid single-face TrueType (.ttf) or OpenType (.otf) font.");
    };
    let id = catalog_id
        .map(str::to_owned)
        .unwrap_or_else(|| format!("local-{}", &format!("{:x}", Sha256::digest(data))[..24]));
    let path = file(root, &id).expect("verified font identifier");
    let _guard = IMPORT.lock().unwrap_or_else(|error| error.into_inner());
    if fs::create_dir_all(directory(root)).is_err() || !safe_dir(root) {
        return Response::error(507, "Could not open the local font directory.");
    }
    let existing = match path.symlink_metadata() {
        Ok(meta) if meta.is_file() => true,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => false,
        _ => return Response::error(507, "Could not save this font on the device."),
    };
    if existing && bytes(&path).is_some_and(|bytes| name_and_mime(&bytes).is_some()) {
        return response(&font_info(&id, &name));
    }
    if !existing
        && fs::read_dir(directory(root)).is_ok_and(|entries| {
            entries.flatten().filter(|entry| entry.path().extension().is_some_and(|ext| ext == "font")).count()
                >= MAX_FONTS
        })
    {
        return Response::error(409, "Remove an existing local font before importing another.");
    }
    let save = || -> std::io::Result<()> {
        let mut temporary = tempfile::NamedTempFile::new_in(directory(root))?;
        temporary.write_all(data)?;
        temporary.as_file().sync_all()?;
        if existing {
            temporary.persist(path)?;
        } else {
            temporary.persist_noclobber(path)?;
        }
        Ok(())
    };
    if save().is_err() {
        return Response::error(507, "Could not save this font on the device.");
    }
    response(&font_info(&id, &name))
}

pub(crate) fn read(root: &Path, id: &str) -> Response {
    if safe_dir(root)
        && let Some(data) = file(root, id).and_then(|path| bytes(&path))
        && let Some((_, mime)) = name_and_mime(&data)
    {
        return Response { cache: Some("no-store"), ..Response::bytes(mime, data) };
    }
    Response::error(404, "This local font is unavailable.")
}

pub(crate) fn remove(root: &Path, id: &str) -> Response {
    let _guard = IMPORT.lock().unwrap_or_else(|error| error.into_inner());
    if safe_dir(root)
        && let Some(path) = file(root, id)
        && path.symlink_metadata().is_ok_and(|meta| meta.is_file())
    {
        return if fs::remove_file(path).is_ok() {
            Response::no_content()
        } else {
            Response::error(507, "Could not remove this local font.")
        };
    }
    Response::error(404, "This local font is unavailable.")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_import_persists_bytes_under_id_and_handles_missing_family() {
        let profile = tempfile::tempdir().unwrap();
        let data = include_bytes!("../../../web/public/fonts/Newsreader.ttf");
        assert_eq!(import(profile.path(), b"bad font").status, 400);
        assert_eq!(import(profile.path(), &vec![0; MAX_FONT as usize + 1]).status, 413);
        let added = serde_json::from_slice::<Value>(&import(profile.path(), data).body).unwrap();
        let id = added["id"].as_str().unwrap();
        assert_eq!(added["name"], "Newsreader");
        assert_eq!(read(profile.path(), id).body, data.as_slice());
        assert_eq!(read(profile.path(), "../Newsreader.ttf").status, 404);
        let known = serde_json::from_slice::<Value>(&list(profile.path()).body).unwrap();
        assert_eq!(known["fonts"][0], added);
        assert_eq!(remove(profile.path(), id).status, 204);
        assert_eq!(read(profile.path(), id).status, 404);
    }

    #[test]
    fn google_install_validates_catalog_and_reuses_the_download_offline() {
        let profile = tempfile::tempdir().unwrap();
        let root = profile.path();
        let font = google_fonts::families().iter().find(|font| font.name() == "Newsreader").unwrap();
        let id = font.id();
        let data = include_bytes!("../../../web/public/fonts/Newsreader.ttf");
        assert_eq!(install_google(root, br#""https://example.com/font.ttf""#).status, 404);
        assert_eq!(install_catalog_font(root, id, |_| Err("offline")).status, 502);
        assert_eq!(install_catalog_font(root, id, |_| Ok(b"wrong format".into())).status, 400);
        let installed = install_catalog_font(root, id, |_| Ok(data.to_vec()));
        let expected = json!({ "id": id, "name": "Newsreader", "source": "google" });
        assert_eq!(serde_json::from_slice::<Value>(&installed.body).unwrap(), expected);
        assert_eq!(read(root, id).body, data.as_slice());
        assert_eq!(serde_json::from_slice::<Value>(&list(root).body).unwrap()["fonts"][0], expected);
        assert_eq!(install_catalog_font(root, id, |_| panic!("cached font must not download")).status, 200);
        fs::write(file(root, id).unwrap(), b"truncated font").unwrap();
        assert_eq!(install_catalog_font(root, id, |_| Ok(data.to_vec())).status, 200);
        assert_eq!(read(root, id).body, data.as_slice());
        assert_eq!(remove(root, id).status, 204);
        assert_eq!(read(root, id).status, 404);
    }
}
