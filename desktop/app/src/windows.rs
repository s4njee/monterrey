//! Windows (D3): any number of them, so a book can have its own. Each remembers
//! its size and position, per book for a book window. The zoom level is shared,
//! and the windows open at quit come back at the next start, so it opens on the
//! last-read page.
//!
//! Kept in `windows.json` in the data folder. On Wayland the compositor places
//! windows, so only sizes are restored there.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tauri::webview::NewWindowResponse;
use tauri::{AppHandle, LogicalSize, Manager, PhysicalPosition, WebviewUrl, WebviewWindow, WebviewWindowBuilder};

const DEFAULT_SIZE: (f64, f64) = (1200.0, 860.0);
/// Zoom steps for View ▸ Zoom In / Out.
const ZOOM_STEPS: [f64; 11] = [0.5, 0.67, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5];

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq)]
pub struct Geometry {
    pub width: f64,
    pub height: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub x: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub y: Option<i32>,
    #[serde(default)]
    pub maximized: bool,
}

#[derive(Default, Serialize, Deserialize)]
struct State {
    /// "main", "library" (other library windows) or "book:<id>".
    #[serde(default)]
    geometry: BTreeMap<String, Geometry>,
    #[serde(default)]
    zoom: f64,
    /// The pages the windows showed at quit, the main window first.
    #[serde(default)]
    session: Vec<String>,
}

pub struct Windows {
    file: PathBuf,
    state: Mutex<State>,
    next: AtomicUsize,
    saved: Mutex<Option<Instant>>,
}

impl Windows {
    pub fn load(data_dir: &Path) -> Self {
        let file = data_dir.join("windows.json");
        let state = std::fs::read(&file).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        Self { file, state: Mutex::new(state), next: AtomicUsize::new(2), saved: Mutex::new(None) }
    }

    fn save(&self) {
        let Ok(state) = self.state.lock() else { return };
        if let Ok(bytes) = serde_json::to_vec_pretty(&*state) {
            let tmp = self.file.with_extension("json.tmp");
            if std::fs::write(&tmp, bytes).is_ok() {
                let _ = std::fs::rename(&tmp, &self.file);
            }
        }
        if let Ok(mut saved) = self.saved.lock() {
            *saved = Some(Instant::now());
        }
    }

    /// Saves at most twice a second (windows send many events while dragged).
    fn save_soon(&self) {
        let recent = self.saved.lock().ok().and_then(|s| *s).is_some_and(|t| t.elapsed() < Duration::from_millis(500));
        if !recent {
            self.save();
        }
    }

    pub fn zoom(&self) -> f64 {
        let z = self.state.lock().map(|s| s.zoom).unwrap_or(1.0);
        if z > 0.0 { z } else { 1.0 }
    }

    /// Steps the zoom (`step` is -1, 0 for reset, or 1) and returns the new level.
    pub fn step_zoom(&self, step: i32) -> f64 {
        let current = self.zoom();
        let next = match step {
            0 => 1.0,
            s if s > 0 => ZOOM_STEPS.iter().copied().find(|z| *z > current + 0.001).unwrap_or(current),
            _ => ZOOM_STEPS.iter().rev().copied().find(|z| *z < current - 0.001).unwrap_or(current),
        };
        if let Ok(mut s) = self.state.lock() {
            s.zoom = next;
        }
        self.save();
        next
    }

    pub fn session(&self) -> Vec<String> {
        self.state.lock().map(|s| s.session.clone()).unwrap_or_default()
    }

    /// Records the windows open now (at quit), the main window first.
    pub fn remember_session(&self, app: &AppHandle) {
        let mut windows: Vec<(String, String)> =
            app.webview_windows().into_iter().map(|(label, w)| (label, page_of(&w))).collect();
        windows
            .sort_by_key(|(label, _)| (label != "main", label.trim_start_matches('w').parse::<usize>().unwrap_or(0)));
        self.set_session(windows.into_iter().map(|(_, page)| page).collect());
    }

    pub fn set_session(&self, pages: Vec<String>) {
        if let Ok(mut s) = self.state.lock() {
            s.session = pages;
        }
        self.save();
    }

    /// Remembers a window's size and position under its key.
    pub fn remember(&self, window: &WebviewWindow) {
        let key = key_for(window.label(), &page_of(window));
        let maximized = window.is_maximized().unwrap_or(false);
        let scale = window.scale_factor().unwrap_or(1.0);
        let size = window.inner_size().ok().map(|s| s.to_logical::<f64>(scale));
        let position = window.outer_position().ok().filter(|p| p.x != 0 || p.y != 0);
        if let Ok(mut s) = self.state.lock() {
            let old = s.geometry.get(&key).copied();
            let (width, height) = match (maximized, size, old) {
                // Keep the size to come back to from maximized.
                (true, _, Some(o)) => (o.width, o.height),
                (_, Some(sz), _) if sz.width >= 200.0 && sz.height >= 200.0 => (sz.width, sz.height),
                (_, _, Some(o)) => (o.width, o.height),
                _ => DEFAULT_SIZE,
            };
            let (x, y) = match (maximized, position, old) {
                (false, Some(p), _) => (Some(p.x), Some(p.y)),
                (_, _, Some(o)) => (o.x, o.y),
                _ => (None, None),
            };
            s.geometry.insert(key, Geometry { width, height, x, y, maximized });
        }
        self.save_soon();
    }

    fn geometry(&self, key: &str) -> Option<Geometry> {
        self.state.lock().ok()?.geometry.get(key).copied()
    }

    fn next_label(&self) -> String {
        format!("w{}", self.next.fetch_add(1, Ordering::Relaxed))
    }
}

/// The book a page shows, if it's a book's detail or reader.
pub fn book_id(page: &str) -> Option<&str> {
    let rest = page.strip_prefix("/read/").or_else(|| page.strip_prefix("/books/"))?;
    let id = rest.split(['/', '?', '#']).next()?;
    (!id.is_empty()).then_some(id)
}

/// Where a window's geometry is kept: the main window has its own; another
/// window showing a book keeps one per book.
pub fn key_for(label: &str, page: &str) -> String {
    if label == "main" {
        return "main".into();
    }
    match book_id(page) {
        Some(id) => format!("book:{id}"),
        None => "library".into(),
    }
}

/// The page a window shows (path and query), e.g. "/read/abc".
pub fn page_of(window: &WebviewWindow) -> String {
    window
        .url()
        .map(|u| match u.query() {
            Some(q) if !q.is_empty() => format!("{}?{q}", u.path()),
            _ => u.path().to_string(),
        })
        .unwrap_or_else(|_| "/".into())
}

/// The window to act on: the focused one, else the main one, else any.
pub fn focused(app: &AppHandle) -> Option<WebviewWindow> {
    let all = app.webview_windows();
    all.values()
        .find(|w| w.is_focused().unwrap_or(false))
        .cloned()
        .or_else(|| all.get("main").cloned())
        .or_else(|| all.values().next().cloned())
}

/// Opens a window on `page` ("/", "/read/<id>"…). `label` is "main" for the
/// first window; others get a fresh one.
pub fn open(app: &AppHandle, label: Option<&str>, page: &str) -> tauri::Result<WebviewWindow> {
    let windows = app.state::<Windows>();
    let label = label.map(String::from).unwrap_or_else(|| windows.next_label());
    let page = if page.starts_with('/') { page.to_string() } else { "/".into() };
    let geometry = windows.geometry(&key_for(&label, &page)).or_else(|| windows.geometry("main"));
    let (width, height) = geometry.map_or(DEFAULT_SIZE, |g| (g.width, g.height));
    let handle = app.clone();
    let mut builder = WebviewWindowBuilder::new(
        app,
        &label,
        WebviewUrl::CustomProtocol(format!("monterrey://localhost{page}").parse().map_err(tauri::Error::InvalidUrl)?),
    )
    .title("Monterrey")
    .inner_size(width, height)
    .min_inner_size(420.0, 360.0)
    .background_color(tauri::window::Color(0xF5, 0xEE, 0xE1, 0xFF))
    .initialization_script(crate::init_script())
    // A link opened "in a new window" (middle click, window.open) gets one of ours.
    .on_new_window(move |url, _| {
        if url.scheme() == "monterrey" {
            let page = match url.query() {
                Some(q) => format!("{}?{q}", url.path()),
                None => url.path().to_string(),
            };
            let app = handle.clone();
            std::thread::spawn(move || {
                let _ = open(&app, None, &page);
            });
        }
        NewWindowResponse::Deny
    });
    if label != "main" && geometry.is_none() {
        // Cascade a new window a little from the focused one.
        if let Some(p) = focused(app).and_then(|w| w.outer_position().ok()).filter(|p| p.x != 0 || p.y != 0) {
            builder = builder.position(f64::from(p.x + 32), f64::from(p.y + 32));
        }
    }
    let window = builder.build()?;
    if let Some(g) = geometry {
        if let (Some(x), Some(y)) = (g.x, g.y)
            && on_a_monitor(&window, x, y)
        {
            let _ = window.set_position(PhysicalPosition::new(x, y));
        }
        let _ = window.set_size(LogicalSize::new(g.width, g.height));
        if g.maximized {
            let _ = window.maximize();
        }
    }
    let zoom = windows.zoom();
    if (zoom - 1.0).abs() > 0.001 {
        let _ = window.set_zoom(zoom);
    }
    Ok(window)
}

/// Whether a saved position is still on a connected monitor.
fn on_a_monitor(window: &WebviewWindow, x: i32, y: i32) -> bool {
    window.available_monitors().unwrap_or_default().iter().any(|m| {
        let (p, s) = (m.position(), m.size());
        x >= p.x && y >= p.y && x < p.x + s.width as i32 - 64 && y < p.y + s.height as i32 - 64
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys() {
        assert_eq!(book_id("/read/abc"), Some("abc"));
        assert_eq!(book_id("/books/abc?x=1"), Some("abc"));
        assert_eq!(book_id("/"), None);
        assert_eq!(key_for("main", "/read/abc"), "main");
        assert_eq!(key_for("w3", "/read/abc"), "book:abc");
        assert_eq!(key_for("w3", "/server"), "library");
    }

    #[test]
    fn zoom_steps() {
        let dir = std::env::temp_dir().join(format!("monterrey-windows-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let w = Windows::load(&dir);
        assert_eq!(w.zoom(), 1.0);
        assert_eq!(w.step_zoom(1), 1.1);
        assert_eq!(w.step_zoom(1), 1.25);
        assert_eq!(w.step_zoom(-1), 1.1);
        assert_eq!(w.step_zoom(0), 1.0);
        for _ in 0..20 {
            w.step_zoom(-1);
        }
        assert_eq!(w.zoom(), 0.5);
        assert_eq!(Windows::load(&dir).zoom(), 0.5, "saved");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
