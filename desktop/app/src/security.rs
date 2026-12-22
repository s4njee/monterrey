use tauri::Url;

use monterrey_core::util::percent_decode;

// WebView2 maps custom protocols to HTTP origins. WebKit serves the scheme as-is.
pub(crate) const ORIGIN: &str =
    if cfg!(target_os = "windows") { "http://monterrey.localhost" } else { "monterrey://localhost" };

pub fn policy(path: &str, mime: &str) -> Option<String> {
    let mut parts = path.trim_start_matches('/').split('/').take(4).map(percent_decode);
    let [api, books, id, publication] = std::array::from_fn(|_| parts.next().unwrap_or_default());
    if api == "api" && books == "books" && publication == "pub" {
        if id.is_empty() || !id.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_')) {
            return Some("default-src 'none'; frame-ancestors 'none'; sandbox".into());
        }
        // Directly loaded publication documents always receive a non-scriptable policy.
        // The navigator applies its own policy to the separate frame it assembles from a resource.
        let book = format!("{ORIGIN}/api/books/{id}/pub/");
        return Some(format!(
            "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; sandbox; \
             style-src {book} 'unsafe-inline'; img-src {book} data:; font-src {book} data:; media-src {book}"
        ));
    }
    mime.starts_with("text/html").then(|| {
        format!(
            "default-src 'none'; script-src {ORIGIN}/assets/ 'wasm-unsafe-eval'; \
             style-src {ORIGIN} blob: 'unsafe-inline'; img-src {ORIGIN} data: blob:; font-src {ORIGIN} data:; \
             media-src {ORIGIN} blob:; connect-src {ORIGIN}; worker-src {ORIGIN}/assets/ blob:; frame-src blob:; \
             base-uri {ORIGIN}/api/books/; form-action 'none'"
        )
    })
}

pub fn shell_url(url: &Url) -> bool {
    let own_origin = (url.scheme() == "monterrey" && url.host_str() == Some("localhost"))
        || (cfg!(target_os = "windows") && url.scheme() == "http" && url.host_str() == Some("monterrey.localhost"));
    own_origin
        && url.port().is_none()
        && url.username().is_empty()
        && url.password().is_none()
        && (matches!(
            url.path(),
            "/" | "/server"
                | crate::windows::HOME_PAGE
                | crate::windows::MANGA_PAGE
                | crate::windows::CATALOGS_PAGE
                | crate::windows::WORDS_PAGE
        ) || url.path().starts_with("/books/")
            || url.path().starts_with("/read/")
            || (cfg!(feature = "pdf-spike") && url.path() == "/pdf-spike.html"))
}

pub fn allow_navigation(url: &Url) -> bool {
    // Readium uses blob documents inside its frames. The shell's response policy
    // admits only blob frames, and publication documents cannot create new ones.
    shell_url(url) || url.scheme() == "blob" || url.as_str() == "about:blank"
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn separates_shell_and_publication_content_policies() {
        let shell = policy("/read/book", "text/html").unwrap();
        let publication = policy("/api/books/book/pub/OEBPS/chapter.xhtml", "application/xhtml+xml").unwrap();
        assert!(shell.contains("frame-src blob:"));
        assert!(shell.contains(&format!("script-src {ORIGIN}/assets/")));
        assert!(publication.contains("default-src 'none'"));
        assert!(publication.contains("frame-ancestors 'none'; sandbox"));
        assert!(publication.contains(&format!("img-src {ORIGIN}/api/books/book/pub/ data:")));
        assert!(policy("/api/books/book/file", "application/pdf").is_none());
    }

    #[test]
    fn navigation_only_admits_shell_pages_and_reader_frames() {
        assert!(shell_url(&"monterrey://localhost/read/book".parse().unwrap()));
        assert!(shell_url(&"monterrey://localhost/gutenberg?q=frankenstein".parse().unwrap()));
        assert!(shell_url(&"monterrey://localhost/manga".parse().unwrap()));
        assert!(shell_url(&"monterrey://localhost/words".parse().unwrap()));
        assert!(shell_url(
            &"monterrey://localhost/catalogs?catalog=a1&url=https%3A%2F%2Fx.org%2Fopds".parse().unwrap()
        ));
        assert!(allow_navigation(&"blob:monterrey://localhost/reader-frame".parse().unwrap()));
        assert!(allow_navigation(&"about:blank".parse().unwrap()));
        for url in ["monterrey://localhost/api/books/book/pub/chapter.xhtml", "https://reader-fixture.invalid/"] {
            assert!(!allow_navigation(&url.parse().unwrap()));
        }
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn webview2_origin_can_navigate_to_reader_but_not_publication_documents() {
        assert!(shell_url(&"http://monterrey.localhost/read/book".parse().unwrap()));
        for url in [
            "http://monterrey.localhost/api/books/book/pub/chapter.xhtml",
            "http://monterrey.localhost:8443/read/book",
            "http://other.localhost/read/book",
        ] {
            assert!(!allow_navigation(&url.parse().unwrap()));
        }
    }
}
