//! The native menu bar (D3): File, Edit, View, Go and Help, with the standard
//! shortcuts. Native actions (windows, zoom, full screen, dialogs) are done
//! here; page actions (Find, Library, shortcuts) are sent to the focused
//! window's page as a `monterrey:command` event (web/src/components/DesktopActions.tsx).
//!
//! The reader's own one-key shortcuts (arrows, Space, T, A, F, Esc) stay in the
//! page: as menu accelerators they would take the keys from text fields.

use serde_json::json;
use tauri::menu::{AboutMetadata, Menu, MenuBuilder, MenuItem, PredefinedMenuItem, SubmenuBuilder};
use tauri::{AppHandle, Manager, Runtime, WebviewWindow};

use crate::windows::{self, Windows};

/// The version and commit, as About shows them. Release builds set `MONTERREY_VERSION` (which
/// can name a candidate, 1.2.3-rc.1) and `MONTERREY_COMMIT`; a local build says `<version>-dev`.
pub fn version_label() -> String {
    let version = option_env!("MONTERREY_VERSION")
        .filter(|v| !v.is_empty())
        .map_or_else(|| format!("{}-dev", env!("CARGO_PKG_VERSION")), str::to_string);
    match option_env!("MONTERREY_COMMIT").filter(|c| !c.is_empty()) {
        Some(commit) => format!("{version} ({commit})"),
        None => version,
    }
}

pub fn build<R: Runtime>(app: &AppHandle<R>, window: Option<&str>) -> tauri::Result<Menu<R>> {
    let item = |id: &str, label: &str, accel: Option<&str>| {
        let id = window.map_or_else(|| id.to_string(), |window| format!("{window}:{id}"));
        MenuItem::with_id(app, id, label, true, accel)
    };
    let about = AboutMetadata {
        name: Some("Monterrey".into()),
        version: Some(version_label()),
        comments: Some("A small EPUB, PDF and comic reader.".into()),
        ..Default::default()
    };

    let file = SubmenuBuilder::new(app, "&File")
        .item(&item("open", "&Open…", Some("CmdOrCtrl+O"))?)
        .item(&item("add-folder", "Add &Folder…", Some("CmdOrCtrl+Shift+O"))?)
        .item(&item("open-image-folder", "Open &Image Folder…", None)?)
        .separator()
        .item(&item("new-window", "&New Window", Some("CmdOrCtrl+N"))?)
        .item(&item("open-in-new-window", "Open in New &Window", Some("CmdOrCtrl+Shift+N"))?)
        .separator()
        .item(&item("close-window", "&Close Window", Some("CmdOrCtrl+W"))?)
        .item(&item("quit", "&Quit", Some("CmdOrCtrl+Q"))?)
        .build()?;

    // On Linux and Windows the webview handles Copy, Paste and Select All
    // itself; menu items for them would take those keys from it.
    let mut edit = SubmenuBuilder::new(app, "&Edit");
    if cfg!(target_os = "macos") {
        edit = edit
            .item(&PredefinedMenuItem::undo(app, None)?)
            .item(&PredefinedMenuItem::redo(app, None)?)
            .separator()
            .item(&PredefinedMenuItem::cut(app, None)?)
            .item(&PredefinedMenuItem::copy(app, None)?)
            .item(&PredefinedMenuItem::paste(app, None)?)
            .item(&PredefinedMenuItem::select_all(app, None)?)
            .separator();
    }
    let mut edit = edit.item(&item("find", "&Find…", Some("CmdOrCtrl+F"))?);
    if !cfg!(target_os = "macos") {
        edit = edit.separator().item(&item("settings", "&Settings…", Some("CmdOrCtrl+Comma"))?);
    }
    let edit = edit.build()?;

    let manga_direction = SubmenuBuilder::new(app, "Manga Reading Direction")
        .item(&item("comic-direction-rtl", "Right to Left", None)?)
        .item(&item("comic-direction-ltr", "Left to Right", None)?)
        .item(&item("comic-direction-book", "From the Comic", None)?)
        .build()?;
    let view = SubmenuBuilder::new(app, "&View")
        .item(&item("zoom-in", "Zoom &In", Some("CmdOrCtrl+="))?)
        .item(&item("zoom-out", "Zoom &Out", Some("CmdOrCtrl+-"))?)
        .item(&item("zoom-reset", "&Actual Size", Some("CmdOrCtrl+0"))?)
        .separator()
        .item(&item("fullscreen", "&Full Screen", Some(if cfg!(target_os = "macos") { "Ctrl+Cmd+F" } else { "F11" }))?)
        .separator()
        .item(&manga_direction)
        .build()?;

    let go = SubmenuBuilder::new(app, "&Go")
        .item(&item("library", "&Library", Some("Alt+Home"))?)
        .item(&item("gutenberg", "Project &Gutenberg", None)?)
        .item(&item("manga", "&Manga", None)?)
        .item(&item("catalogs", "&Catalogs", None)?)
        .item(&item("server", "&Server", None)?)
        .separator()
        .item(&item("back", "&Back", Some(if cfg!(target_os = "macos") { "Cmd+[" } else { "Alt+Left" }))?)
        .item(&item("forward", "&Forward", Some(if cfg!(target_os = "macos") { "Cmd+]" } else { "Alt+Right" }))?)
        .build()?;

    let help = SubmenuBuilder::new(app, "&Help")
        .item(&item("shortcuts", "&Keyboard Shortcuts", Some("CmdOrCtrl+/"))?)
        .separator()
        .item(&PredefinedMenuItem::about(app, Some("&About Monterrey"), Some(about))?)
        .build()?;

    let mut menu = MenuBuilder::new(app);
    if cfg!(target_os = "macos") {
        // macOS puts the app's own menu first.
        let app_menu = SubmenuBuilder::new(app, "Monterrey")
            .item(&PredefinedMenuItem::about(app, None, None)?)
            .separator()
            .item(&item("settings", "Settings…", Some("CmdOrCtrl+Comma"))?)
            .separator()
            .item(&PredefinedMenuItem::hide(app, None)?)
            .item(&PredefinedMenuItem::hide_others(app, None)?)
            .separator()
            .item(&PredefinedMenuItem::quit(app, None)?)
            .build()?;
        menu = menu.item(&app_menu);
    }
    menu.items(&[&file, &edit, &view, &go, &help]).build()
}

/// Sends a command to a window's page (see `useDesktopCommands` in the web app).
pub fn command(window: &WebviewWindow, name: &str) {
    let detail = json!(name);
    let _ = window.eval(format!("window.dispatchEvent(new CustomEvent('monterrey:command', {{ detail: {detail} }}))"));
}

pub fn handle(app: &AppHandle, id: &str) {
    let (window, id) = match id.split_once(':') {
        Some((label, id)) => (app.get_webview_window(label), id),
        None => (windows::focused(app), id),
    };
    match id {
        "open" | "add-folder" | "open-image-folder" => {
            // Dialogs block: keep them off the UI thread.
            let app = app.clone();
            let mode = match id {
                "add-folder" => crate::OpenMode::Library,
                "open-image-folder" => crate::OpenMode::Images,
                _ => crate::OpenMode::Files,
            };
            let label = window.map(|window| window.label().to_string());
            std::thread::spawn(move || {
                crate::open_dialog(&app, label.as_deref(), mode);
            });
        }
        "new-window" => {
            let _ = windows::open(app, None, windows::HOME_PAGE);
        }
        "open-in-new-window" => {
            let page = window.as_ref().map(windows::page_of).unwrap_or_else(|| "/".into());
            let _ = windows::open(app, None, &page);
        }
        "close-window" => {
            if let Some(w) = window {
                let _ = w.close();
            }
        }
        "quit" => {
            app.state::<Windows>().remember_session(app);
            app.exit(0);
        }
        "zoom-in" | "zoom-out" | "zoom-reset" => {
            let step = match id {
                "zoom-in" => 1,
                "zoom-out" => -1,
                _ => 0,
            };
            windows::apply_zoom(app, step);
        }
        "fullscreen" => {
            if let Some(w) = window {
                let on = w.is_fullscreen().unwrap_or(false);
                let _ = w.set_fullscreen(!on);
            }
        }
        "back" | "forward" => {
            if let Some(w) = window {
                let _ = w.eval(if id == "back" { "history.back()" } else { "history.forward()" });
            }
        }
        "find"
        | "library"
        | "gutenberg"
        | "manga"
        | "catalogs"
        | "server"
        | "shortcuts"
        | "settings"
        | "comic-direction-rtl"
        | "comic-direction-ltr"
        | "comic-direction-book" => {
            if let Some(w) = window {
                command(&w, id);
            }
        }
        _ => {}
    }
}
