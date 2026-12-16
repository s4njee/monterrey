//! An offline index of Google's open-source font repository. Only an explicit
//! install fetches a file, and callers cannot supply a download URL.
use serde::Deserialize;
use std::io::Read;
use std::sync::OnceLock;
use std::time::Duration;
use ureq::Agent;

#[derive(Deserialize)]
pub struct GoogleFont(String, String, String, u64);

#[derive(Deserialize)]
struct Catalog {
    rev: String,
    fonts: Vec<GoogleFont>,
}

fn catalog() -> &'static Catalog {
    static INDEX: OnceLock<Catalog> = OnceLock::new();
    INDEX.get_or_init(|| serde_json::from_str(include_str!("google-fonts.json")).expect("valid Google Fonts index"))
}

pub fn families() -> &'static [GoogleFont] {
    &catalog().fonts
}

pub fn get(id: &str) -> Option<&'static GoogleFont> {
    families().iter().find(|font| font.id() == id)
}

impl GoogleFont {
    pub fn id(&self) -> &str {
        &self.0
    }
    pub fn name(&self) -> &str {
        &self.1
    }

    fn url(&self) -> String {
        format!("https://raw.githubusercontent.com/google/fonts/{}/{}", catalog().rev, self.2)
    }

    pub fn download(&self) -> Result<Vec<u8>, &'static str> {
        static CLIENT: OnceLock<Agent> = OnceLock::new();
        let client = CLIENT.get_or_init(|| {
            Agent::config_builder()
                .https_only(true)
                .max_redirects(0)
                .timeout_connect(Some(Duration::from_secs(5)))
                .timeout_global(Some(Duration::from_secs(30)))
                .user_agent(concat!("MonterreyDesktop/", env!("CARGO_PKG_VERSION")))
                .build()
                .into()
        });
        let mut response = client
            .get(self.url())
            .call()
            .map_err(|_| "Could not download this Google font. Check your connection and retry.")?;
        if response.status() != 200 {
            return Err("This Google font is temporarily unavailable.");
        }
        let mut bytes = Vec::new();
        response
            .body_mut()
            .as_reader()
            .take(self.3 + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| "Could not finish downloading the font. Try again.")?;
        if bytes.len() as u64 != self.3 {
            return Err("The download did not match this font. Try again.");
        }
        Ok(bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn catalog_has_unique_families_and_bounded_pinned_font_files() {
        let mut ids = HashSet::new();
        assert!(families().len() > 1000);
        assert_eq!(catalog().rev.len(), 40);
        assert!(catalog().rev.bytes().all(|b| b.is_ascii_hexdigit()));
        for font in families() {
            assert!(font.id().starts_with("google-") && font.id().len() == 31);
            assert!(font.id()[7..].bytes().all(|b| b.is_ascii_hexdigit()));
            assert!(ids.insert(font.id()));
            assert!(!font.name().trim().is_empty());
            let parts: Vec<_> = font.2.split('/').collect();
            assert_eq!(parts.len(), 3);
            assert!(matches!(parts[0], "ofl" | "apache" | "ufl"));
            assert!(parts[1].bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit()));
            assert!(
                parts[2].bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'%' | b'-' | b'_' | b'.' | b'~'))
            );
            assert!(parts[2].ends_with(".ttf") || parts[2].ends_with(".otf"));
            assert!((1..=(12 << 20)).contains(&font.3));
        }
        let font = families().iter().find(|font| font.name() == "Roboto").unwrap();
        assert!(font.url().starts_with("https://raw.githubusercontent.com/google/fonts/"));
        assert!(get("../font.ttf").is_none());
    }
}
