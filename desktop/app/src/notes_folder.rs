//! Every book's notes as Markdown files in a folder the reader picks, such as an Obsidian vault's
//! (backlog B7.4). The page writes the Markdown and sends it whenever notes change. Each file has it
//! between two of Obsidian's comments, so what the reader writes around them stays, and a file
//! without them is never touched. The first comment names the book, so a file can be renamed.

use std::collections::HashMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use monterrey_core::{Core, Response};
use serde::Deserialize;
use serde_json::json;
use tauri::{AppHandle, Manager};
use tauri_plugin_dialog::DialogExt;

use crate::note_actions::write_export;

const START: &str = "%% cafe:";
const END: &str = "%% cafe:end %%";

#[derive(Deserialize)]
struct Note {
    id: String,
    name: String,
    text: String,
}

fn setting(core: &Core) -> PathBuf {
    core.store.data_dir().join("notes-folder")
}

fn folder(core: &Core) -> Option<PathBuf> {
    fs::read_to_string(setting(core)).ok().filter(|path| !path.is_empty()).map(PathBuf::from)
}

pub(crate) fn status(core: &Core) -> Response {
    Response::json(&json!({ "folder": folder(core) }))
}

pub(crate) fn pick(app: &AppHandle, label: &str, core: &Core) -> Response {
    let Some(window) = app.get_webview_window(label) else {
        return Response::error(400, "Open a Monterrey window to choose a folder.");
    };
    let picked = app.dialog().file().set_parent(&window).set_title("Keep notes in this folder").blocking_pick_folder();
    let Some(picked) = picked else { return status(core) };
    let Some(path) = picked.into_path().ok().and_then(|path| path.to_str().map(str::to_owned)) else {
        return Response::error(400, "Choose a folder on this computer.");
    };
    match write_export(&setting(core), path.as_bytes()) {
        Ok(()) => status(core),
        Err(_) => Response::error(500, "Monterrey could not remember that folder."),
    }
}

/// Stops keeping the notes there. The files stay.
pub(crate) fn stop(core: &Core) -> Response {
    match fs::remove_file(setting(core)) {
        Err(error) if error.kind() != io::ErrorKind::NotFound => {
            Response::error(500, "Monterrey could not forget that folder.")
        }
        _ => status(core),
    }
}

pub(crate) fn update(core: &Core, body: &[u8]) -> Response {
    let Ok(mut notes) = serde_json::from_slice::<Vec<Note>>(body) else {
        return Response::error(400, "The notes could not be read.");
    };
    let Some(folder) = folder(core) else { return status(core) };
    // The page has a private book's notes while its shelf is unlocked (B14.10), but files stay.
    let private = core.private_ids();
    notes.retain(|note| !private.contains(&note.id));
    match keep(&folder, &notes) {
        Ok(written) => Response::json(&json!({ "folder": folder, "written": written })),
        Err(error) => Response::error(500, &format!("Notes could not be kept in {}: {error}", folder.display())),
    }
}

/// The book a file has the notes of.
fn book_of(text: &str) -> Option<&str> {
    text.lines().find_map(|line| line.trim_end().strip_prefix(START)?.strip_suffix(" %%")).filter(|id| *id != "end")
}

/// `old` with `block` where the notes were.
fn replaced(old: &str, id: &str, block: &str) -> Option<String> {
    let start = old.find(&format!("{START}{id} %%"))?;
    let end = start + old[start..].find(END)? + END.len();
    Some(format!("{}{block}{}", &old[..start], &old[end..]))
}

/// Writes the files that changed, and says how many.
fn keep(folder: &Path, notes: &[Note]) -> io::Result<usize> {
    // Not made again when it's gone: it may be on a disk that isn't connected.
    let mut files = HashMap::new();
    let mut taken = Vec::new();
    for entry in fs::read_dir(folder)? {
        let path = entry?.path();
        taken.push(path.file_name().unwrap_or_default().to_string_lossy().to_lowercase());
        if path.extension().is_some_and(|ext| ext.eq_ignore_ascii_case("md"))
            && let Ok(text) = fs::read_to_string(&path)
            && let Some(id) = book_of(&text).map(str::to_owned)
        {
            files.entry(id).or_insert((path, text));
        }
    }
    let mut written = 0;
    for note in notes {
        // The page names the files, and a name is only that.
        let name: String = note.name.chars().filter(|c| !c.is_control() && !r#"\/:*?"<>|"#.contains(*c)).collect();
        let Some(stem) = name.strip_suffix(".md").map(|stem| stem.trim_matches(['.', ' '])).filter(|s| !s.is_empty())
        else {
            continue;
        };
        if note.id.is_empty() || !note.id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_') {
            continue;
        }
        let text = note.text.replace(START, "%%  cafe:");
        let block = format!("{START}{} %%\n{}\n{END}", note.id, text.trim_end());
        let (path, text) = match files.get(&note.id) {
            Some((path, old)) => match replaced(old, &note.id, &block) {
                Some(text) if text != *old => (path.clone(), text),
                _ => continue, // the same, or the reader took an end away
            },
            None => {
                let free = (1..)
                    .map(|n| if n == 1 { format!("{stem}.md") } else { format!("{stem} ({n}).md") })
                    .find(|name| !taken.contains(&name.to_lowercase()));
                let name = free.unwrap_or_default();
                taken.push(name.to_lowercase());
                (folder.join(name), format!("{block}\n"))
            }
        };
        write_export(&path, text.as_bytes())?;
        written += 1;
    }
    Ok(written)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn note(id: &str, name: &str, text: &str) -> Note {
        Note { id: id.into(), name: name.into(), text: text.into() }
    }

    #[test]
    fn notes_are_kept_without_touching_what_the_reader_wrote() {
        let temp = tempfile::tempdir().unwrap();
        let dir = temp.path();
        let read = |name: &str| fs::read_to_string(dir.join(name)).unwrap();
        fs::write(dir.join("Emma - Jane Austen.md"), "my own page\n").unwrap();
        let first = [note("a1", "Middlemarch.md", "# Middlemarch\n"), note("b2", "Emma - Jane Austen.md", "# Emma\n")];
        assert_eq!(keep(dir, &first).unwrap(), 2);
        assert_eq!(read("Middlemarch.md"), "%% cafe:a1 %%\n# Middlemarch\n%% cafe:end %%\n");
        assert_eq!(read("Emma - Jane Austen.md"), "my own page\n");
        assert_eq!(read("Emma - Jane Austen (2).md"), "%% cafe:b2 %%\n# Emma\n%% cafe:end %%\n");
        assert_eq!(keep(dir, &first).unwrap(), 0, "nothing changed");

        // Renamed and written around by the reader.
        fs::remove_file(dir.join("Middlemarch.md")).unwrap();
        fs::write(dir.join("George.md"), "---\ntags: x\n---\n%% cafe:a1 %%\nold\n%% cafe:end %%\nMine.\n").unwrap();
        assert_eq!(keep(dir, &[note("a1", "Middlemarch.md", "new %% cafe:end %%")]).unwrap(), 1);
        assert_eq!(read("George.md"), "---\ntags: x\n---\n%% cafe:a1 %%\nnew %%  cafe:end %%\n%% cafe:end %%\nMine.\n");
        assert!(!dir.join("Middlemarch.md").exists());

        // An end taken away: where the notes stop isn't known any more.
        fs::write(dir.join("George.md"), "%% cafe:a1 %%\nold\nMine.\n").unwrap();
        assert_eq!(keep(dir, &[note("a1", "Middlemarch.md", "newer")]).unwrap(), 0);

        // A name stays in the folder.
        assert_eq!(keep(dir, &[note("c3", "../../out.md", "x"), note("d 4", "bad id.md", "x")]).unwrap(), 1);
        assert!(dir.join("out.md").exists());
        assert!(keep(&dir.join("gone"), &first).is_err());
    }
}
