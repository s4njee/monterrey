//! Picks the folder that copies of books go to (backlog B17.6, B17.8). The core only writes to a
//! folder picked here.

use monterrey_core::{Core, Response};
use tauri::{AppHandle, Manager};
use tauri_plugin_dialog::DialogExt;

pub(crate) fn pick(app: &AppHandle, label: &str, core: &Core) -> Response {
    let Some(window) = app.get_webview_window(label) else {
        return Response::error(400, "Open a Monterrey window to choose a folder.");
    };
    let picked = app.dialog().file().set_parent(&window).set_title("Save copies in this folder").blocking_pick_folder();
    let Some(picked) = picked else { return core.copies_state() };
    let Some(path) = picked.into_path().ok().and_then(|path| path.to_str().map(str::to_owned)) else {
        return Response::error(400, "Choose a folder on this computer or on a drive.");
    };
    match core.set_copies_folder(&path) {
        Ok(()) => core.copies_state(),
        Err(error) => Response::error(500, &format!("Monterrey could not remember that folder: {error}")),
    }
}
