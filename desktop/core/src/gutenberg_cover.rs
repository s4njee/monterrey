//! On-demand gallery thumbnails: Project Gutenberg's generated-files mirror
//! for the Gutenberg gallery, and AniList's image CDN for the Manga page.
//! Do not fetch book pages, hotlink images or download the EPUB.

use std::collections::{HashMap, HashSet};
use std::io::Read;
use std::sync::{Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

use ureq::Agent;

use crate::api::Response;
use crate::cache::Cache;
use crate::images;

const CDN: &str = "https://gutenberg.pglaf.org/cache/epub";
const MAX_BYTES: u64 = 512 << 10;
/// AniList keeps some covers as PNG, a little over 500 KiB.
const MAX_PNG_BYTES: u64 = 2 << 20;
const MAX_SIDE: u32 = 1200;
const PARALLEL: usize = 4;
const WAIT_LIMIT: Duration = Duration::from_secs(12);
const RETRY_DELAY: Duration = Duration::from_secs(45);
const MISSING_TTL: Duration = Duration::from_secs(24 * 60 * 60);
const MAX_MISSING: usize = 2048;

pub(crate) struct Covers {
    /// The image cache folder: "gutenberg-covers", "manga-covers" or "opds-covers".
    folder: &'static str,
    state: Mutex<State>,
    finished: Condvar,
}

#[derive(Default)]
struct State {
    active: HashSet<u64>,
    missing: HashMap<u64, Instant>,
    retry_at: Option<Instant>,
}

pub(crate) enum Lookup {
    Image(Vec<u8>),
    Missing,
    Unavailable,
}

impl Covers {
    pub(crate) fn new(folder: &'static str) -> Self {
        Self { folder, state: Mutex::default(), finished: Condvar::new() }
    }

    /// The cover from the cache, or from `download` when it isn't cached yet.
    pub(crate) fn get(&self, cache: &Cache, id: u64, download: impl FnOnce() -> Lookup) -> Response {
        match self.resolve(cache, id, download) {
            Lookup::Image(jpeg) => Response::bytes("image/jpeg", jpeg).cached("private, max-age=86400"),
            Lookup::Missing => Response::error(404, "Cover not found.").cached("private, max-age=3600"),
            // Expected when offline, capped, or the mirror is busy. The gallery
            // keeps its existing cover placeholder without producing API errors.
            Lookup::Unavailable => Response::no_content().no_store(),
        }
    }

    fn resolve(&self, cache: &Cache, id: u64, download: impl FnOnce() -> Lookup) -> Lookup {
        let deadline = Instant::now() + WAIT_LIMIT;
        let mut state = self.state.lock().unwrap_or_else(|error| error.into_inner());
        loop {
            // Recheck after every wait so windows requesting the same cover
            // share the download. Hits never need a slot or network access.
            if let Some(jpeg) = cache.web_cover(self.folder, id) {
                return Lookup::Image(jpeg);
            }
            let now = Instant::now();
            if state.missing.get(&id).is_some_and(|until| *until > now) {
                return Lookup::Missing;
            }
            if now >= deadline || state.retry_at.is_some_and(|retry| retry > now) {
                return Lookup::Unavailable;
            }
            if state.active.len() < PARALLEL && state.active.insert(id) {
                break;
            }
            state = self.finished.wait_timeout(state, deadline - now).unwrap_or_else(|error| error.into_inner()).0;
        }
        drop(state);

        let result = download();
        if let Lookup::Image(bytes) = &result {
            cache.put_web_cover(self.folder, id, bytes);
        }
        let mut state = self.state.lock().unwrap_or_else(|error| error.into_inner());
        let now = Instant::now();
        match &result {
            Lookup::Image(_) => {
                state.missing.remove(&id);
            }
            Lookup::Missing => {
                if state.missing.len() >= MAX_MISSING {
                    state.missing.retain(|_, until| *until > now);
                    if state.missing.len() >= MAX_MISSING {
                        state.missing.clear();
                    }
                }
                state.missing.insert(id, now + MISSING_TTL);
            }
            Lookup::Unavailable => state.retry_at = Some(now + RETRY_DELAY),
        }
        state.active.remove(&id);
        self.finished.notify_all();
        result
    }
}

/// A Project Gutenberg cover, trying the medium rendition and then the small one.
pub(crate) fn gutenberg(id: u32) -> Lookup {
    for size in ["medium", "small"] {
        match download(&format!("{CDN}/{id}/pg{id}.cover.{size}.jpg"), false) {
            // An invalid medium rendition does not stop us trying the small one.
            Lookup::Missing => continue,
            found => return found,
        }
    }
    Lookup::Missing
}

/// One JPEG cover, or a PNG one when `png` (saved as JPEG either way).
/// Redirects aren't followed, so it comes from the host asked.
pub(crate) fn download(url: &str, png: bool) -> Lookup {
    static AGENT: OnceLock<Agent> = OnceLock::new();
    let agent = AGENT.get_or_init(|| {
        Agent::config_builder()
            .max_redirects(0)
            .http_status_as_error(false)
            .timeout_connect(Some(Duration::from_secs(3)))
            .timeout_global(Some(Duration::from_secs(6)))
            .user_agent(concat!("MonterreyDesktop/", env!("CARGO_PKG_VERSION")))
            .build()
            .into()
    });
    let Ok(mut response) = agent.get(url).call() else { return Lookup::Unavailable };
    match response.status().as_u16() {
        404 | 410 => return Lookup::Missing,
        200 => {}
        _ => return Lookup::Unavailable,
    }
    let mut bytes = Vec::new();
    let limit = if png { MAX_PNG_BYTES } else { MAX_BYTES };
    if response.body_mut().as_reader().take(limit + 1).read_to_end(&mut bytes).is_err() {
        return Lookup::Unavailable;
    }
    normalize(&bytes, png).map_or(Lookup::Missing, Lookup::Image)
}

fn normalize(bytes: &[u8], png: bool) -> Option<Vec<u8>> {
    let jpeg = bytes.starts_with(&[0xff, 0xd8, 0xff]) && bytes.len() as u64 <= MAX_BYTES;
    let png = png && bytes.starts_with(b"\x89PNG\r\n\x1a\n") && bytes.len() as u64 <= MAX_PNG_BYTES;
    if !jpeg && !png {
        return None;
    }
    let (width, height) = images::require_dimensions(bytes).ok()?;
    if width > MAX_SIDE || height > MAX_SIDE {
        return None;
    }
    images::resize_jpeg(bytes, images::COVER_SIZES[0].1).ok().flatten()
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::ImageEncoder;
    use std::sync::mpsc;
    use std::thread;

    fn sample() -> Vec<u8> {
        let mut bytes = Vec::new();
        image::codecs::jpeg::JpegEncoder::new(&mut bytes)
            .encode(&[80, 90, 70], 1, 1, image::ExtendedColorType::Rgb8)
            .unwrap();
        normalize(&bytes, false).unwrap()
    }

    #[test]
    fn cover_decoding_rejects_non_images_truncation_and_oversized_payloads() {
        assert!(normalize(b"<html>not a cover</html>", true).is_none());
        assert!(normalize(&sample()[..8], false).is_none());
        let mut oversized = sample();
        oversized.resize(MAX_BYTES as usize + 1, 0);
        assert!(normalize(&oversized, true).is_none());
    }

    #[test]
    fn png_covers_are_accepted_only_where_asked_and_saved_as_jpeg() {
        let mut png = Vec::new();
        image::codecs::png::PngEncoder::new(&mut png)
            .write_image(&[80, 90, 70, 255], 1, 1, image::ExtendedColorType::Rgba8)
            .unwrap();
        assert!(normalize(&png, false).is_none(), "Gutenberg covers are JPEG");
        assert!(normalize(&png, true).unwrap().starts_with(&[0xff, 0xd8, 0xff]));
        png.resize(MAX_PNG_BYTES as usize + 1, 0);
        assert!(normalize(&png, true).is_none());
    }

    #[test]
    fn indexed_covers_survive_restart_and_are_available_offline() {
        let dir = tempfile::tempdir().unwrap();
        let open = || Cache::open(dir.path().to_owned(), HashSet::new(), HashSet::new(), true);
        let jpeg = sample();
        let covers = Covers::new("gutenberg-covers");
        let cache = open();
        assert!(matches!(covers.resolve(&cache, 35, || Lookup::Image(jpeg.clone())), Lookup::Image(_)));
        drop(cache);
        let reopened = open();
        assert!(matches!(
            Covers::new("gutenberg-covers").resolve(&reopened, 35, || panic!("cached cover must not use the mirror")),
            Lookup::Image(found) if found == jpeg
        ));
    }

    #[test]
    fn unavailable_and_missing_covers_do_not_repeat_requests() {
        let dir = tempfile::tempdir().unwrap();
        let cache = Cache::open(dir.path().into(), HashSet::new(), HashSet::new(), true);
        let covers = Covers::new("gutenberg-covers");
        assert!(matches!(covers.resolve(&cache, 1, || Lookup::Missing), Lookup::Missing));
        assert!(matches!(covers.resolve(&cache, 1, || panic!("missing cover should be remembered")), Lookup::Missing));
        assert!(matches!(covers.resolve(&cache, 2, || Lookup::Unavailable), Lookup::Unavailable));
        assert!(matches!(covers.resolve(&cache, 3, || panic!("mirror is cooling down")), Lookup::Unavailable));
    }

    #[test]
    fn concurrent_requests_for_the_same_cover_share_a_download() {
        let dir = tempfile::tempdir().unwrap();
        let cache = Cache::open(dir.path().into(), HashSet::new(), HashSet::new(), true);
        let covers = Covers::new("gutenberg-covers");
        let (started, ready) = mpsc::channel();
        let (release, finish) = mpsc::channel();
        thread::scope(|scope| {
            let (cache, covers) = (&cache, &covers);
            let first = scope.spawn(move || {
                covers.resolve(cache, 35, || {
                    started.send(()).unwrap();
                    finish.recv().unwrap();
                    Lookup::Image(sample())
                })
            });
            ready.recv_timeout(Duration::from_secs(1)).unwrap();
            let second = scope.spawn(|| covers.resolve(cache, 35, || panic!("duplicate download")));
            release.send(()).unwrap();
            assert!(matches!(first.join().unwrap(), Lookup::Image(_)));
            assert!(matches!(second.join().unwrap(), Lookup::Image(_)));
        });
    }
}
