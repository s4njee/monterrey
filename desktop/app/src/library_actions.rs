use std::path::Path;

use monterrey_core::{Core, Response};
use serde_json::{Value, json};
use tauri::{AppHandle, Manager};
use tauri_plugin_dialog::DialogExt;

pub(crate) fn backup(app: &AppHandle, label: &str, core: &Core, restore: bool) -> Response {
    let Some(window) = app.get_webview_window(label) else {
        return Response::error(400, "Open a library window first.");
    };
    let picker = app.dialog().file().set_parent(&window).add_filter("Monterrey library backup", &["zip"]);
    let chosen = if restore {
        picker.set_title("Import Monterrey library backup").blocking_pick_file()
    } else {
        picker.set_title("Save Monterrey library backup").set_file_name("Monterrey library.zip").blocking_save_file()
    };
    let Some(chosen) = chosen else {
        return Response::json(&json!({"completed": false}));
    };
    let Ok(path) = chosen.into_path() else {
        return Response::error(400, "Choose a local backup file.");
    };
    if restore {
        match core.store.import_backup(&path) {
            Ok(summary) => Response::json(&json!({"completed": true, "summary": summary})),
            Err(error) => Response::error(422, &error),
        }
    } else {
        match write_backup(core, &path) {
            Ok(()) => Response::json(&json!({"completed": true})),
            Err(error) => Response::error(507, &error),
        }
    }
}

pub(crate) fn write_backup(core: &Core, path: &Path) -> Result<(), String> {
    // The document portal grants access to the selected filename, not its siblings.
    #[cfg(all(target_os = "linux", feature = "flatpak"))]
    if std::env::var_os("XDG_RUNTIME_DIR").is_some_and(|dir| path.starts_with(Path::new(&dir).join("doc"))) {
        let mut temp = tempfile::tempfile().map_err(|e| e.to_string())?;
        core.store.export_backup(&mut temp)?;
        use std::io::Seek;
        temp.rewind().map_err(|e| e.to_string())?;
        let mut dest = std::fs::File::create(path).map_err(|e| e.to_string())?;
        std::io::copy(&mut temp, &mut dest).map_err(|e| e.to_string())?;
        return dest.sync_all().map_err(|e| e.to_string());
    }
    let folder = path.parent().ok_or("Choose a local backup destination.")?;
    let mut temp = tempfile::NamedTempFile::new_in(folder).map_err(|e| e.to_string())?;
    core.store.export_backup(temp.as_file_mut())?;
    temp.as_file().sync_all().map_err(|e| e.to_string())?;
    temp.persist(path).map_err(|e| e.to_string())?;
    Ok(())
}

pub(crate) fn reveal(core: &Core, body: &[u8]) -> Response {
    let request = serde_json::from_slice::<Value>(body).unwrap_or(Value::Null);
    let Some(book) = request["id"].as_str().and_then(|id| core.store.book(id)) else {
        return Response::error(404, "No local book to reveal.");
    };
    if !book.source_available() {
        return Response::error(404, "This book is not currently accessible.");
    }
    if show(&book.path) { Response::no_content() } else { Response::error(500, "Could not open your file manager.") }
}

#[cfg(target_os = "linux")]
fn show(path: &Path) -> bool {
    use webkit2gtk::gio::{self, prelude::*};
    let target = gio::File::for_path(path);
    let args = (vec![target.uri().to_string()], String::new()).to_variant();
    if gio::bus_get_sync(gio::BusType::Session, gio::Cancellable::NONE).is_ok_and(|bus| {
        bus.call_sync(
            Some("org.freedesktop.FileManager1"),
            "/org/freedesktop/FileManager1",
            "org.freedesktop.FileManager1",
            "ShowItems",
            Some(&args),
            None,
            gio::DBusCallFlags::NONE,
            1800,
            gio::Cancellable::NONE,
        )
        .is_ok()
    }) {
        return true;
    }
    let folder = if path.is_dir() { path } else { path.parent().unwrap_or(path) };
    gio::AppInfo::launch_default_for_uri(gio::File::for_path(folder).uri().as_str(), None::<&gio::AppLaunchContext>)
        .is_ok()
}

#[cfg(target_os = "macos")]
fn show(path: &Path) -> bool {
    std::process::Command::new("/usr/bin/open").arg("-R").arg(path).status().is_ok_and(|status| status.success())
}

#[cfg(target_os = "windows")]
fn show(path: &Path) -> bool {
    use std::os::windows::process::CommandExt;
    let mut select = std::ffi::OsString::from("/select,\"");
    select.push(path);
    select.push("\"");
    std::process::Command::new("explorer.exe").raw_arg(select).spawn().is_ok()
}
