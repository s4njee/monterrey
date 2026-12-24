//! Monterrey Desktop: the web reader (`web/`, embedded at build time) in the
//! system webview, served with the local API over the `monterrey://` scheme.
//! No localhost port is opened.
//!
//!   monterrey [book.epub | document.pdf | comic.cbz | comic.cbr | folder]…
//!
//! `--add`, `--list`, `--export-notes` and `--backup` work without a window (`cli.rs`).
//!
//! Files given on the command line or dropped on a window are added to the
//! library and opened; folders become library folders. A second start hands its
//! files to the running app. Without files, the windows open at
//! the last quit come back (`windows.rs`), so it opens on the last-read page.
//!
//! A Monterrey server can be signed in to from the Server page (D2); its device
//! token is kept in the OS keychain (`keychain.rs`) and synced in the background.
//! The menu bar is in `menu.rs` (D3).

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod assets;
mod cli;
mod copy_actions;
mod diagnostics;
mod font_actions;
mod keychain;
mod library_actions;
mod menu;
mod note_actions;
mod notes_folder;
mod open_events;
mod palette_actions;
#[cfg(feature = "pdf-spike")]
mod pdf_spike;
#[cfg(feature = "perf")]
mod perf;
#[cfg(unix)]
mod quit_signal;
mod renderer;
mod security;
#[cfg(unix)]
mod single;
#[cfg(feature = "pdf-spike")]
mod typography_probe;
mod windows;

use std::path::PathBuf;
use std::sync::{Arc, Mutex, mpsc};
use std::time::Duration;

use monterrey_core::open::OpenReport;
use monterrey_core::profile::{BLOCKED, ProfileFile};
use monterrey_core::{Core, Request, Response, Store};
use serde_json::{Value, json};
use tauri::http;
use tauri::{AppHandle, DragDropEvent, Manager, RunEvent, WindowEvent};
use tauri_plugin_dialog::DialogExt;

use crate::diagnostics::Diagnostics;
use crate::open_events::OpenEvents;
use crate::windows::Windows;

/// Tells the web app it's running in the desktop shell (see web/src/platform.ts).
/// macOS has a dictionary app, which Look up opens there (B4.6).
const INIT_SCRIPT: &str = if cfg!(target_os = "macos") {
    "window.__MONTERREY_DESKTOP__ = { version: 1, dictionary: 'Dictionary' };"
} else {
    "window.__MONTERREY_DESKTOP__ = { version: 1 };"
};

const SKIPPED_AFTER_CRASH: &str =
    "Not opened because the previous session stopped unexpectedly. Open it again from the library.";

const MISSING_AT_START: &str =
    "This book isn’t where it was when you last read it. Reconnect its drive, or open the file again.";

/// File associations and second instances can deliver paths before the main window exists.
struct StartupOpens(Mutex<Option<Vec<PathBuf>>>);

impl StartupOpens {
    fn new() -> Self {
        Self(Mutex::new(Some(Vec::new())))
    }

    fn read_pending(&self) -> Vec<PathBuf> {
        self.0.lock().ok().and_then(|mut pending| pending.as_mut().map(std::mem::take)).unwrap_or_default()
    }

    fn initialized(&self) -> Vec<PathBuf> {
        self.0.lock().ok().and_then(|mut pending| pending.take()).unwrap_or_default()
    }

    fn dispatch(&self, app: &AppHandle, paths: Vec<PathBuf>) {
        if let Ok(mut state) = self.0.lock()
            && let Some(pending) = state.as_mut()
        {
            pending.extend(paths);
            return;
        }
        let app = app.clone();
        std::thread::spawn(move || opened_elsewhere(&app, &paths));
    }
}

/// The Linux app id, as Wayland compositors and docks see it. It names the desktop file
/// every Linux package installs (and the Flatpak), so the window gets the app's icon and
/// groups with its launcher.
#[cfg(target_os = "linux")]
pub const LINUX_APP_ID: &str = "dev.monterrey.Monterrey";

fn main() {
    // Before GTK starts: GTK takes the window's app id (and the X11 class) from it.
    #[cfg(target_os = "linux")]
    webkit2gtk::glib::set_prgname(Some(LINUX_APP_ID));
    let context = tauri::generate_context!();
    #[cfg(feature = "pdf-spike")]
    let probe = match typography_probe::Probe::from_env(&context.config().identifier) {
        Ok(probe) => probe,
        Err(error) => {
            eprintln!("{error}");
            std::process::exit(2)
        }
    };
    #[cfg(feature = "pdf-spike")]
    let probe_active = probe.is_some();
    #[cfg(not(feature = "pdf-spike"))]
    let probe_active = {
        if std::env::var_os("MONTERREY_TYPOGRAPHY_TEST_ROOT").is_some() {
            eprintln!("Use the typography probe build, not the production app.");
            std::process::exit(2);
        }
        false
    };
    if !probe_active {
        let args: Vec<_> = std::env::args_os().skip(1).collect();
        if let Some(code) = cli::run(&args, &context.config().identifier) {
            std::process::exit(code);
        }
    }
    keep_menu_in_window();
    let args: Vec<PathBuf> = std::env::args_os().skip(1).map(PathBuf::from).collect();
    // Already running: it opens the files (or comes forward) instead.
    #[cfg(unix)]
    if !probe_active && single::forward(&args) {
        return;
    }

    let builder = tauri::Builder::default();
    #[cfg(feature = "pdf-spike")]
    let builder = if let Some(probe) = probe { builder.manage(probe) } else { builder };
    #[cfg(target_os = "macos")]
    let builder = builder.on_web_content_process_terminate(|view| renderer::stopped(view.app_handle(), view.label()));
    let builder = builder.manage(StartupOpens::new());
    // Register first so a second process exits before it touches the library.
    #[cfg(target_os = "windows")]
    let builder = if probe_active {
        builder
    } else {
        builder.plugin(tauri_plugin_single_instance::init(|app, args, cwd| {
            if args.get(1).is_some_and(|arg| arg == "--add") {
                let paths = forwarded_paths(args.into_iter().skip(1).filter(|arg| arg != "--").collect(), &cwd);
                let app = app.clone();
                std::thread::spawn(move || added_elsewhere(&app, &paths));
                return;
            }
            app.state::<StartupOpens>().dispatch(app, forwarded_paths(args, &cwd));
        }))
    };
    #[cfg(not(target_os = "linux"))]
    let builder = builder.menu(|app| menu::build(app, None));
    let builder = builder
        .manage(OpenEvents::default())
        .plugin(tauri_plugin_dialog::init())
        .on_menu_event(|app, event| menu::handle(app, event.id().as_ref()))
        .register_asynchronous_uri_scheme_protocol("monterrey", |ctx, request, responder| {
            let app = ctx.app_handle().clone();
            let label = ctx.webview_label().to_string();
            // Book files and dialogs can take a while: never block the UI thread.
            std::thread::spawn(move || responder.respond(serve(&app, &label, &request)));
        });
    #[cfg(feature = "perf")]
    let builder = builder.manage(perf::Perf::default());
    builder
        .setup(move |app| {
            let data = app.path().app_data_dir()?;
            let cache = app.path().app_cache_dir()?;
            #[cfg(feature = "pdf-spike")]
            let (data, cache) = app
                .try_state::<typography_probe::Probe>()
                .map(|p| (p.data_dir(), p.cache_dir()))
                .unwrap_or((data, cache));
            let guard = Diagnostics::begin(data.clone());
            guard.install_panic_hook();
            app.manage(guard.clone());
            #[cfg(unix)]
            if !probe_active {
                quit_signal::quit_on_signals(app.handle());
            }
            let secrets: Box<dyn monterrey_core::Secrets> = if probe_active {
                Box::<monterrey_core::MemorySecrets>::default()
            } else {
                let secrets = keychain::Keychain::open();
                if !secrets.available() {
                    guard.record("keychain-unavailable");
                }
                Box::new(secrets)
            };
            let core = Arc::new(Core::with_secrets(Store::open(data, cache), secrets));
            let windows = Windows::load(core.store.profile().clone());
            if core.addresses_moved {
                windows.forget_catalog_pages();
            }
            app.manage(windows);
            app.manage(core.clone());
            #[cfg(feature = "pdf-spike")]
            if let Some(probe) = pdf_spike::Probe::from_env()? {
                app.manage(probe);
                windows::open(app.handle(), Some("main"), "/pdf-spike.html")?;
                return Ok(());
            }
            let handle = app.handle().clone();
            core.server.set_notify(Box::new(move || library_changed(&handle)));
            core.start_sync();
            {
                let handle = app.handle().clone();
                let core = Arc::downgrade(&core);
                std::thread::spawn(move || {
                    let mut watch = monterrey_core::store::FolderWatch::new();
                    loop {
                        std::thread::sleep(Duration::from_secs(2));
                        let Some(core) = core.upgrade() else { break };
                        if watch.tick(&core.store) {
                            library_changed(&handle);
                            open_events::notify(&handle);
                        }
                    }
                });
            }

            {
                let core = Arc::downgrade(&core);
                std::thread::spawn(move || {
                    while let Some(core) = core.upgrade() {
                        let busy = core.index_book_text();
                        core.rest_book_text(busy);
                    }
                });
            }

            if !probe_active {
                // News as books (B17.11) and a wanted check for a newer release (B1.7), a minute after the start and then from time to time.
                let core = Arc::downgrade(&core);
                let handle = app.handle().clone();
                std::thread::spawn(move || {
                    loop {
                        std::thread::sleep(std::time::Duration::from_secs(60));
                        let Some(core) = core.upgrade() else { break };
                        if core.make_news() {
                            library_changed(&handle);
                        }
                        core.check_updates();
                    }
                });
            }

            #[cfg(unix)]
            if !probe_active {
                let handle = app.handle().clone();
                let adding = handle.clone();
                single::listen(
                    move |message| handle.state::<StartupOpens>().dispatch(&handle, message.paths),
                    move |paths| added_elsewhere(&adding, &paths),
                );
            }

            let args: Vec<_> = args.into_iter().chain(app.state::<StartupOpens>().read_pending()).collect();
            let blocked = core.store.profile().blocked();
            if blocked {
                guard.record("profile-recovery-required");
            }
            let mut report = if blocked {
                OpenReport::rejected(&args, BLOCKED)
            } else if guard.skip_launch_files() {
                OpenReport::rejected(&args, SKIPPED_AFTER_CRASH)
            } else {
                core.add_paths(&args)
            };
            if report.has_failures() {
                guard.record("startup-open-failed");
            }
            let open_page = initial_open_page(&core, &report);
            let session = app.state::<Windows>().session();
            let pages = if !blocked && guard.notice().is_none() && args.is_empty() {
                let missing = std::cell::RefCell::new(Vec::new());
                let pages = windows::start_pages(app.state::<Windows>().start(), session, core.last_read(), |id| {
                    let there = core.can_open(id);
                    if !there && let Some(book) = core.book(id) {
                        missing.borrow_mut().push(book.path);
                    }
                    there
                });
                // The library's Opened panel says which book it was, and offers to find it.
                report = OpenReport::rejected(&missing.into_inner(), MISSING_AT_START);
                pages
            } else {
                vec![open_page.clone().unwrap_or_else(|| "/".into())]
            };
            open_events::publish(app.handle(), "main", report, open_page.is_none());
            for (i, page) in pages.iter().enumerate() {
                windows::open(app.handle(), (i == 0).then_some("main"), page)?;
            }
            {
                let opens = app.state::<StartupOpens>();
                let late = opens.initialized();
                if !late.is_empty() {
                    opens.dispatch(app.handle(), late);
                }
            }
            Ok(())
        })
        .on_window_event(|window, event| {
            let app = window.app_handle();
            if matches!(event, WindowEvent::Destroyed) {
                if let Some(core) = app.try_state::<Arc<Core>>() {
                    core.upscale.cancel_window(window.label());
                }
                app.state::<OpenEvents>().discard_navigation(window.label());
                return;
            }
            let Some(webview) = app.get_webview_window(window.label()) else { return };
            match event {
                WindowEvent::DragDrop(DragDropEvent::Drop { paths, .. }) => {
                    let (app, paths, label) = (app.clone(), paths.clone(), window.label().to_string());
                    std::thread::spawn(move || {
                        open_dropped(&app, &label, &paths);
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
        .build(context)
        .expect("Monterrey couldn't start")
        .run(|app, event| match event {
            RunEvent::ExitRequested { .. } => {
                // Includes the macOS system Quit command. Last-window close
                // already captured its URL before the window was destroyed.
                if let Some(windows) = app.try_state::<Windows>()
                    && !app.webview_windows().is_empty()
                {
                    windows.remember_session(app);
                }
            }
            RunEvent::Exit => {
                if let (Some(guard), Some(windows)) = (app.try_state::<Arc<Diagnostics>>(), app.try_state::<Windows>())
                {
                    flush(app);
                    guard.clean_exit(windows.session_saved());
                }
            }
            #[cfg(target_os = "macos")]
            RunEvent::Opened { urls } => {
                let paths: Vec<_> = urls.into_iter().filter_map(|url| url.to_file_path().ok()).collect();
                if !paths.is_empty() {
                    app.state::<StartupOpens>().dispatch(app, paths);
                }
            }
            _ => {}
        });
}

#[cfg(target_os = "windows")]
fn forwarded_paths(args: Vec<String>, cwd: &str) -> Vec<PathBuf> {
    // Explorer generally sends absolute paths. Resolve relative CLI paths
    // against the second process's working directory, not our own.
    args.into_iter().skip(1).map(|arg| std::path::Path::new(cwd).join(arg)).collect()
}

#[cfg(all(test, target_os = "windows"))]
#[test]
fn explorer_and_cli_forward_paths_to_the_running_instance() {
    let args = [
        r"C:\Program Files\Monterrey\monterrey.exe",
        r"Manga 空.cbz",
        r"D:\PDF\Two pages.pdf",
        r"\\books\share\Read.epub",
    ];
    let books = forwarded_paths(args.map(String::from).to_vec(), r"C:\My Books");
    assert_eq!(
        books,
        [r"C:\My Books\Manga 空.cbz", r"D:\PDF\Two pages.pdf", r"\\books\share\Read.epub"].map(PathBuf::from)
    );
    assert!(forwarded_paths(vec![args[0].into()], r"C:\My Books").is_empty());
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
    let guard = app.state::<Arc<Diagnostics>>();
    let report = if guard.defer_external_open() {
        OpenReport::rejected(paths, SKIPPED_AFTER_CRASH)
    } else {
        core.add_paths(paths)
    };
    deliver_open(app, None, report, true);
}

/// `monterrey --add` while the app is open: the books join the library, and nothing opens.
fn added_elsewhere(app: &AppHandle, paths: &[PathBuf]) -> cli::Added {
    let report = app.state::<Arc<Core>>().add_library_paths(paths);
    if report.has_failures() {
        app.state::<Arc<Diagnostics>>().record("open-failed");
    }
    library_changed(app);
    cli::Added { added: !report.has_failures(), text: cli::told(&report) }
}

fn open_dropped(app: &AppHandle, label: &str, paths: &[PathBuf]) {
    let report = app.state::<Arc<Core>>().add_paths(paths);
    deliver_open(app, Some(label), report, false);
}

fn deliver_open(app: &AppHandle, label: Option<&str>, report: OpenReport, bring_forward: bool) {
    if report.has_failures() {
        app.state::<Arc<Diagnostics>>().record("open-failed");
    }
    if let Some(window) = label.and_then(|label| app.get_webview_window(label)).or_else(|| windows::focused(app)) {
        open_events::publish(app, window.label(), report, true);
        if bring_forward {
            let _ = window.show();
            let _ = window.unminimize();
            let _ = window.set_focus();
        }
    } else if bring_forward || !report.entries.is_empty() {
        let page = initial_open_page(&app.state::<Arc<Core>>(), &report);
        open_events::publish(app, "main", report, page.is_none());
        if windows::open(app, Some("main"), page.as_deref().unwrap_or("/")).is_err() {
            app.state::<Arc<Diagnostics>>().record("open-window-failed");
        }
    }
}

fn initial_open_page(core: &Core, report: &OpenReport) -> Option<String> {
    let entries: Vec<_> = report.entries.iter().map(|entry| entry.resolved(&core.store)).collect();
    open_events::start_page(&entries)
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

/// The page's start-up script. Debug and PDF probe builds also run `$MONTERREY_DEV_SCRIPT`
/// (a JavaScript file), which the desktop checks use to drive the reader.
pub(crate) fn init_script() -> String {
    let mut script = INIT_SCRIPT.to_string();
    if cfg!(any(debug_assertions, feature = "pdf-spike"))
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

fn library_changed(app: &AppHandle) {
    for window in app.webview_windows().values() {
        let _ = window.eval("window.dispatchEvent(new Event('monterrey:library-changed'))");
    }
}

fn serve(app: &AppHandle, label: &str, request: &http::Request<Vec<u8>>) -> http::Response<Vec<u8>> {
    #[cfg(feature = "pdf-spike")]
    if let Some(probe) = app.try_state::<pdf_spike::Probe>()
        && let Some(response) = probe.serve(app, request)
    {
        return response;
    }
    let uri = request.uri();
    let path = uri.path();
    let method = request.method().as_str();
    let response = if path.starts_with("/api/") {
        let core = app.state::<Arc<Core>>();
        match (method, path) {
            ("GET", "/api/local/profile") => {
                let guard = app.state::<Arc<Diagnostics>>();
                if label == "main" {
                    guard.main_ready();
                }
                let mut status = core.store.profile().status();
                status["startup"] = json!(guard.notice());
                Response { cache: Some("no-store"), ..Response::json(&status) }
            }
            ("POST", "/api/local/profile/restore") => match serde_json::from_slice::<ProfileFile>(request.body()) {
                Ok(file) => {
                    let result = match file {
                        ProfileFile::Windows => app.state::<Windows>().restore_profile(),
                        _ => core.restore_profile(file),
                    };
                    match result {
                        Ok(()) => Response::json(&core.store.profile().status()),
                        Err(error) => Response::error(409, &error),
                    }
                }
                Err(_) => Response::error(400, "Choose a profile file to restore."),
            },
            ("POST", "/api/local/profile/quit") if core.store.profile().blocked() => {
                app.exit(0);
                Response::no_content()
            }
            (_, _) if core.store.profile().blocked() && path != "/api/local/dev-log" => Response::error(423, BLOCKED),
            ("GET", "/api/local/upscale") => {
                Response { cache: Some("no-store"), ..Response::json(&core.upscale.status(core.store.data_dir())) }
            }
            ("POST" | "DELETE", "/api/local/upscale/install" | "/api/local/upscale/page") => {
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") {
                    Response::error(403, "Start Waifu2x from Monterrey’s reader.")
                } else if path.ends_with("/page") {
                    core.upscale_page(label, method, request.body())
                } else {
                    if method == "DELETE" {
                        core.upscale.stop_install();
                    } else if let Err(error) = core.upscale.start_install(core.store.data_dir()) {
                        return local_response(path, Response::error(422, error));
                    }
                    Response { cache: Some("no-store"), ..Response::json(&core.upscale.status(core.store.data_dir())) }
                }
            }
            ("GET", "/api/local/open-events") => {
                app.state::<OpenEvents>().snapshot(label, |entry| entry.resolved(&core.store))
            }
            ("POST" | "DELETE", "/api/local/open-events") => {
                let Ok(seq) = serde_json::from_slice::<u64>(request.body()) else {
                    return local_response(path, Response::error(400, "An open result id is required."));
                };
                let events = app.state::<OpenEvents>();
                if method == "DELETE" {
                    events.dismiss(seq);
                    open_events::notify(app);
                } else {
                    events.seen(label, seq);
                }
                Response::no_content()
            }
            ("POST", "/api/local/pick-files" | "/api/local/pick-folder" | "/api/local/pick-image-folder") => {
                let mode = match path {
                    "/api/local/pick-folder" => OpenMode::Library,
                    "/api/local/pick-image-folder" => OpenMode::Images,
                    _ => OpenMode::Files,
                };
                open_dialog(app, Some(label), mode);
                Response::no_content()
            }
            ("POST", "/api/local/library/backup" | "/api/local/library/restore" | "/api/local/library/reveal") => {
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|header| header != "1") {
                    Response::error(403, "This action must start in the library.")
                } else if path.ends_with("/reveal") {
                    library_actions::reveal(&core, request.body())
                } else {
                    let restore = path.ends_with("/restore");
                    let response = library_actions::backup(app, label, &core, restore);
                    if restore && response.status == 200 {
                        library_changed(app);
                    }
                    response
                }
            }
            ("POST", "/api/local/gutenberg/read")
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") =>
            {
                Response::error(403, "Open a title from the Project Gutenberg gallery.")
            }
            ("POST" | "DELETE", p)
                if ["/api/local/catalogs", "/api/local/streams", "/api/local/kavita-place"]
                    .iter()
                    .any(|own| p.starts_with(own))
                    && request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") =>
            {
                Response::error(403, "Manage catalogs from the Catalogs page.")
            }
            ("POST", "/api/local/comics/follow" | "/api/local/comics/download" | "/api/local/comics/open")
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") =>
            {
                Response::error(403, "Download comics from the Manga page.")
            }
            ("POST", "/api/local/comics/open") => note_actions::open_comics(request.body()),
            ("POST", "/api/local/manga/open") => {
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") {
                    Response::error(403, "Open a series from the Manga page.")
                } else {
                    note_actions::open_manga(request.body())
                }
            }
            ("POST", "/api/local/dictionaries") => {
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") {
                    Response::error(403, "Add dictionaries from Monterrey Settings.")
                } else {
                    note_actions::pick_dictionary(app, label, &core)
                }
            }
            (
                "POST",
                "/api/local/wiktionary"
                | "/api/local/translate"
                | "/api/local/notes/export"
                | "/api/local/notes/export-all"
                | "/api/local/notes/export-csv"
                | "/api/local/notes/export-picture"
                | "/api/local/words/export"
                | "/api/local/stats/export"
                | "/api/local/library/csv",
            ) => {
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") {
                    Response::error(403, "This action must start in the reader.")
                } else if path == "/api/local/wiktionary" {
                    note_actions::lookup(request.body())
                } else if path == "/api/local/translate" {
                    note_actions::translate(request.body())
                } else if path == "/api/local/notes/export-all" {
                    note_actions::export_all(app, label, request.body())
                } else if path == "/api/local/notes/export-csv" {
                    note_actions::export_csv(app, label, request.body())
                } else if path == "/api/local/notes/export-picture" {
                    note_actions::export_picture(app, label, request.uri().query().unwrap_or(""), request.body())
                } else if path == "/api/local/library/csv" {
                    note_actions::export_list(app, label, &core, request.body())
                } else if path == "/api/local/stats/export" {
                    note_actions::export_stats(app, label, &core, request.body())
                } else if path == "/api/local/words/export" {
                    note_actions::export_words(app, label, request.body())
                } else {
                    note_actions::export(app, label, request.body())
                }
            }
            ("POST", "/api/local/copies/folder") => copy_actions::pick(app, label, &core),
            ("GET", "/api/local/notes/folder") => notes_folder::status(&core),
            (_, "/api/local/notes/folder")
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") =>
            {
                Response::error(403, "Choose a folder from the Notes page.")
            }
            ("POST", "/api/local/notes/folder") => notes_folder::pick(app, label, &core),
            ("PUT", "/api/local/notes/folder") => notes_folder::update(&core, request.body()),
            ("DELETE", "/api/local/notes/folder") => notes_folder::stop(&core),
            ("POST", "/api/local/server/browser-sign-in") => {
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") {
                    Response::error(403, "Sign in from the Server page.")
                } else {
                    core.browser_sign_in(request.body(), note_actions::open_browser)
                }
            }
            ("POST", "/api/local/palettes/export") => {
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") {
                    Response::error(403, "Export palettes from Monterrey Settings.")
                } else {
                    palette_actions::export(app, label, request.body())
                }
            }
            ("GET" | "POST", "/api/local/google-fonts") => {
                if method == "GET" {
                    font_actions::google_catalog()
                } else if request.headers().get("X-Monterrey-CSRF").is_some_and(|value| value == "1") {
                    font_actions::install_google(core.store.data_dir(), request.body())
                } else {
                    Response::error(403, "Install Google fonts from Monterrey’s font picker.")
                }
            }
            ("GET" | "POST", "/api/local/fonts") => {
                if method == "GET" {
                    font_actions::list(core.store.data_dir())
                } else if request.headers().get("X-Monterrey-CSRF").is_some_and(|value| value == "1") {
                    font_actions::pick_and_import(app, label, core.store.data_dir())
                } else {
                    Response::error(403, "Import fonts from Monterrey Settings.")
                }
            }
            ("GET" | "DELETE", path) if path.starts_with("/api/local/fonts/") => {
                let id = path.trim_start_matches("/api/local/fonts/");
                if method == "GET" {
                    font_actions::read(core.store.data_dir(), id)
                } else if request.headers().get("X-Monterrey-CSRF").is_some_and(|value| value == "1") {
                    font_actions::remove(core.store.data_dir(), id)
                } else {
                    Response::error(403, "Remove fonts from Monterrey Settings.")
                }
            }
            ("GET", "/api/local/interface-zoom") => {
                Response { cache: Some("no-store"), ..Response::json(&json!({"zoom": app.state::<Windows>().zoom()})) }
            }
            ("POST", "/api/local/interface-zoom") => {
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") {
                    Response::error(403, "This action must start in Settings.")
                } else {
                    match serde_json::from_slice::<i32>(request.body()) {
                        Ok(step @ -1..=1) => Response::json(&json!({"zoom": windows::apply_zoom(app, step)})),
                        _ => Response::error(400, "Choose zoom out, zoom in, or reset."),
                    }
                }
            }
            ("GET", "/api/local/start") => Response {
                cache: Some("no-store"),
                ..Response::json(&json!({"start": app.state::<Windows>().start()}))
            },
            ("PUT", "/api/local/start") => {
                if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") {
                    return local_response(path, Response::error(403, "This action must start in Settings."));
                }
                #[derive(serde::Deserialize)]
                struct Choice {
                    start: Option<windows::Start>,
                }
                match serde_json::from_slice::<Choice>(request.body()) {
                    Ok(Choice { start }) => match app.state::<Windows>().set_start(start) {
                        Ok(()) => Response::json(&json!({"start": start})),
                        Err(error) => Response::error(507, &error),
                    },
                    Err(_) => Response::error(400, "Choose the last book, the library or Project Gutenberg."),
                }
            }
            ("DELETE", p)
                if p.starts_with("/api/local/storage/")
                    && request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") =>
            {
                Response::error(403, "Clear a cache from Monterrey Settings.")
            }
            // Ctrl/middle click on a book: a window of its own.
            ("POST", "/api/local/windows") => {
                let body: Value = serde_json::from_slice(request.body()).unwrap_or(Value::Null);
                match windows::open(app, None, body["page"].as_str().unwrap_or("/")) {
                    Ok(_) => Response::no_content(),
                    Err(e) => Response::error(500, &e.to_string()),
                }
            }
            // Lets MONTERREY_DEV_SCRIPT report back to the terminal in test builds.
            ("POST", "/api/local/dev-log") if cfg!(any(debug_assertions, feature = "pdf-spike")) => {
                #[cfg(feature = "pdf-spike")]
                let logged =
                    app.try_state::<typography_probe::Probe>().map(|probe| probe.log(request.body())).transpose();
                #[cfg(not(feature = "pdf-spike"))]
                let logged: std::io::Result<Option<()>> = Ok(None);
                match logged {
                    Err(error) => Response::error(500, &format!("Could not write the typography probe log: {error}")),
                    Ok(_) => {
                        eprintln!("[page] {}", String::from_utf8_lossy(request.body()));
                        Response::no_content()
                    }
                }
            }
            #[cfg(feature = "pdf-spike")]
            ("POST", "/api/local/typography-probe/resize") if app.try_state::<typography_probe::Probe>().is_some() => {
                (|| {
                    if request.headers().get("X-Monterrey-CSRF").is_none_or(|value| value != "1") {
                        return Response::error(403, "Resize from the typography probe.");
                    }
                    let size = match uri.query() {
                        Some("narrow") => tauri::LogicalSize::new(420, 390),
                        Some("wide") => tauri::LogicalSize::new(1400, 860),
                        _ => return Response::error(400, "Choose the narrow or wide probe size."),
                    };
                    let Some(window) = app.get_webview_window(label) else {
                        return Response::error(404, "Window not found.");
                    };
                    match window.set_size(size) {
                        Ok(()) => Response::no_content(),
                        Err(error) => Response::error(500, &error.to_string()),
                    }
                })()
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
            _ => {
                let range = request.headers().get(http::header::RANGE).and_then(|value| value.to_str().ok());
                let response = core.handle_with_range(
                    &Request { method, path, query: uri.query().unwrap_or(""), body: request.body() },
                    range,
                );
                if method == "POST" && path == "/api/local/pdf/complete" && response.status == 204 {
                    library_changed(app);
                    open_events::notify(app);
                }
                if response.status == 200
                    && matches!(
                        (method, path),
                        ("POST", "/api/local/rescan" | "/api/local/folders" | "/api/local/gutenberg/read")
                            | ("DELETE", "/api/local/folders")
                    )
                {
                    library_changed(app);
                }
                if response.status == 200
                    && method == "POST"
                    && path.starts_with("/api/local/catalogs/")
                    && path.ends_with("/read")
                {
                    library_changed(app);
                }
                if response.status == 200
                    && method == "POST"
                    && path.starts_with("/api/local/comics/")
                    && path.ends_with("/siblings")
                {
                    library_changed(app);
                }
                if method == "POST"
                    && path.starts_with("/api/local/pdf/")
                    && path.ends_with("/retry")
                    && response.status == 200
                {
                    open_events::notify(app);
                }
                response
            }
        }
    } else {
        assets::serve(app, path)
    };
    if response.status >= 500 || method == "GET" && response.status == 404 && missing_book_route(path) {
        let operation = if path.starts_with("/api/books/") {
            "book-request-failed"
        } else if path.starts_with("/api/") {
            "local-service-request-failed"
        } else {
            "shell-resource-failed"
        };
        app.state::<Arc<Diagnostics>>().response_error(operation, response.status);
    }
    local_response(path, response)
}

fn local_response(path: &str, response: Response) -> http::Response<Vec<u8>> {
    let mut builder = http::Response::builder()
        .status(response.status)
        .header("Content-Type", &response.mime)
        .header("X-Content-Type-Options", "nosniff")
        .header("Referrer-Policy", "no-referrer")
        .header("Cache-Control", response.cache.unwrap_or("no-cache"));
    for (name, value) in response.headers {
        builder = builder.header(name, value);
    }
    if let Some(policy) = security::policy(path, &response.mime) {
        builder = builder.header("Content-Security-Policy", policy);
        builder = builder.header("X-Frame-Options", "DENY");
    }
    builder.body(response.body).unwrap_or_else(|_| http::Response::new(Vec::new()))
}

fn missing_book_route(path: &str) -> bool {
    path.strip_prefix("/api/books/").is_some_and(|id| !id.is_empty() && !id.contains('/'))
}

/// File menu and library buttons use the same native picker and open pipeline.
/// The picker blocks the calling thread, not the app's UI thread.
#[derive(Clone, Copy)]
pub(crate) enum OpenMode {
    Files,
    Library,
    Images,
}

pub(crate) fn open_dialog(app: &AppHandle, label: Option<&str>, mode: OpenMode) {
    let mut dialog = app.dialog().file();
    if let Some(window) = label.and_then(|label| app.get_webview_window(label)) {
        dialog = dialog.set_parent(&window);
    }
    let selected = match mode {
        OpenMode::Library => {
            dialog.set_title("Add a folder to your library").blocking_pick_folder().map(|folder| vec![folder])
        }
        OpenMode::Images => {
            dialog.set_title("Open a folder of comic images").blocking_pick_folder().map(|folder| vec![folder])
        }
        OpenMode::Files => dialog
            .set_title("Open books")
            .add_filter(
                "Books, PDFs, comics and text",
                &[
                    "epub", "pdf", "cbz", "cbr", "cb7", "cbt", "mobi", "azw", "azw3", "prc", "fb2", "fbz", "txt",
                    "text", "md", "markdown", "html", "htm", "xhtml",
                ],
            )
            .blocking_pick_files(),
    };
    let Some(selected) = selected else { return };
    let core = app.state::<Arc<Core>>();
    let mut report = OpenReport::default();
    for file in selected {
        let name = file.to_string();
        match file.into_path() {
            Ok(path) => report.entries.extend(
                match mode {
                    OpenMode::Files => core.add_paths(&[path]),
                    OpenMode::Library => core.add_library_paths(&[path]),
                    OpenMode::Images => core.open_image_folder(&path),
                }
                .entries,
            ),
            Err(_) => {
                report.failed(&PathBuf::from(name), "Monterrey can only open files and folders on this computer.")
            }
        }
    }
    deliver_open(app, label, report, false);
}
