//! Monterrey Desktop: the web reader (`web/`, embedded at build time) in the
//! system webview, served with the local API over the `monterrey://` scheme.
//! No localhost port is opened.
//!
//!   monterrey [book.epub | comic.cbz | comic.cbr | folder]…
//!
//! Files given on the command line or dropped on a window are added to the
//! library and opened; folders become library folders. A second start hands its
//! files to the running app (`single.rs`). Without files, the windows open at
//! the last quit come back (`windows.rs`), so it opens on the last-read page.
//!
//! A Monterrey server can be signed in to from the Server page (D2); its device
//! token is kept in the OS keychain (`keychain.rs`) and synced in the background.
//! The menu bar is in `menu.rs` (D3).

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod keychain;
mod menu;
#[cfg(feature = "perf")]
mod perf;
mod single;
mod windows;

use std::path::PathBuf;
use std::sync::{Arc, mpsc};
use std::time::Duration;

use monterrey_core::{Core, Request, Response, Store};
use serde_json::{Value, json};
use tauri::http;
use tauri::{AppHandle, DragDropEvent, Manager, RunEvent, WebviewWindow, WindowEvent};
use tauri_plugin_dialog::DialogExt;

use crate::windows::Windows;

/// Tells the web app it's running in the desktop shell (see web/src/platform.ts).
const INIT_SCRIPT: &str = "window.__MONTERREY_DESKTOP__ = { version: 1 };";

fn main() {
    keep_menu_in_window();
    let args: Vec<PathBuf> = std::env::args_os().skip(1).map(PathBuf::from).collect();
    // Already running: it opens the files (or comes forward) instead.
    if single::forward(&args) {
        return;
    }

    let builder = tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .menu(menu::build)
        .on_menu_event(|app, event| menu::handle(app, event.id().as_ref()))
        .register_asynchronous_uri_scheme_protocol("monterrey", |ctx, request, responder| {
            let app = ctx.app_handle().clone();
            // Book files and dialogs can take a while: never block the UI thread.
            std::thread::spawn(move || responder.respond(serve(&app, &request)));
        });
    #[cfg(feature = "perf")]
    let builder = builder.manage(perf::Perf::default());

    builder
        .setup(move |app| {
            let data = app.path().app_data_dir()?;
            let cache = app.path().app_cache_dir()?;
            app.manage(Windows::load(&data));
            let core = Arc::new(Core::with_secrets(Store::open(data, cache), Box::new(keychain::Keychain::open())));
            app.manage(core.clone());
            let handle = app.handle().clone();
            core.server.set_notify(Box::new(move || {
                for w in handle.webview_windows().values() {
                    let _ = w.eval("window.dispatchEvent(new Event('monterrey:library-changed'))");
                }
            }));
            core.start_sync();

            let handle = app.handle().clone();
            single::listen(move |message| opened_elsewhere(&handle, &message.paths));

            let (ids, failed) = core.add_paths(&args);
            for (path, error) in &failed {
                eprintln!("monterrey: {}: {error}", path.display());
            }
            let session = app.state::<Windows>().session();
            let pages = match ids.first() {
                Some(id) => vec![format!("/read/{id}")],
                None if args.is_empty() && !session.is_empty() => session,
                None => vec!["/".into()],
            };
            for (i, page) in pages.iter().enumerate() {
                windows::open(app.handle(), (i == 0).then_some("main"), page)?;
            }
            Ok(())
        })
        .on_window_event(|window, event| {
            let app = window.app_handle();
            let Some(webview) = app.get_webview_window(window.label()) else { return };
            match event {
                WindowEvent::DragDrop(DragDropEvent::Drop { paths, .. }) => {
                    let (app, paths) = (app.clone(), paths.clone());
                    std::thread::spawn(move || {
                        let core = app.state::<Arc<Core>>();
                        let (ids, failed) = core.add_paths(&paths);
                        announce(&webview, &ids, &failed);
                    });
                }
                WindowEvent::Moved(_) | WindowEvent::Resized(_) => app.state::<Windows>().remember(&webview),
                WindowEvent::CloseRequested { .. } => {
                    let windows = app.state::<Windows>();
                    windows.remember(&webview);
                    // The last window: the app quits, so this is what to reopen.
                    if app.webview_windows().len() <= 1 {
                        windows.set_session(vec![windows::page_of(&webview)]);
                    }
                }
                _ => {}
            }
        })
        .build(tauri::generate_context!())
        .expect("Monterrey couldn't start")
        .run(|app, event| {
            if let RunEvent::Exit = event {
                flush(app);
            }
        });
}

/// KDE's global menu (`appmenu-gtk-module`, loaded through `GTK_MODULES`)
/// recurses without end when muda attaches a menu bar, and the app dies of a
/// stack overflow. Without the module the menu bar stays in the window.
/// Runs first in `main`, before GTK and any other thread start.
fn keep_menu_in_window() {
    if cfg!(target_os = "linux")
        && let Ok(modules) = std::env::var("GTK_MODULES")
        && modules.contains("appmenu-gtk-module")
    {
        let kept: Vec<&str> = modules.split(':').filter(|m| !m.is_empty() && *m != "appmenu-gtk-module").collect();
        // SAFETY: single-threaded here; nothing else reads the environment yet.
        unsafe {
            std::env::set_var("GTK_MODULES", kept.join(":"));
            std::env::remove_var("UBUNTU_MENUPROXY");
        }
    }
}

/// Files from a second start (`monterrey book.epub` while running).
fn opened_elsewhere(app: &AppHandle, paths: &[PathBuf]) {
    let core = app.state::<Arc<Core>>().inner().clone();
    let (ids, failed) = core.add_paths(paths);
    let window = windows::focused(app);
    if let Some(w) = &window {
        let _ = w.unminimize();
        let _ = w.set_focus();
        announce(w, &ids, &failed);
    } else if let Some(id) = ids.first() {
        let _ = windows::open(app, Some("main"), &format!("/read/{id}"));
    }
}

/// Sends the last reading position before quitting, waiting at most two seconds.
fn flush(app: &AppHandle) {
    let core = app.state::<Arc<Core>>().inner().clone();
    if core.server.client().is_none() {
        return;
    }
    let (done, wait) = mpsc::channel();
    std::thread::spawn(move || {
        let _ = core.sync_now(true);
        let _ = done.send(());
    });
    let _ = wait.recv_timeout(Duration::from_secs(2));
}

/// The page's start-up script. Debug builds also run `$MONTERREY_DEV_SCRIPT`
/// (a JavaScript file), which the desktop checks use to drive the reader.
pub(crate) fn init_script() -> String {
    let mut script = INIT_SCRIPT.to_string();
    if cfg!(debug_assertions)
        && let Some(extra) = std::env::var_os("MONTERREY_DEV_SCRIPT").and_then(|p| std::fs::read_to_string(p).ok())
    {
        script.push_str("\nif (window.top === window) {\n");
        script.push_str(&extra);
        script.push_str("\n}");
    }
    #[cfg(feature = "perf")]
    if let Some(extra) = perf::script() {
        script.push_str("\nif (window.top === window) {\n");
        script.push_str(&extra);
        script.push_str("\n}");
    }
    script
}

/// Tells a page what was just added (it opens the first book or shows the problems).
pub(crate) fn announce(window: &WebviewWindow, ids: &[String], failed: &[(PathBuf, String)]) {
    let detail = opened_json(ids, failed);
    let _ = window.eval(format!("window.dispatchEvent(new CustomEvent('monterrey:opened', {{ detail: {detail} }}))"));
}

fn opened_json(ids: &[String], failed: &[(PathBuf, String)]) -> Value {
    let failed: Vec<Value> = failed
        .iter()
        .map(|(p, e)| json!({"path": p, "name": p.file_name().map(|n| n.to_string_lossy().into_owned()), "error": e}))
        .collect();
    json!({"ids": ids, "failed": failed})
}

fn serve(app: &AppHandle, request: &http::Request<Vec<u8>>) -> http::Response<Vec<u8>> {
    let uri = request.uri();
    let path = uri.path();
    let method = request.method().as_str();
    let response = if path.starts_with("/api/") {
        let core = app.state::<Arc<Core>>();
        match (method, path) {
            ("POST", "/api/local/pick-files") => {
                let (ids, failed) = core.add_paths(&pick_paths(app));
                Response::json(&opened_json(&ids, &failed))
            }
            ("POST", "/api/local/pick-folder") => pick_folder(app, &core),
            // Ctrl/middle click on a book: a window of its own.
            ("POST", "/api/local/windows") => {
                let body: Value = serde_json::from_slice(request.body()).unwrap_or(Value::Null);
                match windows::open(app, None, body["page"].as_str().unwrap_or("/")) {
                    Ok(_) => Response::no_content(),
                    Err(e) => Response::error(500, &e.to_string()),
                }
            }
            // Debug builds: lets MONTERREY_DEV_SCRIPT report back to the terminal.
            ("POST", "/api/local/dev-log") if cfg!(debug_assertions) => {
                eprintln!("[page] {}", String::from_utf8_lossy(request.body()));
                Response::no_content()
            }
            // Debug builds: runs a menu item (the desktop checks can't click the menu bar).
            ("POST", "/api/local/dev-menu") if cfg!(debug_assertions) => {
                menu::handle(app, uri.query().unwrap_or(""));
                std::thread::sleep(Duration::from_millis(600));
                let open: Vec<Value> = app
                    .webview_windows()
                    .iter()
                    .map(|(label, w)| json!({"label": label, "page": windows::page_of(w)}))
                    .collect();
                Response::json(&json!({"windows": open}))
            }
            #[cfg(feature = "perf")]
            ("POST", p) if p.starts_with("/api/local/perf/") => perf::handle(app, p, request.body()),
            _ => core.handle(&Request { method, path, query: uri.query().unwrap_or(""), body: request.body() }),
        }
    } else {
        asset(app, path)
    };
    let mut builder = http::Response::builder()
        .status(response.status)
        .header("Content-Type", &response.mime)
        .header("Cache-Control", response.cache.unwrap_or("no-cache"));
    if response.mime.starts_with("text/html") {
        // The reader's pages are trusted (ours and the book's); keep them off the network.
        builder = builder.header("Referrer-Policy", "no-referrer");
    }
    builder.body(response.body).unwrap_or_else(|_| http::Response::new(Vec::new()))
}

/// The embedded web app, with the single-page-app fallback to index.html.
fn asset(app: &AppHandle, path: &str) -> Response {
    let resolver = app.asset_resolver();
    let rel = path.trim_start_matches('/');
    let found = (!rel.is_empty()).then(|| resolver.get(rel.to_string())).flatten();
    match found.or_else(|| resolver.get("index.html".into())) {
        Some(a) => {
            let mut r = Response::bytes(&a.mime_type, a.bytes);
            // Hashed build files never change; fonts rarely.
            if rel.starts_with("assets/") || rel.starts_with("fonts/") {
                r.cache = Some("max-age=31536000, immutable");
            }
            r
        }
        None => Response::error(404, "not found"),
    }
}

/// The system's Open dialog. Blocks: call it off the UI thread.
pub(crate) fn pick_paths(app: &AppHandle) -> Vec<PathBuf> {
    let picked = app
        .dialog()
        .file()
        .set_title("Open books")
        .add_filter("Books and comics", &["epub", "cbz", "cbr"])
        .blocking_pick_files();
    picked.unwrap_or_default().into_iter().filter_map(|p| p.into_path().ok()).collect()
}

/// The system's folder dialog; adds and scans the folder. Blocks.
pub(crate) fn pick_folder(app: &AppHandle, core: &Core) -> Response {
    let Some(folder) = app.dialog().file().set_title("Add a folder to your library").blocking_pick_folder() else {
        return Response::json(&json!({"cancelled": true}));
    };
    let Ok(path) = folder.into_path() else { return Response::error(400, "that folder can't be used") };
    core.add_folder(json!({"path": path}))
}
