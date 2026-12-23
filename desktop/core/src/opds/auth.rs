//! Signing in to a catalog (B13.6): Basic, Digest (Calibre's default over http), bearer
//! tokens, and OPDS Authentication 1.0, whose document names the catalog and its fields
//! and may offer a password for an OAuth token.
//!
//! A password is sent only once the catalog has asked for one, in the safest way it offers.

use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use base64::Engine;
use md5::Md5;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest as _, Sha256};
use url::Url;

use super::{hex, localized, resolve};

pub(super) const DOCUMENT: &str = "application/opds-authentication+json";

/// What signs in to a catalog.
#[derive(Clone, Debug, PartialEq)]
pub(super) enum Credentials {
    Login { user: String, password: String },
    Token(String),
}

/// Credentials for one origin, and how it asked for them last time.
pub(super) struct Auth {
    pub origin: url::Origin,
    pub credentials: Credentials,
    pub scheme: Arc<Mutex<Option<Scheme>>>,
}

#[derive(Clone, Debug, PartialEq)]
pub(super) enum Scheme {
    Basic,
    Digest(Digest),
}

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Digest {
    realm: String,
    nonce: String,
    opaque: Option<String>,
    /// As the server wrote it, or empty when it didn't.
    algorithm: String,
    /// `qop="auth"` was offered. Without it the older form of RFC 2069 is used.
    qop: bool,
    count: u32,
}

impl Auth {
    /// The Authorization header for a GET of `url`, or none before the catalog has asked.
    pub(super) fn header(&self, url: &Url) -> Option<String> {
        let (user, password) = match &self.credentials {
            Credentials::Token(token) => return Some(format!("Bearer {token}")),
            Credentials::Login { user, password } => (user, password),
        };
        let mut scheme = self.scheme.lock().unwrap_or_else(|e| e.into_inner());
        match scheme.as_mut()? {
            Scheme::Basic => {
                let token = base64::engine::general_purpose::STANDARD.encode(format!("{user}:{password}"));
                Some(format!("Basic {token}"))
            }
            Scheme::Digest(digest) => {
                digest.count += 1;
                Some(digest.answer(user, password, "GET", url, &client_nonce(digest.count)))
            }
        }
    }

    pub(super) fn known(&self) -> bool {
        matches!(self.credentials, Credentials::Token(_)) || self.scheme().is_some()
    }

    fn scheme(&self) -> Option<Scheme> {
        self.scheme.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    pub(super) fn set(&self, scheme: Scheme) {
        *self.scheme.lock().unwrap_or_else(|e| e.into_inner()) = Some(scheme);
    }

    /// Whether to try once more after a refusal: the catalog asks in a way not tried yet,
    /// or the number it gave for Digest has run out.
    pub(super) fn answer(&self, asked: &[Challenge], fresh: bool) -> bool {
        if matches!(self.credentials, Credentials::Token(_)) {
            return false;
        }
        let Some(next) = scheme(asked) else { return false };
        let again = match (self.scheme(), &next) {
            (None, _) => true,
            (Some(Scheme::Basic), Scheme::Basic) => false,
            (Some(Scheme::Digest(old)), Scheme::Digest(new)) => !fresh && old.nonce != new.nonce,
            _ => !fresh,
        };
        if again {
            self.set(next);
        }
        again
    }
}

/// A number used once, so two answers are never the same.
fn client_nonce(count: u32) -> String {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or_default();
    // RandomState is seeded by the operating system.
    use std::hash::{BuildHasher, Hasher};
    let seed = std::collections::hash_map::RandomState::new().build_hasher().finish();
    hex(&Sha256::digest(format!("{seed}{now}{count}"))[..8])
}

impl Digest {
    fn answer(&self, user: &str, password: &str, method: &str, url: &Url, cnonce: &str) -> String {
        let (name, session) = match self.algorithm.to_ascii_uppercase().strip_suffix("-SESS") {
            Some(name) => (name.to_string(), true),
            None => (self.algorithm.to_ascii_uppercase(), false),
        };
        let hash = |text: String| {
            if name == "SHA-256" { hex(&Sha256::digest(text)) } else { hex(&Md5::digest(text)) }
        };
        let uri = &url[url::Position::BeforePath..url::Position::AfterQuery];
        let mut secret = hash(format!("{user}:{}:{password}", self.realm));
        if session {
            secret = hash(format!("{secret}:{}:{cnonce}", self.nonce));
        }
        let request = hash(format!("{method}:{uri}"));
        let count = format!("{:08x}", self.count);
        let response = if self.qop {
            hash(format!("{secret}:{}:{count}:{cnonce}:auth:{request}", self.nonce))
        } else {
            hash(format!("{secret}:{}:{request}", self.nonce))
        };
        let quoted = |s: &str| s.replace('\\', "\\\\").replace('"', "\\\"");
        let mut out = format!(
            "Digest username=\"{}\", realm=\"{}\", nonce=\"{}\", uri=\"{uri}\", response=\"{response}\"",
            quoted(user),
            quoted(&self.realm),
            quoted(&self.nonce),
        );
        if !self.algorithm.is_empty() {
            out.push_str(&format!(", algorithm={}", self.algorithm));
        }
        if let Some(opaque) = &self.opaque {
            out.push_str(&format!(", opaque=\"{}\"", quoted(opaque)));
        }
        if self.qop {
            out.push_str(&format!(", qop=auth, nc={count}, cnonce=\"{cnonce}\""));
        } else if session {
            out.push_str(&format!(", cnonce=\"{cnonce}\""));
        }
        out
    }
}

/// One way of signing in from a `WWW-Authenticate` header.
#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Challenge {
    pub scheme: String,
    params: Vec<(String, String)>,
}

impl Challenge {
    pub(super) fn named(scheme: &str) -> Self {
        Self { scheme: scheme.into(), params: Vec::new() }
    }

    fn get(&self, name: &str) -> Option<&str> {
        self.params.iter().find(|(n, _)| n == name).map(|(_, v)| v.as_str())
    }
}

/// Reads the challenges in one header, which may hold several separated by commas.
pub(super) fn challenges(header: &str) -> Vec<Challenge> {
    let mut out: Vec<Challenge> = Vec::new();
    let mut rest = header.trim();
    while !rest.is_empty() {
        rest = rest.trim_start_matches([',', ' ', '\t']);
        let end = rest.find([' ', '\t', ',', '=']).unwrap_or(rest.len());
        let word = &rest[..end];
        if word.is_empty() {
            break;
        }
        let after = rest[end..].trim_start();
        // "name=value" belongs to the challenge before it; a word alone starts another.
        let Some(value) = after.strip_prefix('=').filter(|_| !out.is_empty()) else {
            out.push(Challenge::named(&word.to_ascii_lowercase()));
            rest = after.strip_prefix('=').unwrap_or(after);
            continue;
        };
        let value = value.trim_start();
        let (value, next) = if let Some(quoted) = value.strip_prefix('"') {
            let mut text = String::new();
            let mut end = quoted.len();
            let mut chars = quoted.char_indices();
            while let Some((at, c)) = chars.next() {
                match c {
                    '\\' => text.extend(chars.next().map(|(_, c)| c)),
                    '"' => {
                        end = at + 1;
                        break;
                    }
                    c => text.push(c),
                }
            }
            (text, &quoted[end..])
        } else {
            let end = value.find([',', ' ', '\t']).unwrap_or(value.len());
            (value[..end].to_string(), &value[end..])
        };
        if let Some(challenge) = out.last_mut() {
            challenge.params.push((word.to_ascii_lowercase(), value));
        }
        rest = next;
    }
    out
}

/// The safest of the ways offered that sign in with a name and password.
fn scheme(asked: &[Challenge]) -> Option<Scheme> {
    let digest = |wanted: &str| {
        asked.iter().filter(|c| c.scheme == "digest").find_map(|c| {
            let algorithm = c.get("algorithm").unwrap_or_default();
            let name = algorithm.to_ascii_uppercase();
            let name = name.strip_suffix("-SESS").unwrap_or(&name);
            let qop = c.get("qop");
            let auth = qop.is_some_and(|q| q.split(',').any(|q| q.trim().eq_ignore_ascii_case("auth")));
            let matches = name == wanted || (name.is_empty() && wanted == "MD5");
            (matches && (auth || qop.is_none())).then(|| {
                Scheme::Digest(Digest {
                    realm: c.get("realm").unwrap_or_default().into(),
                    nonce: c.get("nonce").unwrap_or_default().into(),
                    opaque: c.get("opaque").map(str::to_string),
                    algorithm: algorithm.into(),
                    qop: auth,
                    count: 0,
                })
            })
        })
    };
    digest("SHA-256")
        .or_else(|| digest("MD5"))
        .or_else(|| asked.iter().any(|c| c.scheme == "basic").then_some(Scheme::Basic))
}

/// What the sign-in form shows, from an authentication document when there is one.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Ask {
    #[serde(skip_serializing_if = "String::is_empty")]
    pub title: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub description: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub login_label: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub password_label: String,
    /// The logo as a data: address, so the page never fetches it itself.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub logo: Option<String>,
    /// A name and password can sign in here.
    pub password: bool,
    /// The catalog takes a token.
    pub token: bool,
    #[serde(skip)]
    pub logo_url: Option<String>,
    #[serde(skip)]
    pub oauth: Option<OAuth>,
    #[serde(skip)]
    pub basic: bool,
}

/// OAuth with a name and password (RFC 6749, section 4.3).
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct OAuth {
    pub authenticate: String,
    pub refresh: Option<String>,
}

/// An OAuth sign-in as the keychain holds it. The password itself is never kept.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub(super) struct Grant {
    pub access: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub refresh: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub refresh_url: Option<String>,
}

impl Ask {
    pub(super) fn new(asked: &[Challenge], document: Option<(&[u8], &Url)>) -> Self {
        let mut ask = document.and_then(|(bytes, url)| Self::document(bytes, url)).unwrap_or_default();
        ask.password |= scheme(asked).is_some();
        ask.token |= asked.iter().any(|c| c.scheme == "bearer");
        if !ask.password && !ask.token {
            // It didn't say how, so offer both.
            (ask.password, ask.token) = (true, true);
        }
        ask
    }

    fn document(bytes: &[u8], url: &Url) -> Option<Self> {
        let value: Value = serde_json::from_slice(bytes).ok()?;
        let flows = value["authentication"].as_array()?;
        let text = |value: &Value, limit: usize| localized(value).chars().take(limit).collect::<String>();
        let link = |links: &Value, wanted: &str| {
            links.as_array().into_iter().flatten().find_map(|l| {
                let rel = &l["rel"];
                let matches = rel == wanted || rel.as_array().is_some_and(|r| r.iter().any(|r| r == wanted));
                matches.then(|| resolve(url, l["href"].as_str().unwrap_or_default())).flatten()
            })
        };
        let mut ask = Self {
            title: text(&value["title"], 200),
            description: text(&value["description"], 1000),
            logo_url: link(&value["links"], "logo"),
            ..Self::default()
        };
        for flow in flows {
            match flow["type"].as_str().unwrap_or_default() {
                "http://opds-spec.org/auth/basic" => (ask.basic, ask.password) = (true, true),
                "http://opds-spec.org/auth/oauth/password" => {
                    let Some(authenticate) = link(&flow["links"], "authenticate") else { continue };
                    ask.password = true;
                    ask.oauth = Some(OAuth { authenticate, refresh: link(&flow["links"], "refresh") });
                }
                // Signing in on a web page isn't supported, but a token made there is.
                "http://opds-spec.org/auth/oauth/implicit" => {
                    ask.token = true;
                    continue;
                }
                _ => continue,
            }
            if ask.login_label.is_empty() {
                ask.login_label = text(&flow["labels"]["login"], 80);
                ask.password_label = text(&flow["labels"]["password"], 80);
            }
        }
        Some(ask)
    }
}

/// The address of an authentication document in a `Link` header.
pub(super) fn document_link(header: &str, url: &Url) -> Option<String> {
    header.split(",<").chain(header.split(", <").skip(1)).find_map(|link| {
        let (href, params) = link.trim().trim_start_matches('<').split_once('>')?;
        params.contains("http://opds-spec.org/auth/document").then(|| resolve(url, href)).flatten()
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn headers_with_several_challenges_are_read() {
        let asked = challenges(
            r#"Basic realm="My, \"books\"", charset="UTF-8", Bearer realm="x", Digest realm=a, nonce="n=1", qop="auth,auth-int""#,
        );
        assert_eq!(asked.iter().map(|c| c.scheme.as_str()).collect::<Vec<_>>(), ["basic", "bearer", "digest"]);
        assert_eq!(asked[0].get("realm"), Some("My, \"books\""));
        assert_eq!(asked[2].get("nonce"), Some("n=1"));
        assert!(matches!(scheme(&asked), Some(Scheme::Digest(_))), "Digest hides the password; Basic doesn't");
        assert_eq!(challenges("Negotiate"), [Challenge::named("negotiate")]);
        assert!(challenges("").is_empty());
    }

    fn digest(header: &str) -> Digest {
        match scheme(&challenges(header)) {
            Some(Scheme::Digest(mut d)) => {
                d.count = 1;
                d
            }
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn digest_answers_match_the_rfc_examples() {
        // RFC 2617, section 3.5.
        let d = digest(
            r#"Digest realm="testrealm@host.com", qop="auth,auth-int", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", opaque="5ccc069c403ebaf9f0171e9517f40e41""#,
        );
        let url = Url::parse("http://www.nowhere.org/dir/index.html").unwrap();
        let answer = d.answer("Mufasa", "Circle Of Life", "GET", &url, "0a4f113b");
        assert!(answer.contains(r#"response="6629fae49393a05397450978507c4ef1""#), "{answer}");
        assert!(answer.contains("nc=00000001") && answer.contains(r#"uri="/dir/index.html""#), "{answer}");
        // RFC 7616, section 3.9.1.
        let d = digest(
            r#"Digest realm="http-auth@example.org", qop="auth, auth-int", algorithm=SHA-256, nonce="7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v", opaque="FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS""#,
        );
        let answer = d.answer(
            "Mufasa",
            "Circle of Life",
            "GET",
            &Url::parse("http://www.example.org/dir/index.html").unwrap(),
            "f2/wE4q74E6zIJEtWaHKaf5wv/H5QzzpXusqGemxURZJ",
        );
        assert!(
            answer.contains(r#"response="753927fa0e85d155564e2e272a28d1802ca10daf4496794697cf8db5856cb6c1""#),
            "{answer}"
        );
    }

    #[test]
    fn authentication_documents_name_the_fields() {
        let url = Url::parse("https://example.com/opds").unwrap();
        let document = br#"{"id": "https://example.com/auth.json", "title": "Public Library",
            "description": "Enter your card number.",
            "links": [{"rel": "logo", "href": "/logo.jpg", "type": "image/jpeg"}],
            "authentication": [
              {"type": "http://opds-spec.org/auth/basic", "labels": {"login": "Library card", "password": "PIN"}},
              {"type": "http://opds-spec.org/auth/oauth/password",
               "links": [{"rel": "authenticate", "href": "/token"}, {"rel": "refresh", "href": "/refresh"}]}]}"#;
        let ask = Ask::new(&[], Some((document, &url)));
        assert_eq!((ask.login_label.as_str(), ask.password_label.as_str()), ("Library card", "PIN"));
        assert_eq!(ask.logo_url.as_deref(), Some("https://example.com/logo.jpg"));
        assert_eq!(ask.oauth.as_ref().unwrap().authenticate, "https://example.com/token");
        assert!(ask.password && ask.basic && !ask.token);
        assert_eq!(
            document_link(r#"</auth>; rel="http://opds-spec.org/auth/document"; type="x""#, &url).unwrap(),
            "https://example.com/auth"
        );
    }
}
