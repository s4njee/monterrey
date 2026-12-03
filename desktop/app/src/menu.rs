//! The native menu bar (D3): File, Edit, View, Go and Help, with the standard
//! shortcuts. Native actions (windows, zoom, full screen, dialogs) are done
//! here; page actions (Find, Library, shortcuts) are sent to the focused
//! window's page as a `monterrey:command` event (web/src/components/DesktopActions.tsx).
//!
//! The reader's own one-key shortcuts (arrows, Space, T, A, F, Esc) stay in the
//! page: as menu accelerators they would take the keys from text fields.

use std::sync::Arc;

use monterrey_core::Core;
use serde_json::json;
use tauri::menu::{AboutMetadata, Menu, MenuBuilder, MenuItem, PredefinedMenuItem, SubmenuBuilder};
use tauri::{AppHandle, Manager, Runtime, WebviewWindow};

use crate::windows::{self, Windows};

pub fn build<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<Menu<R>> {
    let item = |id: &str, label: &str, accel: Option<&str>| MenuItem::with_id(app, id, label, true, accel);
    let about = AboutMetadata {
        name: Some("Monterrey".into()),
        version: Some(env!("CARGO_PKG_VERSION").into()),
        comments: Some("A small EPUB and comic reader.".into()),
        ..Default::default()
    };

    let file = SubmenuBuilder::new(app, "&File")
        .item(&item("open", "&Open…", Some("CmdOrCtrl+O"))?)
        .item(&item("add-folder", "Add &Folder…", Some("CmdOrCtrl+Shift+O"))?)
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
    let edit = edit.item(&item("find", "&Find…", Some("CmdOrCtrl+F"))?).build()?;

    let view = SubmenuBuilder::new(app, "&View")
        .item(&item("zoom-in", "Zoom &In", Some("CmdOrCtrl+="))?)
        .item(&item("zoom-out", "Zoom &Out", Some("CmdOrCtrl+-"))?)
        .item(&item("zoom-reset", "&Actual Size", Some("CmdOrCtrl+0"))?)
        .separator()
        .item(&item("fullscreen", "&Full Screen", Some(if cfg!(target_os = "macos") { "Ctrl+Cmd+F" } else { "F11" }))?)
        .build()?;

    let go = SubmenuBuilder::new(app, "&Go")
        .item(&item("library", "&Library", Some("Alt+Home"))?)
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
    let window = windows::focused(app);
    match id {
        "open" | "add-folder" => {
            // Dialogs block: keep them off the UI thread.
            let (app, folder) = (app.clone(), id == "add-folder");
            std::thread::spawn(move || {
                let core = app.state::<Arc<Core>>().inner().clone();
                let target = windows::focused(&app);
                if folder {
                    let r = crate::pick_folder(&app, &core);
                    if let Some(w) = target {
                        let detail = String::from_utf8_lossy(&r.body).into_owned();
                        let _ = w.eval(format!(
                            "window.dispatchEvent(new CustomEvent('monterrey:folder-added', {{ detail: {detail} }}))"
                        ));
                    }
                } else {
                    let paths = crate::pick_paths(&app);
                    let (ids, failed) = core.add_paths(&paths);
                    if let Some(w) = target {
                        crate::announce(&w, &ids, &failed);
                    }
                }
            });
        }
        "new-window" => {
            let _ = windows::open(app, None, "/");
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
            let zoom = app.state::<Windows>().step_zoom(step);
            for w in app.webview_windows().values() {
                let _ = w.set_zoom(zoom);
            }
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
        "find" | "library" | "server" | "shortcuts" => {
            if let Some(w) = window {
                command(&w, id);
            }
        }
        _ => {}
    }
}
