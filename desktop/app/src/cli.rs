//! What `monterrey` does without a window (backlog B17.9), for scripts. Listing and exporting
//! only read the profile, so they're safe beside a running app. Adding files is left to the
//! running app when there is one, because only one program may write the library.

use std::ffi::OsString;
use std::io::Write;
use std::path::{Path, PathBuf};

use monterrey_core::open::{OpenReport, Opened};
use monterrey_core::profile::BLOCKED;
use monterrey_core::{Core, Store};

use crate::library_actions::write_backup;
use crate::note_actions::write_export;

const HELP: &str = "\
Monterrey Desktop

  monterrey [file or folder]…          Open the app, with these books if any
  monterrey --add <file or folder>…    Add books to the library without opening them
  monterrey --list [--json] [file]     List the library as CSV, or as JSON
  monterrey --export-notes [file.md]   Write every highlight and note as Markdown
  monterrey --backup <file.zip>        Save a library backup
  monterrey --help | --version

A list or export goes to the screen when no file is given. A file that is there is replaced.
Books on private shelves are left out of lists and notes while the shelves are locked.
The exit code is 0 when everything worked, 1 when something didn't, and 2 for a mistake in
the command.
";

/// What the running app says to `--add`.
#[derive(serde::Serialize, serde::Deserialize)]
pub(crate) struct Added {
    pub(crate) added: bool,
    pub(crate) text: String,
}

#[derive(Debug, PartialEq)]
pub(crate) enum Command {
    Help,
    Version,
    Add(Vec<PathBuf>),
    List { json: bool, to: Option<PathBuf> },
    Notes(Option<PathBuf>),
    Backup(PathBuf),
}

/// The command in the arguments: None when they're books to open, or nothing.
pub(crate) fn parse(args: &[OsString]) -> Result<Option<Command>, String> {
    let Some(first) = args.first().and_then(|a| a.to_str()).filter(|a| a.starts_with("--")) else { return Ok(None) };
    let mut rest: Vec<&OsString> = args[1..].iter().collect();
    let json = first == "--list" && rest.first().is_some_and(|a| *a == "--json");
    if json {
        rest.remove(0);
    }
    // After "--", a name may start with a dash.
    if rest.first().is_some_and(|a| *a == "--") {
        rest.remove(0);
    } else if let Some(option) = rest.iter().find(|a| a.to_string_lossy().starts_with("--")) {
        return Err(format!("{first} doesn't take {}.", option.to_string_lossy()));
    }
    let paths: Vec<PathBuf> = rest.iter().map(PathBuf::from).collect();
    let one = || match paths.as_slice() {
        [] => Ok(None),
        [path] => Ok(Some(path.clone())),
        _ => Err(format!("{first} takes one file.")),
    };
    Ok(Some(match first {
        "--help" => Command::Help,
        "--version" => Command::Version,
        "--add" if paths.is_empty() => return Err("Name the files or folders to add.".into()),
        "--add" => Command::Add(paths),
        "--list" => Command::List { json, to: one()? },
        "--export-notes" => Command::Notes(one()?),
        "--backup" => Command::Backup(one()?.ok_or("Name the file to save the backup in.")?),
        other => return Err(format!("There is no {other}.")),
    }))
}

/// Runs the command in the arguments and gives its exit code. None: the app opens as usual.
pub(crate) fn run(args: &[OsString], identifier: &str) -> Option<i32> {
    let command = match parse(args) {
        Ok(command) => command?,
        Err(error) => {
            attach_console();
            eprintln!("{error}\n\n{HELP}");
            return Some(2);
        }
    };
    #[cfg(windows)]
    if matches!(command, Command::Add(_)) && running(identifier) {
        // Starting as usual hands the whole command to the running app (main.rs).
        return None;
    }
    attach_console();
    Some(match done(command, identifier) {
        Ok(true) => 0,
        Ok(false) => 1,
        Err(error) => {
            eprintln!("{error}");
            1
        }
    })
}

fn done(command: Command, identifier: &str) -> Result<bool, String> {
    let folders = || {
        let missing = "This account has no folder for app data.";
        let data = dirs::data_dir().ok_or(missing)?.join(identifier);
        let cache = dirs::cache_dir().ok_or(missing)?.join(identifier);
        Ok::<_, String>((data, cache))
    };
    let read = || {
        let (data, cache) = folders()?;
        let core = Core::new(Store::open_to_read(data, cache));
        if core.store.profile().blocked() { Err(BLOCKED.to_owned()) } else { Ok(core) }
    };
    let left_out = |core: &Core| {
        let hidden = core.hidden_count();
        if hidden > 0 {
            eprintln!("Left out: {hidden} on private shelves.");
        }
    };
    match command {
        Command::Help => print(HELP.as_bytes()),
        Command::Version => print(format!("{}\n", env!("CARGO_PKG_VERSION")).as_bytes()),
        Command::List { json, to } => {
            let core = read()?;
            let query = "sort=title&source=computer";
            write(to.as_deref(), &if json { core.list_json(query) } else { core.list_csv(query) }?)?;
            left_out(&core);
        }
        Command::Notes(to) => {
            let core = read()?;
            let (text, books) = core.notes_markdown()?;
            write(to.as_deref(), text.as_bytes())?;
            eprintln!("Notes from {books} {}.", if books == 1 { "book" } else { "books" });
            left_out(&core);
        }
        Command::Backup(to) => write_backup(&read()?, &absolute(&to))?,
        Command::Add(paths) => {
            let paths: Vec<PathBuf> = paths.iter().map(|p| absolute(p)).collect();
            #[cfg(unix)]
            if let Some(answer) = crate::single::add(&paths) {
                print(answer.text.as_bytes());
                return Ok(answer.added);
            }
            let (data, cache) = folders()?;
            let core = Core::new(Store::open(data, cache));
            let report = core.add_library_paths(&paths);
            print(told(&report).as_bytes());
            return Ok(!report.has_failures());
        }
    }
    Ok(true)
}

/// A line for each file or folder that was added, or why it wasn't.
pub(crate) fn told(report: &OpenReport) -> String {
    report
        .entries
        .iter()
        .map(|entry| match entry {
            Opened::Book { path, .. } | Opened::CheckingPdf { path, .. } => format!("Added {path}\n"),
            Opened::Folder { path, added, updated, removed, .. } => {
                format!("Added folder {path}: {added} new, {updated} checked, {removed} gone\n")
            }
            Opened::Failed { path, error, .. } if error.starts_with(path) => format!("Not added: {error}\n"),
            Opened::Failed { path, error, .. } => format!("Not added: {path}: {error}\n"),
        })
        .collect()
}

fn absolute(path: &Path) -> PathBuf {
    std::path::absolute(path).unwrap_or_else(|_| path.to_path_buf())
}

fn write(to: Option<&Path>, bytes: &[u8]) -> Result<(), String> {
    match to {
        None => print(bytes),
        Some(path) => {
            write_export(&absolute(path), bytes).map_err(|e| format!("{} couldn't be written: {e}", path.display()))?;
        }
    }
    Ok(())
}

/// Not `print!`, which panics when the reader of a pipe, such as `head`, has gone.
fn print(bytes: &[u8]) {
    let mut out = std::io::stdout().lock();
    let _ = out.write_all(bytes).and_then(|()| out.flush());
}

/// Whether the app is open: its single-instance plugin holds a mutex of this name.
#[cfg(windows)]
fn running(identifier: &str) -> bool {
    use windows_sys::Win32::Foundation::CloseHandle;
    use windows_sys::Win32::System::Threading::{OpenMutexW, SYNCHRONIZATION_SYNCHRONIZE};
    let name: Vec<u16> = format!("{identifier}-sim").encode_utf16().chain([0]).collect();
    // The name ends in a zero and lives through the call; a handle that was opened is closed.
    unsafe {
        let mutex = OpenMutexW(SYNCHRONIZATION_SYNCHRONIZE, 0, name.as_ptr());
        !mutex.is_null() && CloseHandle(mutex) != 0
    }
}

/// A Windows program with windows has no console of its own: it writes to the one it was
/// started from. Output sent to a file or a pipe works without.
#[cfg(windows)]
fn attach_console() {
    use windows_sys::Win32::System::Console::{ATTACH_PARENT_PROCESS, AttachConsole};
    // No memory is passed. It fails when there is no such console, which is fine.
    unsafe { AttachConsole(ATTACH_PARENT_PROCESS) };
}

#[cfg(not(windows))]
fn attach_console() {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn commands_are_told_from_books_to_open() {
        let parse = |args: &[&str]| parse(&args.iter().map(OsString::from).collect::<Vec<_>>());
        assert_eq!(parse(&[]), Ok(None));
        assert_eq!(parse(&["book.epub", "--list"]), Ok(None));
        // What macOS gave programs started from the Finder.
        assert_eq!(parse(&["-psn_0_12345"]), Ok(None));
        assert_eq!(parse(&["--list"]), Ok(Some(Command::List { json: false, to: None })));
        assert_eq!(
            parse(&["--list", "--json", "a.json"]),
            Ok(Some(Command::List { json: true, to: Some("a.json".into()) }))
        );
        assert_eq!(parse(&["--add", "a", "b"]), Ok(Some(Command::Add(vec!["a".into(), "b".into()]))));
        assert_eq!(parse(&["--add", "--", "--odd.epub"]), Ok(Some(Command::Add(vec!["--odd.epub".into()]))));
        assert_eq!(parse(&["--export-notes"]), Ok(Some(Command::Notes(None))));
        for wrong in [
            &["--add"][..],
            &["--backup"],
            &["--backup", "a", "b"],
            &["--nonsense"],
            &["--backup", "--json"],
            &["--add", "--list"],
        ] {
            assert!(parse(wrong).is_err(), "{wrong:?}");
        }
    }
}
