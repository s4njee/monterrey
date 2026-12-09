//! Serves the offline frontend under the same origin as the library API.

use monterrey_core::Response;
use tauri::AppHandle;

pub fn serve(app: &AppHandle, path: &str) -> Response {
    let rel = path.trim_start_matches('/');
    let static_file = rel.starts_with("assets/") || rel.starts_with("pdfjs/") || rel.starts_with("fonts/");
    let Some((mime, data)) = read(app, rel, static_file) else {
        return Response::error(404, "asset not found");
    };
    let mime = if rel.starts_with("pdfjs/") {
        match rel.rsplit_once('.').map(|(_, extension)| extension) {
            Some("wasm") => "application/wasm",
            Some("bcmap") => "application/octet-stream",
            Some("icc") => "application/vnd.iccprofile",
            Some("pfb") => "application/x-font-type1",
            Some("ttf") => "font/ttf",
            _ => &mime,
        }
    } else {
        &mime
    };
    let mut response = Response::bytes(mime, data);
    if rel.starts_with("assets/") || rel.starts_with("fonts/") {
        response.cache = Some("max-age=31536000, immutable");
    }
    response
}

#[cfg(not(target_os = "macos"))]
fn read(app: &AppHandle, rel: &str, exact: bool) -> Option<(String, Vec<u8>)> {
    let resolver = app.asset_resolver();
    // Tauri's resolver uses the SPA fallback even for missing static assets.
    if exact && !resolver.iter().any(|(key, _)| key.trim_start_matches('/') == rel) {
        return None;
    }
    let path = if rel.is_empty() { "index.html" } else { rel };
    resolver.get(path.to_string()).map(|asset| (asset.mime_type, asset.bytes))
}

#[cfg(target_os = "macos")]
fn read(app: &AppHandle, rel: &str, exact: bool) -> Option<(String, Vec<u8>)> {
    use std::path::{Component, Path};
    use tauri::{Manager, utils::mime_type::MimeType};

    // The universal executable shares a single frontend in Contents/Resources.
    let resources = app.path().resource_dir().ok()?.join("web");
    let root = if resources.is_dir() {
        resources
    } else {
        // A local cargo run starts from an unbundled executable.
        let executable = std::env::current_exe().ok()?;
        if executable.ancestors().any(|dir| dir.extension().is_some_and(|ext| ext == "app")) {
            return None;
        }
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../web/dist")
    };
    let rel = if rel.is_empty() { "index.html" } else { rel };
    if !Path::new(rel).components().all(|component| matches!(component, Component::Normal(_))) {
        return None;
    }
    let root = root.canonicalize().ok()?;
    let load = |relative: &str| {
        let file = root.join(relative).canonicalize().ok()?;
        if !file.starts_with(&root) || !file.is_file() {
            return None;
        }
        let bytes = std::fs::read(file).ok()?;
        Some((MimeType::parse(&bytes, relative), bytes))
    };
    load(rel).or_else(|| if exact { None } else { load("index.html") })
}
