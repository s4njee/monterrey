//! One ordered report for every request to open local files or folders.

use std::path::{Path, PathBuf};

use serde::Serialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use crate::api::Core;
use crate::opds::is_stream;
use crate::profile::BLOCKED;
use crate::store::Store;

#[derive(Clone, Debug, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Opened {
    Book {
        id: String,
        name: String,
        path: String,
    },
    CheckingPdf {
        id: String,
        name: String,
        path: String,
    },
    Folder {
        id: String,
        name: String,
        path: String,
        added: usize,
        updated: usize,
        removed: usize,
    },
    Failed {
        name: String,
        path: String,
        error: String,
        #[serde(rename = "retryId", skip_serializing_if = "Option::is_none")]
        retry_id: Option<String>,
    },
}

/// Stable for a registered canonical path without putting that path in URLs.
pub fn folder_id(path: &Path) -> String {
    let hash = Sha256::digest(path.as_os_str().as_encoded_bytes());
    hash[..16].iter().map(|b| format!("{b:02x}")).collect()
}

#[derive(Default)]
pub struct OpenReport {
    pub entries: Vec<Opened>,
}

impl OpenReport {
    pub fn first_book(&self) -> Option<&str> {
        self.entries.iter().find_map(|entry| match entry {
            Opened::Book { id, .. } => Some(id.as_str()),
            _ => None,
        })
    }

    pub fn has_failures(&self) -> bool {
        self.entries.iter().any(|entry| matches!(entry, Opened::Failed { .. }))
    }

    pub fn failed(&mut self, path: &Path, error: impl Into<String>) {
        let (name, path) = display(path);
        self.entries.push(Opened::Failed { name, path, error: error.into(), retry_id: None });
    }

    pub fn rejected(paths: &[PathBuf], reason: &str) -> Self {
        let mut report = Self::default();
        for p in paths {
            report.failed(p, reason);
        }
        report
    }

    /// Keep the programmatic /api/local/files response backwards compatible.
    pub(crate) fn json(&self) -> Value {
        let mut ids = Vec::new();
        let mut failed = Vec::new();
        for entry in &self.entries {
            match entry {
                Opened::Book { id, .. } | Opened::CheckingPdf { id, .. } => ids.push(id),
                Opened::Failed { name, path, error, .. } => {
                    failed.push(json!({ "name": name, "path": path, "error": error }))
                }
                Opened::Folder { .. } => {}
            }
        }
        json!({ "ids": ids, "failed": failed, "entries": self.entries })
    }
}

impl Opened {
    /// PDFs finish import asynchronously in the desktop shell. Resolve an
    /// entry against the current inspection result before displaying it.
    pub fn resolved(&self, store: &Store) -> Self {
        let Self::CheckingPdf { id, name, path } = self else { return self.clone() };
        let Some((pending, error)) = store.pdf_open_state(id) else {
            return Self::Failed {
                name: name.clone(),
                path: path.clone(),
                error: "This PDF is no longer in the library. Open the file again.".into(),
                retry_id: None,
            };
        };
        if let Some(error) = error {
            Self::Failed { name: name.clone(), path: path.clone(), error, retry_id: Some(id.clone()) }
        } else if pending {
            self.clone()
        } else {
            Self::Book { id: id.clone(), name: name.clone(), path: path.clone() }
        }
    }
}

fn display(path: &Path) -> (String, String) {
    let full = path.display().to_string();
    let name = path.file_name().map_or_else(|| full.clone(), |name| name.to_string_lossy().into_owned());
    (name, full)
}

impl Core {
    /// The book opened last, to start with (B17.1). One kept private while that's locked isn't it.
    pub fn last_read(&self) -> Option<String> {
        self.all_books()
            .into_iter()
            .filter_map(|book| Some((self.store.state(&book.id).last_opened_at?, book.id)))
            .max()
            .map(|(_, id)| id)
    }

    /// Whether a page of the last session can still show its book: it's on the server, streamed
    /// from a catalog, or its file is where it was.
    pub fn can_open(&self, id: &str) -> bool {
        is_stream(id) || self.book(id).is_some_and(|book| book.remote || book.source_available())
    }

    /// Try every input in selection order. The first successful file can be opened
    /// immediately, and the report still explains what happened to each selection.
    pub fn add_paths(&self, paths: &[PathBuf]) -> OpenReport {
        self.open_paths(paths, true)
    }

    pub fn add_library_paths(&self, paths: &[PathBuf]) -> OpenReport {
        self.open_paths(paths, false)
    }

    pub fn open_image_folder(&self, folder: &Path) -> OpenReport {
        if !crate::comic_sources::image_folder(folder) {
            return OpenReport::rejected(&[folder.to_path_buf()], "Choose a folder containing comic images.");
        }
        self.open_paths(&[folder.to_path_buf()], true)
    }

    fn open_paths(&self, paths: &[PathBuf], direct_images: bool) -> OpenReport {
        if self.store.profile().blocked() {
            return OpenReport::rejected(paths, BLOCKED);
        }
        let mut report = OpenReport::default();
        for p in paths {
            if p.is_dir() && !(direct_images && crate::comic_sources::image_folder(p)) {
                match self.store.add_folder(p) {
                    Ok(scan) => {
                        if let Some(error) = scan.unavailable {
                            report.failed(&scan.folder, error);
                            continue;
                        }
                        let (name, path) = display(&scan.folder);
                        report.entries.push(Opened::Folder {
                            id: folder_id(&scan.folder),
                            name,
                            path,
                            added: scan.added,
                            updated: scan.updated,
                            removed: scan.removed,
                        });
                        for (path, error) in scan.failed {
                            report.failed(&path, error);
                        }
                    }
                    Err(error) => report.failed(p, error),
                }
            } else {
                match self.store.add_file(p, None) {
                    Ok(id) => {
                        if let Err(error) = self.store.set_hidden(&id, false) {
                            report.failed(p, error);
                            continue;
                        }
                        let (name, path) = display(p);
                        report.entries.push(if self.store.pdf_open_state(&id).is_some() {
                            Opened::CheckingPdf { id, name, path }
                        } else {
                            Opened::Book { id, name, path }
                        });
                    }
                    Err(error) => report.failed(p, error),
                }
            }
        }
        report
    }
}
