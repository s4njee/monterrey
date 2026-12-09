//! Saves a versioned, data-only palette through a native file picker.

use monterrey_core::Response;
use serde::{Deserialize, Serialize};
use serde_json::json;
use tauri::{AppHandle, Manager};
use tauri_plugin_dialog::DialogExt;

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Palette {
    kind: String,
    version: u32,
    name: String,
    base: String,
    colors: Colours,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Colours {
    bg: String,
    surface: String,
    ink: String,
    accent: String,
}

fn document(body: &[u8]) -> Option<Vec<u8>> {
    if body.len() > 8192 {
        return None;
    }
    let p: Palette = serde_json::from_slice(body).ok()?;
    if p.kind != "monterrey-palette"
        || p.version != 1
        || p.name.trim().is_empty()
        || p.name.encode_utf16().count() > 48
        || p.name.chars().any(char::is_control)
        || !matches!(p.base.as_str(), "paper" | "paper-night" | "slate")
        || [&p.colors.bg, &p.colors.surface, &p.colors.ink, &p.colors.accent].iter().any(|color| {
            let bytes = color.as_bytes();
            bytes.len() != 7 || bytes[0] != b'#' || !bytes[1..].iter().all(u8::is_ascii_hexdigit)
        })
    {
        return None;
    }
    let mut bytes = serde_json::to_vec_pretty(&p).ok()?;
    bytes.push(b'\n');
    Some(bytes)
}

pub(crate) fn export(app: &AppHandle, label: &str, body: &[u8]) -> Response {
    let Some(bytes) = document(body) else { return Response::error(400, "Choose a valid palette to export.") };
    let Some(window) = app.get_webview_window(label) else {
        return Response::error(400, "Open a Monterrey window to export a palette.");
    };
    let file = app
        .dialog()
        .file()
        .set_parent(&window)
        .set_title("Export palette")
        .set_file_name("monterrey-palette.json")
        .add_filter("Monterrey palette", &["json"])
        .blocking_save_file();
    let Some(file) = file else { return Response::json(&json!({"saved": false})) };
    let Ok(path) = file.into_path() else { return Response::error(400, "Choose a local file for the palette.") };
    match crate::note_actions::write_export(&path, &bytes) {
        Ok(()) => Response::json(&json!({"saved": true})),
        Err(_) => Response::error(500, "Could not save the palette. Try another location."),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_only_valid_versioned_palette_data() {
        let mut valid = json!({"kind":"monterrey-palette","version":1,"name":"Cool",
            "base":"slate","colors":{"bg":"#000000","surface":"#111111","ink":"#ffffff","accent":"#55aaff"}});
        let bytes = document(&serde_json::to_vec(&valid).unwrap()).unwrap();
        assert_eq!(serde_json::from_slice::<serde_json::Value>(&bytes).unwrap(), valid);
        valid["colors"]["bg"] = json!("url(https://example.org)");
        assert!(document(&serde_json::to_vec(&valid).unwrap()).is_none());
        valid["colors"]["bg"] = json!("#000000");
        valid["path"] = json!("/tmp/palette.json");
        assert!(document(&serde_json::to_vec(&valid).unwrap()).is_none());
    }
}
