//! Release-only experiment driven by the bundled PDF spike page.

use std::collections::HashMap;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};

use monterrey_core::pdf::{MAX_RANGE as CHUNK, byte_range};
use tauri::{AppHandle, http};

struct Fixture {
    path: PathBuf,
    served: AtomicU64,
}

pub struct Probe(HashMap<&'static str, Fixture>);

impl Probe {
    pub fn from_env() -> std::io::Result<Option<Self>> {
        let Some(dir) = std::env::var_os("MONTERREY_PDF_FIXTURES").map(PathBuf::from) else { return Ok(None) };
        let mut fixtures = HashMap::new();
        for (id, name) in [("field", "field-guide.pdf"), ("scan", "scan.pdf"), ("large", "large.pdf")] {
            let path = dir.join(name).canonicalize()?;
            fixtures.insert(id, Fixture { path, served: AtomicU64::new(0) });
        }
        Ok(Some(Self(fixtures)))
    }

    pub fn serve(&self, app: &AppHandle, request: &http::Request<Vec<u8>>) -> Option<http::Response<Vec<u8>>> {
        let path = request.uri().path();
        if path == "/api/local/pdf-spike/result" && request.method() == http::Method::POST {
            println!("PDF_SPIKE {}", String::from_utf8_lossy(request.body()));
            app.exit(0);
            return Some(response(204));
        }
        let (id, action) = path.strip_prefix("/api/books/")?.split_once('/')?;
        if !matches!(action, "file" | "pdf-spike-stats") || request.method() != http::Method::GET {
            return None;
        }
        let Some(fixture) = self.0.get(id) else { return Some(response(404)) };
        Some(fixture.serve(action, request).unwrap_or_else(|err| {
            eprintln!("PDF spike file request: {err}");
            response(500)
        }))
    }
}

impl Fixture {
    fn serve(&self, action: &str, request: &http::Request<Vec<u8>>) -> std::io::Result<http::Response<Vec<u8>>> {
        let mut file = File::open(&self.path)?;
        let size = file.metadata()?.len();
        if action == "pdf-spike-stats" {
            let stats = serde_json::json!({
                "size": size, "served": self.served.load(Ordering::Relaxed),
                "rssMiB": crate::perf::tree_rss_mb().round(),
            });
            return Ok(http::Response::builder()
                .header("Content-Type", "application/json")
                .header("Cache-Control", "no-store")
                .body(stats.to_string().into_bytes())
                .expect("fixed response headers"));
        }

        // The no-range path measures the unmodified PDF.js URL loader. Limit even that
        // control to a generated fixture of at most 64 MiB.
        let range = request.headers().get(http::header::RANGE);
        let (start, end) = match range {
            Some(value) => match value.to_str().ok().and_then(|value| byte_range(value, size)) {
                Some(bounds) => bounds,
                None => {
                    return Ok(http::Response::builder()
                        .status(416)
                        .header("Content-Range", format!("bytes */{size}"))
                        .body(Vec::new())
                        .expect("fixed response headers"));
                }
            },
            None if size <= 64 * CHUNK => (0, size),
            None => return Ok(response(413)),
        };
        if request.uri().query() == Some("delay") {
            std::thread::sleep(std::time::Duration::from_millis(350));
        }
        file.seek(SeekFrom::Start(start))?;
        let mut bytes = vec![0; (end - start) as usize];
        file.read_exact(&mut bytes)?;
        self.served.fetch_add(end - start, Ordering::Relaxed);

        let mut reply = http::Response::builder()
            .header("Accept-Ranges", "bytes")
            .header("Content-Type", "application/pdf")
            .header("Content-Length", bytes.len())
            .header("Cache-Control", "no-store");
        if range.is_some() {
            reply = reply.status(206).header("Content-Range", format!("bytes {start}-{}/{size}", end - 1));
        }
        Ok(reply.body(bytes).expect("fixed response headers"))
    }
}

fn response(status: u16) -> http::Response<Vec<u8>> {
    http::Response::builder().status(status).body(Vec::new()).expect("valid status")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn closed_ranges_are_bounded_and_clipped_at_eof() {
        assert_eq!(byte_range("bytes=0-31", 90), Some((0, 32)));
        assert_eq!(byte_range("bytes=60-99", 90), Some((60, 90)));
        assert_eq!(byte_range("bytes=90-99", 90), None);
        assert_eq!(byte_range("bytes=2-1", 90), None);
        assert_eq!(byte_range("bytes=1-2,5-6", 90), None);
        assert_eq!(byte_range("bytes=0-1048576", 2 * CHUNK), None);
    }
}
