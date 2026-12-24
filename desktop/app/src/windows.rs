//! Windows (D3): any number of them, so a book can have its own. Each remembers
//! its size and position, per book for a book window. The zoom level is shared,
//! and the windows open at quit come back at the next start, so it opens on the
//! last-read page.
//!
//! Kept in `windows.json` in the data folder. On Wayland the compositor places
//! windows, so only sizes are restored there.

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use monterrey_core::profile::{Profile, ProfileFile};
use serde::{Deserialize, Serialize};
use tauri::webview::NewWindowResponse;
use tauri::{AppHandle, LogicalSize, Manager, PhysicalPosition, WebviewUrl, WebviewWindow, WebviewWindowBuilder};

const DEFAULT_SIZE: (f64, f64) = (1200.0, 860.0);
pub const HOME_PAGE: &str = "/gutenberg";
pub const MANGA_PAGE: &str = "/manga";
/// OPDS catalogs the reader added (SA-1).
pub const CATALOGS_PAGE: &str = "/catalogs";
/// Words the reader looked up (B4.7).
pub const WORDS_PAGE: &str = "/words";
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

#[derive(Clone, Default, Serialize, Deserialize)]
struct State {
    /// "main", "library" (other library windows) or "book:<id>".
    #[serde(default)]
    geometry: BTreeMap<String, Geometry>,
    #[serde(default)]
    zoom: f64,
    /// The pages the windows showed at quit, the main window first.
    #[serde(default)]
    session: Vec<String>,
    /// What a start without files opens (B17.1), when the reader chose it.
    #[serde(default, skip_serializing_if = "Option::is_none", deserialize_with = "known_start")]
    start: Option<Start>,
}

/// What Monterrey opens with. Without a choice it's the windows of the last session, or
/// Project Gutenberg when that was only the library.
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Start {
    Book,
    Library,
    Gutenberg,
}

/// A choice this version doesn't know is no choice, rather than an unreadable profile.
fn known_start<'de, D: serde::Deserializer<'de>>(from: D) -> Result<Option<Start>, D::Error> {
    Ok(serde_json::from_value(serde_json::Value::deserialize(from)?).ok())
}

/// The pages to open at a clean start. `last_book` is the book read last, and `there` says
/// whether a book can still be opened: one that can't gives way to the library.
pub fn start_pages(
    start: Option<Start>,
    session: Vec<String>,
    last_book: Option<String>,
    there: impl Fn(&str) -> bool,
) -> Vec<String> {
    let library = || vec!["/".to_string()];
    match start {
        Some(Start::Library) => library(),
        Some(Start::Gutenberg) => vec![HOME_PAGE.into()],
        Some(Start::Book) => last_book.filter(|id| there(id)).map_or_else(library, |id| vec![format!("/read/{id}")]),
        None if session.is_empty() || session.as_slice() == ["/"] => vec![HOME_PAGE.into()],
        None => {
            let pages: Vec<_> = session.into_iter().filter(|page| book_id(page).is_none_or(&there)).collect();
            if pages.is_empty() { library() } else { pages }
        }
    }
}

pub struct Windows {
    profile: Arc<Profile>,
    state: Mutex<State>,
    next: AtomicUsize,
    saved: Mutex<Option<Instant>>,
    session_saved: AtomicBool,
}

impl Windows {
    pub fn load(profile: Arc<Profile>) -> Self {
        let state = profile.load(ProfileFile::Windows);
        Self {
            profile,
            state: Mutex::new(state),
            next: AtomicUsize::new(2),
            saved: Mutex::new(None),
            session_saved: AtomicBool::new(false),
        }
    }

    pub fn restore_profile(&self) -> Result<(), String> {
        self.profile.restore::<State>(ProfileFile::Windows)
    }

    /// Saves at most twice a second (windows send many events while dragged).
    fn save_soon(&self) {
        let Ok(mut saved) = self.saved.lock() else { return };
        if saved.is_some_and(|t| t.elapsed() < Duration::from_millis(500)) {
            return;
        }
        *saved = Some(Instant::now());
        drop(saved);
        if let Ok(state) = self.state.lock() {
            let _ = self.profile.save(ProfileFile::Windows, &*state);
        }
    }

    pub fn zoom(&self) -> f64 {
        let z = self.state.lock().map(|s| s.zoom).unwrap_or(1.0);
        if z > 0.0 { z } else { 1.0 }
    }

    /// Steps the zoom (`step` is -1, 0 for reset, or 1) and returns the new level.
    pub fn step_zoom(&self, step: i32) -> f64 {
        let Ok(mut state) = self.state.lock() else { return 1.0 };
        let current = if state.zoom > 0.0 { state.zoom } else { 1.0 };
        let next = match step {
            0 => 1.0,
            s if s > 0 => ZOOM_STEPS.iter().copied().find(|z| *z > current + 0.001).unwrap_or(current),
            _ => ZOOM_STEPS.iter().rev().copied().find(|z| *z < current - 0.001).unwrap_or(current),
        };
        if next == current {
            return current;
        }
        let mut updated = state.clone();
        updated.zoom = next;
        if self.profile.save(ProfileFile::Windows, &updated).is_ok() {
            *state = updated;
            next
        } else {
            current
        }
    }

    pub fn start(&self) -> Option<Start> {
        self.state.lock().ok()?.start
    }

    pub fn set_start(&self, start: Option<Start>) -> Result<(), String> {
        let mut state = self.state.lock().map_err(|e| e.to_string())?;
        let mut next = state.clone();
        next.start = start;
        self.profile.save(ProfileFile::Windows, &next)?;
        *state = next;
        Ok(())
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
            let mut next = s.clone();
            next.session = pages;
            if self.profile.save(ProfileFile::Windows, &next).is_ok() {
                *s = next;
                self.session_saved.store(true, Ordering::Release);
            }
        }
    }

    /// Reopens catalogs at their list. The pages saved before B13.1 can have a catalog's
    /// key in their address.
    pub fn forget_catalog_pages(&self) {
        let Ok(mut state) = self.state.lock() else { return };
        for page in state.session.iter_mut().filter(|page| page.starts_with(CATALOGS_PAGE)) {
            *page = CATALOGS_PAGE.into();
        }
        if self.profile.save(ProfileFile::Windows, &*state).is_ok() {
            let _ = self.profile.forget_previous(ProfileFile::Windows);
        }
    }

    pub fn session_saved(&self) -> bool {
        self.session_saved.load(Ordering::Acquire)
    }

    /// Remembers a window's size and position under its key.
    pub fn remember(&self, window: &WebviewWindow) {
        if self.profile.blocked() {
            return;
        }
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

/// Set the shared zoom from either the native View menu or desktop Settings.
pub fn apply_zoom(app: &AppHandle, step: i32) -> f64 {
    let zoom = app.state::<Windows>().step_zoom(step);
    for window in app.webview_windows().values() {
        let _ = window.set_zoom(zoom);
        let _ = window.eval("window.dispatchEvent(new Event('monterrey:interface-zoom'))");
    }
    zoom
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
    .on_navigation(crate::security::allow_navigation)
    // A link opened "in a new window" (middle click, window.open) gets one of ours.
    .on_new_window(move |url, _| {
        if crate::security::shell_url(&url) {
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
    #[cfg(feature = "pdf-spike")]
    if let Some(probe) = app.try_state::<crate::typography_probe::Probe>() {
        builder = builder.title("Monterrey Typography Probe");
        #[cfg(target_os = "macos")]
        {
            builder = builder.profile_identifier(probe.webview_profile());
        }
        #[cfg(not(target_os = "macos"))]
        {
            builder = builder.data_directory(probe.webview_dir());
        }
    }
    // GTK would otherwise share one accelerator group across all windows.
    #[cfg(target_os = "linux")]
    {
        builder = builder.menu(crate::menu::build(app, Some(&label))?);
    }
    if label != "main" && geometry.is_none() {
        // Cascade a new window a little from the focused one.
        if let Some(p) = focused(app).and_then(|w| w.outer_position().ok()).filter(|p| p.x != 0 || p.y != 0) {
            builder = builder.position(f64::from(p.x + 32), f64::from(p.y + 32));
        }
    }
    let window = builder.build()?;
    #[cfg(any(target_os = "linux", target_os = "windows"))]
    crate::renderer::observe(&window);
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
    fn a_start_opens_what_was_chosen_and_a_missing_book_gives_way_to_the_library() {
        let pages = |start, session: &[&str], last: Option<&str>| {
            start_pages(start, session.iter().map(|s| s.to_string()).collect(), last.map(String::from), |id| {
                id != "gone"
            })
        };
        // Nothing chosen: as it was before there was a choice.
        assert_eq!(pages(None, &[], Some("a")), [HOME_PAGE]);
        assert_eq!(pages(None, &["/"], Some("a")), [HOME_PAGE]);
        assert_eq!(pages(None, &["/read/a", "/"], None), ["/read/a", "/"]);
        assert_eq!(pages(None, &["/read/gone", "/read/b?x=1"], None), ["/read/b?x=1"]);
        assert_eq!(pages(None, &["/read/gone"], None), ["/"]);
        assert_eq!(pages(Some(Start::Book), &["/notes"], Some("a")), ["/read/a"]);
        assert_eq!(pages(Some(Start::Book), &["/read/b"], Some("gone")), ["/"]);
        assert_eq!(pages(Some(Start::Book), &[], None), ["/"]);
        assert_eq!(pages(Some(Start::Library), &["/read/a"], Some("a")), ["/"]);
        assert_eq!(pages(Some(Start::Gutenberg), &["/read/a"], Some("a")), [HOME_PAGE]);
    }

    #[test]
    fn the_start_is_kept_beside_the_zoom_and_an_unknown_one_is_no_choice() {
        let dir = tempfile::tempdir().unwrap();
        let open = || Windows::load(Arc::new(Profile::new(dir.path().into())));
        let windows = open();
        assert_eq!(windows.start(), None);
        windows.set_start(Some(Start::Library)).unwrap();
        windows.step_zoom(1);
        windows.set_session(vec!["/read/abc".into()]);
        let again = open();
        assert_eq!((again.start(), again.zoom()), (Some(Start::Library), 1.1));
        again.set_start(None).unwrap();
        assert_eq!((open().start(), open().zoom(), open().session().len()), (None, 1.1, 1));
        std::fs::write(dir.path().join("windows.json"), br#"{"schemaVersion":1,"zoom":1.5,"start":"radio"}"#).unwrap();
        assert_eq!((open().start(), open().zoom()), (None, 1.5));
    }

    #[test]
    fn catalog_pages_with_keys_are_forgotten() {
        let dir = std::env::temp_dir().join(format!("monterrey-windows-catalogs-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let primary = dir.join("windows.json");
        std::fs::write(&primary, br#"{"session":["/read/abc","/catalogs?catalog=a&url=http%3A%2F%2Fnas%2FS3CRET"]}"#)
            .unwrap();
        let windows = Windows::load(Arc::new(Profile::new(dir.clone())));
        windows.forget_catalog_pages();
        assert_eq!(windows.session(), ["/read/abc", "/catalogs"]);
        for file in [primary.clone(), primary.with_extension("json.bak")] {
            assert!(!std::fs::read_to_string(file).unwrap().contains("S3CRET"));
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn zoom_steps() {
        let dir = std::env::temp_dir().join(format!("monterrey-windows-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let w = Windows::load(Arc::new(Profile::new(dir.clone())));
        assert_eq!(w.zoom(), 1.0);
        assert_eq!(w.step_zoom(1), 1.1);
        assert_eq!(w.step_zoom(1), 1.25);
        assert_eq!(w.step_zoom(-1), 1.1);
        assert_eq!(w.step_zoom(0), 1.0);
        for _ in 0..20 {
            w.step_zoom(-1);
        }
        assert_eq!(w.zoom(), 0.5);
        assert_eq!(Windows::load(Arc::new(Profile::new(dir.clone()))).zoom(), 0.5, "saved");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn legacy_windows_upgrade_and_future_windows_are_not_overwritten() {
        let dir = std::env::temp_dir().join(format!("monterrey-windows-upgrade-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let primary = dir.join("windows.json");
        let legacy =
            br#"{"geometry":{"main":{"width":900,"height":600,"x":30,"y":50}},"session":["/read/abc","/"],"zoom":1.1}"#;
        std::fs::write(&primary, legacy).unwrap();
        let profile = Arc::new(Profile::new(dir.clone()));
        let windows = Windows::load(profile);
        assert_eq!(windows.session(), ["/read/abc", "/"]);
        assert_eq!(windows.geometry("main").unwrap().height, 600.0);
        assert_eq!(windows.zoom(), 1.1);
        assert_eq!(windows.step_zoom(1), 1.25);
        assert_eq!(std::fs::read(primary.with_extension("json.bak")).unwrap(), legacy);
        let saved: serde_json::Value = serde_json::from_slice(&std::fs::read(&primary).unwrap()).unwrap();
        assert_eq!(saved["schemaVersion"], 1);
        assert_eq!(saved["session"], serde_json::json!(["/read/abc", "/"]));
        assert_eq!(saved["geometry"]["main"]["width"].as_f64(), Some(900.0));

        std::fs::write(&primary, b"{").unwrap();
        let profile = Arc::new(Profile::new(dir.clone()));
        let windows = Windows::load(profile.clone());
        assert_eq!(profile.status()["recovery"]["windows.json"]["backup"], true);
        windows.restore_profile().unwrap();
        windows.set_session(vec!["/do-not-save".into()]);
        assert_eq!(Windows::load(Arc::new(Profile::new(dir.clone()))).session(), ["/read/abc", "/"]);

        let future = br#"{"schemaVersion":500,"zoom":9}"#;
        std::fs::write(&primary, future).unwrap();
        let profile = Arc::new(Profile::new(dir.clone()));
        let windows = Windows::load(profile.clone());
        assert_eq!(profile.status()["recovery"]["windows.json"]["kind"], "newer");
        assert_eq!(windows.step_zoom(1), 1.0);
        windows.set_session(vec!["/do-not-save".into()]);
        assert!(windows.restore_profile().is_err());
        assert_eq!(std::fs::read(&primary).unwrap(), future);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
