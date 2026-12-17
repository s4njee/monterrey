//! Optional, pinned waifu2x engine + CUNet model. The repo and normal desktop
//! installer contain no model or helper executable. Rendering is local.
use std::{
    collections::{HashMap, VecDeque},
    fs::{self, File},
    io::{Cursor, Read, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    thread,
    time::{Duration, Instant},
};

use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use crate::{archive::read_bounded, images::require_dimensions};

const REPO: &str = "https://github.com/nihui/waifu2x-ncnn-vulkan";
const MODEL: &str = "models-cunet";
const MAX_INPUT_AREA: u64 = 6_000_000;
const MAX_OUTPUT: u64 = 48 << 20;
const CANCELLED: &str = "Upscaling was cancelled.";
const VERIFY_ERROR: &str = "Downloaded files did not match the pinned model package.";
const MISSING: &str = "The Waifu2x model is not installed. Download it from Aa.";

#[derive(Deserialize)]
struct Piece {
    name: String,
    bytes: u64,
    sha256: String,
}
#[derive(Deserialize)]
struct Package {
    bytes: u64,
    sha256: String,
    files: Vec<Piece>,
}
#[derive(Deserialize)]
struct Release {
    tag: String,
    common: Vec<Piece>,
    #[serde(flatten)]
    platforms: HashMap<String, Package>,
}

fn release() -> &'static Release {
    static RELEASE: OnceLock<Release> = OnceLock::new();
    RELEASE.get_or_init(|| serde_json::from_str(include_str!("waifu2x-release.json")).expect("valid waifu2x manifest"))
}

fn package() -> Option<&'static Package> {
    let available = cfg!(all(target_arch = "x86_64", any(target_os = "linux", target_os = "windows")))
        || cfg!(all(target_os = "macos", any(target_arch = "x86_64", target_arch = "aarch64")));
    available.then(|| release().platforms.get(std::env::consts::OS)).flatten()
}

fn prefix() -> String {
    format!("waifu2x-ncnn-vulkan-{}-{}", release().tag, std::env::consts::OS)
}

fn engine_name() -> &'static str {
    if cfg!(windows) { "waifu2x-ncnn-vulkan.exe" } else { "waifu2x-ncnn-vulkan" }
}

fn plain_dir(path: &Path) -> bool {
    path.symlink_metadata().is_ok_and(|meta| meta.is_dir())
}

fn matches(data: &[u8], size: u64, sha: &str) -> bool {
    data.len() as u64 == size && format!("{:x}", Sha256::digest(data)) == sha
}

fn files(pack: &Package) -> impl Iterator<Item = &Piece> {
    release().common.iter().chain(&pack.files)
}

fn installed(path: &Path, pack: &Package) -> bool {
    plain_dir(path)
        && plain_dir(&path.join(MODEL))
        && files(pack).all(|piece| {
            let file = path.join(&piece.name);
            file.symlink_metadata().is_ok_and(|meta| meta.is_file() && meta.len() == piece.bytes)
                && File::open(file)
                    .ok()
                    .and_then(|file| read_bounded(file, piece.bytes).ok())
                    .is_some_and(|data| matches(&data, piece.bytes, &piece.sha256))
        })
}

#[derive(Default)]
struct Download {
    stop: Option<Arc<AtomicBool>>,
    bytes: u64,
    error: Option<String>,
}

struct Job {
    token: String,
    stop: Arc<AtomicBool>,
}

#[derive(Default)]
struct Jobs {
    active: HashMap<String, Job>,
    // The WebView may abort a request before its native worker has started.
    cancelled: VecDeque<(String, String)>,
}

#[derive(Default)]
pub struct Upscale {
    download: Arc<Mutex<Download>>,
    jobs: Mutex<Jobs>,
    rendering: Mutex<()>,
}

impl Upscale {
    fn path(data: &Path) -> PathBuf {
        data.join(prefix())
    }

    pub(crate) fn cache_version() -> String {
        format!("waifu2x-cunet-{}-scale2", release().tag)
    }

    pub fn status(&self, data: &Path) -> Value {
        let ready = package().is_some_and(|pack| installed(&Self::path(data), pack));
        let progress = self.download.lock().unwrap_or_else(|error| error.into_inner());
        json!({
            "supported": package().is_some(),
            "installed": ready,
            "downloading": progress.stop.is_some(),
            "receivedBytes": progress.bytes, "totalBytes": package().map_or(0, |pack| pack.bytes),
            "source": format!("{REPO}/releases/tag/{}", release().tag),
            "error": progress.error,
        })
    }

    pub fn start_install(&self, data: &Path) -> Result<(), &'static str> {
        let pack = package().ok_or("The model package is unavailable on this platform.")?;
        let mut progress = self.download.lock().unwrap_or_else(|error| error.into_inner());
        if progress.stop.is_some() || installed(&Self::path(data), pack) {
            return Ok(());
        }
        let state = self.download.clone();
        let stop = Arc::new(AtomicBool::new(false));
        *progress = Download { stop: Some(stop.clone()), ..Download::default() };
        let data = data.to_owned();
        thread::spawn(move || {
            let update = |bytes| state.lock().unwrap_or_else(|error| error.into_inner()).bytes = bytes;
            let result = install_package(&data, pack, &stop, update);
            let mut progress = state.lock().unwrap_or_else(|error| error.into_inner());
            progress.stop = None;
            progress.error = result.err().filter(|_| !stop.load(Ordering::Relaxed));
        });
        Ok(())
    }

    pub fn stop_install(&self) {
        if let Some(stop) = &self.download.lock().unwrap_or_else(|error| error.into_inner()).stop {
            stop.store(true, Ordering::Relaxed);
        }
    }

    pub fn valid_token(token: &str) -> bool {
        token.len() == 32 && token.bytes().all(|byte| byte.is_ascii_hexdigit())
    }

    pub fn cancel(&self, owner: &str, token: &str) {
        let mut jobs = self.jobs.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(job) = jobs.active.get(owner)
            && job.token == token
        {
            job.stop.store(true, Ordering::Relaxed);
        }
        jobs.cancelled.push_back((owner.into(), token.into()));
        if jobs.cancelled.len() > 64 {
            jobs.cancelled.pop_front();
        }
    }

    pub fn cancel_window(&self, owner: &str) {
        if let Some(job) = self.jobs.lock().unwrap_or_else(|e| e.into_inner()).active.remove(owner) {
            job.stop.store(true, Ordering::Relaxed);
        }
    }

    pub(crate) fn render(
        &self,
        owner: &str,
        token: &str,
        data: &Path,
        cache: &Path,
        input: impl FnOnce(&AtomicBool) -> Result<Vec<u8>, String>,
    ) -> Result<Vec<u8>, String> {
        let pack = package().ok_or("Upscaling is unavailable on this platform.")?;
        let model = Self::path(data);
        let stop = Arc::new(AtomicBool::new(false));
        {
            let mut jobs = self.jobs.lock().unwrap_or_else(|e| e.into_inner());
            if jobs.cancelled.iter().any(|(who, id)| who == owner && id == token) {
                return Err(CANCELLED.into());
            }
            if let Some(previous) = jobs.active.insert(owner.into(), Job { token: token.into(), stop: stop.clone() }) {
                previous.stop.store(true, Ordering::Relaxed);
            }
        }
        let result = (|| {
            check_cancel(&stop)?;
            if !installed(&model, pack) {
                return Err(MISSING.into());
            }
            check_cancel(&stop)?;
            // A solid archive can still be extracting its next page. Don't
            // occupy the single inference slot while waiting for that input.
            let bytes = input(&stop)?;
            let _worker = self.rendering.lock().unwrap_or_else(|e| e.into_inner());
            check_cancel(&stop)?;
            infer(&model, cache, &bytes, &stop)
        })();
        let mut jobs = self.jobs.lock().unwrap_or_else(|e| e.into_inner());
        if jobs.active.get(owner).is_some_and(|job| job.token == token) {
            jobs.active.remove(owner);
        }
        result
    }
}

pub(crate) fn check_cancel(stop: &AtomicBool) -> Result<(), String> {
    if stop.load(Ordering::Relaxed) { Err(CANCELLED.into()) } else { Ok(()) }
}

fn install_package(data: &Path, pack: &Package, stop: &AtomicBool, update: impl Fn(u64)) -> Result<(), String> {
    let fs_error = |_| "Could not save the model in this desktop profile.".to_string();
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .https_only(true)
        .max_redirects(4)
        .timeout_global(Some(Duration::from_secs(120)))
        .timeout_connect(Some(Duration::from_secs(10)))
        .timeout_recv_body(Some(Duration::from_secs(90)))
        .user_agent("MonterreyDesktop")
        .build()
        .into();
    let name = prefix();
    let url = format!("{REPO}/releases/download/{}/{name}.zip", release().tag);
    let mut result =
        agent.get(&url).call().map_err(|_| "Could not download the model. Check your connection and retry.")?;
    let mut response = result.body_mut().as_reader();
    let mut archive = Vec::with_capacity(pack.bytes as usize);
    let mut buffer = [0; 65536];
    loop {
        check_cancel(stop)?;
        let count = response.read(&mut buffer).map_err(|_| "The model download was interrupted.")?;
        if count == 0 {
            break;
        }
        if archive.len() as u64 + count as u64 > pack.bytes {
            return Err(VERIFY_ERROR.into());
        }
        archive.extend_from_slice(&buffer[..count]);
        update(archive.len() as u64);
    }
    if !matches(&archive, pack.bytes, &pack.sha256) {
        return Err(VERIFY_ERROR.into());
    }
    let mut zip = zip::ZipArchive::new(Cursor::new(archive)).map_err(|_| VERIFY_ERROR)?;
    fs::create_dir_all(data).map_err(fs_error)?;
    let staged = tempfile::tempdir_in(data).map_err(fs_error)?;
    fs::create_dir(staged.path().join(MODEL)).map_err(fs_error)?;
    for piece in files(pack) {
        check_cancel(stop)?;
        let entry = zip.by_name(&format!("{name}/{}", piece.name)).map_err(|_| VERIFY_ERROR)?;
        let bytes = read_bounded(entry, piece.bytes).map_err(|_| VERIFY_ERROR)?;
        if !matches(&bytes, piece.bytes, &piece.sha256) {
            return Err(VERIFY_ERROR.into());
        }
        let path = staged.path().join(&piece.name);
        let mut file = File::create(&path).map_err(fs_error)?;
        file.write_all(&bytes).and_then(|_| file.sync_all()).map_err(fs_error)?;
        #[cfg(unix)]
        if piece.name == engine_name() {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&path, fs::Permissions::from_mode(0o700)).map_err(fs_error)?;
        }
    }
    check_cancel(stop)?;
    let target = Upscale::path(data);
    if target.symlink_metadata().is_ok() {
        if installed(&target, pack) {
            return Ok(());
        }
        if !plain_dir(&target) {
            return Err("The model install location is not a regular directory.".into());
        }
        let backup = tempfile::tempdir_in(data).map_err(fs_error)?;
        fs::rename(&target, backup.path().join("previous")).map_err(fs_error)?;
        if let Err(error) = fs::rename(staged.path(), &target) {
            let _ = fs::rename(backup.path().join("previous"), &target);
            return Err(fs_error(error));
        }
    } else {
        fs::rename(staged.path(), &target).map_err(fs_error)?;
    }
    Ok(())
}

fn infer(model: &Path, cache: &Path, bytes: &[u8], stop: &AtomicBool) -> Result<Vec<u8>, String> {
    let (width, height) = require_dimensions(bytes)?;
    if u64::from(width) * u64::from(height) > MAX_INPUT_AREA || width > 8192 || height > 8192 {
        return Err("This page is too large to upscale safely. The original is still available.".into());
    }
    let extension = match image::guess_format(bytes) {
        Ok(image::ImageFormat::Jpeg) => "jpg",
        Ok(image::ImageFormat::Png) => "png",
        Ok(image::ImageFormat::WebP) => "webp",
        _ => return Err("Waifu2x currently supports JPEG, PNG and WebP pages.".into()),
    };
    let write_error = |_| "Could not prepare this page in the desktop cache.".to_string();
    fs::create_dir_all(cache).map_err(write_error)?;
    let work = tempfile::Builder::new().prefix(".upscale-").tempdir_in(cache).map_err(write_error)?;
    let input = work.path().join(format!("page.{extension}"));
    let output = work.path().join("enhanced.png");
    File::create(&input).and_then(|mut file| file.write_all(bytes)).map_err(write_error)?;
    let engine = model.join(engine_name());
    let weights = model.join(MODEL);
    let attempt = |cpu: bool| -> Result<bool, String> {
        check_cancel(stop)?;
        let mut command = Command::new(&engine);
        command
            .current_dir(model)
            .arg("-i")
            .arg(&input)
            .arg("-o")
            .arg(&output)
            .args(["-s", "2", "-n", "-1", "-t", "192", "-j", "1:2:1", "-f", "png"])
            .arg("-m")
            .arg(&weights)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        if cpu {
            command.args(["-g", "-1"]);
        }
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            command.creation_flags(0x08000000);
        }
        let mut child =
            command.spawn().map_err(|_| "The downloaded Waifu2x engine could not start on this desktop.")?;
        let time = Instant::now();
        loop {
            if stop.load(Ordering::Relaxed) || time.elapsed() > Duration::from_secs(90) {
                let _ = child.kill();
                let _ = child.wait();
                check_cancel(stop)?;
                return Err("Upscaling timed out. The original page is still available.".into());
            }
            match child.try_wait() {
                Ok(Some(status)) => return Ok(status.success() && output.is_file()),
                Ok(None) => thread::sleep(Duration::from_millis(35)),
                Err(_) => {
                    let _ = child.kill();
                    let _ = child.wait();
                    return Err("Could not monitor the local upscaler.".into());
                }
            }
        }
    };
    if !attempt(false)? {
        if output.is_file() {
            let _ = fs::remove_file(&output);
        }
        if !attempt(true)? {
            return Err("Waifu2x could not render the page on the GPU or CPU.".into());
        }
    }
    check_cancel(stop)?;
    let result = read_bounded(File::open(output).map_err(write_error)?, MAX_OUTPUT)?;
    if !result.starts_with(b"\x89PNG\r\n\x1a\n") || require_dimensions(&result)? != (width * 2, height * 2) {
        return Err("Waifu2x did not produce a valid 2× image.".into());
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pinned_packages_keep_only_the_scale_model() {
        let release = release();
        assert_eq!(release.platforms.len(), 3);
        for platform in ["linux", "macos", "windows"] {
            let pack = &release.platforms[platform];
            let pieces: Vec<_> = files(pack).collect();
            let weights: Vec<_> = pieces.iter().filter_map(|piece| piece.name.strip_prefix("models-cunet/")).collect();
            assert_eq!(weights, ["scale2.0x_model.bin", "scale2.0x_model.param"]);
            assert!(pieces.iter().all(|piece| {
                piece.bytes > 0 && piece.sha256.len() == 64 && piece.sha256.bytes().all(|b| b.is_ascii_hexdigit())
            }));
            assert!(pack.bytes > 0 && pack.sha256.len() == 64);
        }
        let digest = format!("{:x}", Sha256::digest(b"test"));
        assert!(matches(b"test", 4, &digest));
        assert!(!matches(b"tset", 4, &digest));
        assert!(!matches(b"test", 3, &digest));
    }

    #[test]
    fn cancellation_can_arrive_before_the_render_worker() {
        if package().is_none() {
            return;
        }
        let work = tempfile::tempdir().unwrap();
        let state = Upscale::default();
        let token = "0123456789abcdef0123456789abcdef"; // gitleaks:allow (a test value)
        assert!(Upscale::valid_token(token));
        assert!(!Upscale::valid_token("../scale2.0x_model.bin"));
        state.cancel("comic", token);
        let input = |_: &AtomicBool| panic!("cancelled or missing-model jobs must not read the comic");
        assert_eq!(state.render("comic", token, work.path(), work.path(), input).unwrap_err(), CANCELLED);
        assert_eq!(state.render("other", token, work.path(), work.path(), input).unwrap_err(), MISSING);
    }
}
