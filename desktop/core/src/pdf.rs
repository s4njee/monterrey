//! The local PDF byte source and the work handed to the bundled PDF.js worker.

use std::fs::{File, Metadata};
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;
use std::time::{Duration, Instant, UNIX_EPOCH};

use base64::Engine;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::api::{Core, Response};
use crate::model::{Book, Kind};

pub const MAX_RANGE: u64 = 1 << 20;
const LEASE: Duration = Duration::from_secs(90);

#[derive(Deserialize)]
#[serde(tag = "status", rename_all = "camelCase")]
pub(crate) enum ImportResult {
    Ready { title: Option<String>, pages: Vec<Geometry>, cover: Option<String> },
    Failed { message: String },
    Locked,
    Cover { cover: Option<String> },
    Text { pages: Vec<String> },
}

#[derive(Deserialize)]
pub(crate) struct Geometry {
    pub width: u32,
    pub height: u32,
}

#[derive(Default)]
pub(crate) struct Queue {
    active: Option<Job>,
    preferred: Option<String>,
    serial: u64,
}

struct Job {
    id: String,
    revision: String,
    token: u64,
    expires: Instant,
    cover_only: bool,
    /// Its words are wanted, for the search inside books (B17.5).
    text: bool,
}

impl Core {
    pub(crate) fn claim_pdf(&self, body: Value) -> Response {
        let mut queue = self.pdf_queue.lock().expect("PDF queue lock");
        if let Some(id) = body["prefer"].as_str()
            && let Some(book) = self.store.book(id).filter(|b| b.pdf_pending() || b.pdf_cover_pending())
        {
            queue.preferred = Some(book.id);
        }
        if queue.active.as_ref().is_some_and(|job| job.expires > Instant::now()) {
            return Response::json(&json!({"busy": true})).no_store();
        }
        queue.active = None;
        let pending = self.store.pending_pdf(queue.preferred.take().as_deref());
        let text = pending.is_none();
        let Some(book) = pending.or_else(|| self.pending_pdf_text()) else {
            return Response::no_content();
        };
        queue.serial += 1;
        let job = Job {
            id: book.id.clone(),
            revision: revision(&book),
            token: queue.serial,
            expires: Instant::now() + LEASE,
            cover_only: book.pdf_cover_pending(),
            text,
        };
        let response = Response::json(&json!({
            "id": job.id, "revision": job.revision, "token": job.token, "size": book.size, "coverOnly": job.cover_only,
            "text": job.text,
        }))
        .no_store();
        queue.active = Some(job);
        response
    }

    pub(crate) fn update_pdf_job(&self, action: &str, body: Value) -> Response {
        let mut queue = self.pdf_queue.lock().expect("PDF queue lock");
        let Some(job) = queue.active.as_mut().filter(|job| body["token"].as_u64() == Some(job.token)) else {
            return Response::error(409, "This PDF inspection is no longer active.");
        };
        if action == "renew" {
            job.expires = Instant::now() + LEASE;
            return Response::no_content();
        }
        if action == "release" {
            queue.active = None;
            return Response::no_content();
        }
        let Ok(result) = serde_json::from_value::<ImportResult>(body["result"].clone()) else {
            return Response::error(400, "Invalid PDF inspection result.");
        };
        if job.text {
            let book = self.store.book(&job.id).filter(|book| revision(book) == job.revision);
            queue.active = None;
            let Some(book) = book else {
                return Response::error(409, "The PDF changed while its text was read.");
            };
            match result {
                ImportResult::Text { pages } => {
                    if let Err(error) = self.save_pdf_text(&book, &pages) {
                        self.text.fail(&book, error);
                    }
                }
                ImportResult::Failed { message } => self.text.fail(&book, message),
                _ => self.text.fail(&book, "Its text couldn’t be read.".into()),
            }
            return Response::no_content();
        }
        let response = match self.store.finish_pdf(&job.id, &job.revision, job.cover_only, result) {
            Ok(true) => Response::no_content(),
            Ok(false) => Response::error(409, "The PDF changed during inspection. Open it again."),
            Err(error) => Response::error(500, &error),
        };
        queue.active = None;
        response
    }

    pub(crate) fn retry_pdf(&self, id: &str) -> Response {
        match self.store.retry_pdf(id) {
            Ok(id) => Response::json(&json!({"id": id})).no_store(),
            Err(error) => Response::error(422, &error),
        }
    }

    pub(crate) fn pdf_file_status(&self, id: &str, expected: Option<&str>) -> Response {
        self.checked_pdf(id, expected).map_or_else(|error| error, |_| Response::no_content())
    }

    fn checked_pdf(&self, id: &str, expected: Option<&str>) -> Result<(Book, File), Response> {
        let Some(book) = self.store.book(id).filter(|b| b.kind == Kind::Pdf) else {
            if let Some(message) = self.book(id).and_then(|b| b.reading_unavailable()) {
                return Err(Response::error(422, message).no_store());
            }
            return Err(Response::error(404, "This PDF is not in the local library. Open the file again."));
        };
        if expected.is_some_and(|expected| expected != revision(&book)) {
            return Err(changed());
        }
        let file = match File::open(&book.path) {
            Ok(file) => file,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                return Err(Response::error(404, "This PDF is missing. Reconnect its drive or open the file again."));
            }
            Err(_) => {
                return Err(Response::error(
                    422,
                    "This PDF cannot be read. Check its file permissions and open it again.",
                ));
            }
        };
        if !file.metadata().is_ok_and(|meta| still_current(&book, &meta)) {
            return Err(changed());
        }
        Ok((book, file))
    }

    pub(crate) fn pdf_file(&self, id: &str, range: Option<&str>, expected: Option<&str>) -> Response {
        if self.store.book(id).is_none()
            && let Some(book) = self.book(id).filter(|book| book.remote && book.kind == Kind::Pdf)
        {
            return self.remote_pdf_file(&book, range, expected);
        }
        let (book, mut file) = match self.checked_pdf(id, expected) {
            Ok(source) => source,
            Err(response) => return response,
        };
        let Some((start, end)) = range.and_then(|range| byte_range(range, book.size)) else {
            return Response::error(416, "Request a PDF byte range of up to 1 MiB.")
                .with_header("Content-Range", format!("bytes */{}", book.size));
        };
        let mut bytes = vec![0; (end - start) as usize];
        if file.seek(SeekFrom::Start(start)).and_then(|_| file.read_exact(&mut bytes)).is_err()
            || !file.metadata().is_ok_and(|meta| still_current(&book, &meta))
        {
            return changed();
        }
        let mut response = Response::bytes("application/pdf", bytes)
            .with_header("Accept-Ranges", "bytes")
            .with_header("Content-Range", format!("bytes {start}-{}/{}", end - 1, book.size))
            .with_header("Content-Length", end - start)
            .no_store();
        response.status = 206;
        response
    }

    pub(crate) fn remote_pdf_pages(&self, book: &Book) -> Response {
        if let Some(message) = book.reading_unavailable() {
            return Response::error(422, message).no_store();
        }
        let response = self.proxy(&format!("/api/books/{}/pages", book.id), "");
        if response.status != 200 {
            return response;
        }
        let Ok(mut manifest) = serde_json::from_slice::<Value>(&response.body) else {
            return Response::error(502, "The server returned an invalid PDF page list.");
        };
        if !manifest.is_object() {
            return Response::error(502, "The server returned an invalid PDF page list.");
        }
        manifest["remotePdf"] = json!({"size": book.size, "revision": book.fingerprint});
        Response::json(&manifest).no_store()
    }

    fn remote_pdf_file(&self, book: &Book, range: Option<&str>, expected: Option<&str>) -> Response {
        if let Some(message) = book.reading_unavailable() {
            return Response::error(422, message).no_store();
        }
        if expected.is_some_and(|revision| revision != book.fingerprint) {
            return changed();
        }
        let Some((start, end)) = range.and_then(|range| byte_range(range, book.size)) else {
            return Response::error(416, "Request a PDF byte range of up to 1 MiB.")
                .with_header("Content-Range", format!("bytes */{}", book.size))
                .no_store();
        };
        let Some(client) = self.server.client() else {
            return Response::error(409, "Sign in to the server again to read this book, or download it.").no_store();
        };
        let bytes =
            match client.pdf_range(&format!("/api/books/{}/file", book.id), &book.fingerprint, start, end, book.size) {
                Ok(bytes) => bytes,
                Err(crate::remote::Error::Status(412 | 416, _)) => return changed(),
                Err(crate::remote::Error::Status(status @ (401 | 403 | 404), message)) => {
                    return Response::error(status, &message).no_store();
                }
                Err(error) => return Response::error(502, &error.message()).no_store(),
            };
        let mut response = Response::bytes("application/pdf", bytes)
            .with_header("Accept-Ranges", "bytes")
            .with_header("Content-Range", format!("bytes {start}-{}/{}", end - 1, book.size))
            .with_header("Content-Length", end - start)
            .no_store();
        response.status = 206;
        response
    }
}

pub(crate) fn cover_bytes(encoded: &str) -> Option<Vec<u8>> {
    if encoded.len() > 400_000 {
        return None;
    }
    let bytes = base64::engine::general_purpose::STANDARD.decode(encoded).ok()?;
    if !bytes.starts_with(&[0xff, 0xd8]) {
        return None;
    }
    let (width, height) = crate::images::require_dimensions(&bytes).ok()?;
    (width <= 480 && height <= 640).then_some(bytes)
}

fn changed() -> Response {
    Response::error(409, "This PDF changed on disk. Open the file again to read the new version.")
}

pub(crate) fn still_current(book: &Book, meta: &Metadata) -> bool {
    meta.is_file() && meta.len() == book.size && modified(meta) == book.mtime
}

/// A closed RFC byte range, returned as a half-open interval for seeking.
pub fn byte_range(value: &str, size: u64) -> Option<(u64, u64)> {
    let (start, end) = value.strip_prefix("bytes=")?.split_once('-')?;
    let start: u64 = start.parse().ok()?;
    let end = end.parse::<u64>().ok()?.saturating_add(1).min(size);
    (start < end && end - start <= MAX_RANGE).then_some((start, end))
}

pub(crate) fn revision(book: &Book) -> String {
    format!("{}-{}-{}", book.fingerprint, book.mtime, book.size)
}

pub(crate) fn modified(meta: &Metadata) -> i64 {
    meta.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map_or(0, |d| d.as_millis() as i64)
}

pub(crate) fn check_header(path: &Path, size: u64) -> Result<(), String> {
    if size == 0 {
        return Err("This PDF is empty. Open a complete copy of the file.".into());
    }
    let mut header = [0_u8; 1024];
    let count = size.min(header.len() as u64) as usize;
    File::open(path)
        .and_then(|mut file| file.read_exact(&mut header[..count]))
        .map_err(|_| "This PDF cannot be read. Check its file permissions.".to_string())?;
    if !header[..count].windows(5).any(|bytes| bytes == b"%PDF-") {
        return Err("This file is not a readable PDF. Open a valid copy of the file.".into());
    }
    Ok(())
}

pub(crate) fn filename(path: &Path) -> String {
    path.file_stem().unwrap_or_default().to_string_lossy().into_owned()
}

pub(crate) fn embedded_title(candidate: &str) -> Option<&str> {
    let mut candidate = candidate.trim();
    for prefix in ["Microsoft Word - ", "Microsoft PowerPoint - ", "Microsoft Excel - "] {
        candidate = candidate.strip_prefix(prefix).unwrap_or(candidate);
    }
    let lower = candidate.to_lowercase();
    let extension = lower.rsplit_once('.').map(|(_, extension)| extension);
    if matches!(lower.as_str(), "" | "untitled" | "untitled document" | "title" | "document" | "unknown" | "no title")
        || matches!(
            extension,
            Some(
                "doc"
                    | "docx"
                    | "odt"
                    | "rtf"
                    | "pdf"
                    | "ps"
                    | "dvi"
                    | "tex"
                    | "indd"
                    | "qxd"
                    | "pages"
                    | "ppt"
                    | "pptx"
                    | "xls"
                    | "xlsx"
            )
        )
    {
        None
    } else {
        Some(candidate)
    }
}
