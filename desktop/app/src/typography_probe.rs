//! A separate installed build for the typography smoke test. Keep production
//! library data, webview storage, OS keychain, and singleton out of the probe.

use std::path::{Path, PathBuf};

pub const ROOT_ENV: &str = "MONTERREY_TYPOGRAPHY_TEST_ROOT";
const IDENTIFIER: &str = "dev.monterrey.typography-probe";

pub struct Probe(PathBuf);

impl Probe {
    pub fn from_env(identifier: &str) -> Result<Option<Self>, String> {
        Self::configure(identifier, std::env::var_os(ROOT_ENV).as_deref().map(Path::new))
    }

    fn configure(identifier: &str, root: Option<&Path>) -> Result<Option<Self>, String> {
        match (identifier == IDENTIFIER, root) {
            (false, None) => Ok(None),
            (false, Some(_)) => Err("Use the typography probe build, not the production app.".into()),
            (true, None) => Err("Start the typography probe with the typography platform smoke runner.".into()),
            (true, Some(path)) if path.is_absolute() && path.is_dir() => path
                .canonicalize()
                .map(|path| Some(Self(path)))
                .map_err(|error| format!("Could not resolve the scratch profile: {error}")),
            (true, Some(_)) => Err("The typography probe needs an existing absolute scratch profile directory.".into()),
        }
    }

    pub fn data_dir(&self) -> PathBuf {
        self.0.join("data")
    }

    pub fn cache_dir(&self) -> PathBuf {
        self.0.join("cache")
    }

    #[cfg(not(target_os = "macos"))]
    pub fn webview_dir(&self) -> PathBuf {
        self.0.join("webview")
    }

    #[cfg(target_os = "macos")]
    pub fn webview_profile(&self) -> [u8; 16] {
        use sha2::{Digest, Sha256};
        let digest = Sha256::digest(self.0.to_string_lossy().as_bytes());
        let mut id = [0; 16];
        id.copy_from_slice(&digest[..16]);
        id
    }

    pub fn log(&self, message: &[u8]) -> std::io::Result<()> {
        use std::io::Write;
        let line = [message, b"\n"].concat();
        std::fs::OpenOptions::new().create(true).append(true).open(self.0.join("probe.log"))?.write_all(&line)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_separate_probe_identity_can_open_a_scratch_profile() {
        let scratch = tempfile::tempdir().unwrap();
        assert!(Probe::configure("dev.monterrey.desktop", None).unwrap().is_none());
        assert!(Probe::configure("dev.monterrey.desktop", Some(scratch.path())).is_err());
        assert!(Probe::configure(IDENTIFIER, None).is_err());
        assert!(Probe::configure(IDENTIFIER, Some(Path::new("relative"))).is_err());
        let probe = Probe::configure(IDENTIFIER, Some(scratch.path())).unwrap().unwrap();
        assert!(probe.data_dir().starts_with(&probe.0));
        assert_ne!(probe.data_dir(), probe.cache_dir());
        probe.log(b"EPIC4_PASS interactive").unwrap();
        assert_eq!(std::fs::read_to_string(scratch.path().join("probe.log")).unwrap(), "EPIC4_PASS interactive\n");
    }
}
