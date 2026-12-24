//! OPDS catalogs (SA-1): add a catalog by its address, browse and search it,
//! and download a book into the library.
//!
//! - Reads OPDS 1.x (Atom) and OPDS 2.0 (JSON) feeds, and finds search through
//!   an OpenSearch description or a URI template.
//! - A user name is kept with the catalog; its password or token goes to the OS
//!   keychain (through [`Secrets`]) and is sent only to the catalog's own origin,
//!   never to another host a feed links or redirects to (`opds/auth.rs`).
//! - An address with a key in it goes to the keychain too. Files, lists and links
//!   have a stand-in for the key (`opds/keys.rs`).
//! - A comic can be read a page at a time without downloading it (`opds/stream.rs`).
//! - Nothing is fetched until the reader opens a catalog. The last copy of each
//!   page is kept, so a catalog opened offline shows what was last loaded.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{self, Read, Seek, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use base64::Engine;
use quick_xml::Reader;
use quick_xml::events::{BytesStart, Event};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use ureq::Agent;
use url::Url;

use crate::api::Response;
use crate::epub::Epub;
use crate::gutenberg_cover::{Covers, Lookup};
use crate::images;
use crate::remote::{disposition_filename, local_host};
use crate::server::{Account, Secrets};
use crate::store::Store;
use crate::util::{attrs, entity, now_ms, plain_text};

mod auth;
mod kavita;
mod keys;
mod stream;

pub(crate) use auth::Ask;
use auth::{Auth, Challenge, Credentials, Grant, Scheme};
pub(crate) use kavita::Origin;
use keys::Keys;
pub(crate) use stream::{Stream, is_stream};

const FEED_LIMIT: u64 = 8 << 20;
const IMAGE_LIMIT: u64 = 4 << 20;
/// Comic archives can be large; one issue rarely passes a few hundred MiB.
const BOOK_LIMIT: u64 = 1 << 30;
const MAX_REDIRECTS: usize = 5;
const MAX_CATALOGS: usize = 50;
/// Saved pages for offline browsing; the oldest go first.
const MAX_SAVED_PAGES: usize = 400;

const ACCEPT_FEED: &str = "application/atom+xml;profile=opds-catalog, application/atom+xml;q=0.9, \
     application/opds+json;q=0.8, application/json;q=0.7, application/xml;q=0.6, */*;q=0.1";

/// A catalog the reader added. The password is not here: it's in the keychain, and so
/// is an address with a key in it.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SavedCatalog {
    pub id: String,
    pub name: String,
    /// The address, or only its host when `private`.
    pub url: String,
    /// The full address is in the keychain.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub private: bool,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub user: String,
    /// What the keychain holds for signing in: a password unless it says otherwise.
    #[serde(default, skip_serializing_if = "SignIn::is_password")]
    pub sign_in: SignIn,
    /// A search template to use when the feed doesn't offer a working one.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub search: String,
    #[serde(default)]
    pub added_at: i64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum SignIn {
    #[default]
    Password,
    Token,
    /// A token the catalog gave for a password (OPDS Authentication 1.0).
    Oauth,
}

impl SignIn {
    fn is_password(&self) -> bool {
        *self == Self::Password
    }
}

struct Suggestion {
    name: &'static str,
    url: &'static str,
    search: &'static str,
    about: &'static str,
    /// What to type as the user name, when the catalog needs one.
    user: &'static str,
}

const SUGGESTIONS: &[Suggestion] = &[
    Suggestion {
        name: "Project Gutenberg",
        url: "https://www.gutenberg.org/ebooks.opds/",
        // Its OpenSearch description link is broken, so search uses this template.
        search: "https://www.gutenberg.org/ebooks/search.opds/?query={searchTerms}",
        about: "More than 75,000 free ebooks, most of them classics in the public domain.",
        user: "",
    },
    Suggestion {
        name: "Standard Ebooks",
        url: "https://standardebooks.org/feeds/opds",
        search: "",
        about: "Carefully produced public-domain ebooks. The catalog is for members of their Patrons \
                Circle: sign in with your Patrons Circle email address and leave the password empty.",
        user: "Patrons Circle email address",
    },
];

// ---- What the page gets -------------------------------------------------------------------------

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Feed {
    pub title: String,
    pub url: String,
    /// Pages of the catalog to go to: shelves, libraries, series lists.
    #[serde(default)]
    pub navigation: Vec<Link>,
    /// Books, and series or issues that open to a page of their own.
    #[serde(default)]
    pub entries: Vec<Entry>,
    /// Shelves shown on this page, each with a few of its books.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub groups: Vec<Group>,
    /// The ways to filter or sort this page.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub facets: Vec<Facet>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub previous: Option<String>,
    /// The feed's search link: a URI template or an OpenSearch description.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub search: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub total: Option<u64>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Link {
    pub title: String,
    pub href: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub about: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub count: Option<u64>,
    /// A filter that's on.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub active: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Group {
    pub title: String,
    /// The whole shelf's own page.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub href: Option<String>,
    #[serde(default)]
    pub navigation: Vec<Link>,
    #[serde(default)]
    pub entries: Vec<Entry>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Facet {
    pub title: String,
    pub links: Vec<Link>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Entry {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub authors: Vec<String>,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub summary: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cover: Option<String>,
    /// A catalog page about this entry (a series' issues, a book's formats).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub open: Option<String>,
    /// Files Monterrey reads, best first.
    #[serde(default)]
    pub formats: Vec<Format>,
    /// Labels of the files it doesn't read (Kindle, MOBI, audio).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub other_formats: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub related: Vec<Link>,
    /// OPDS page streaming (OPDS-PSE), for reading a comic without downloading it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pages: Option<Pages>,
    /// How much of it was read on the other server, in percent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub progress: Option<u8>,
    /// Kavita puts the book to go on with first, before its place in the list.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub resume: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Format {
    /// epub, pdf, cbz, cbr, cb7 or cbt.
    pub kind: String,
    pub href: String,
    pub label: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<u64>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Pages {
    pub href: String,
    pub count: u64,
    /// The last page read on that server, as it counts them.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_read: Option<u64>,
}

// ---- Catalogs -----------------------------------------------------------------------------------

pub(crate) struct Opds {
    secrets: Arc<dyn Secrets>,
    /// Passwords and addresses for this run only, when the keychain can't keep them.
    session: Mutex<HashMap<String, String>>,
    /// Addresses read from the keychain, so it's asked once.
    addresses: Mutex<HashMap<String, Url>>,
    /// How each catalog asked for a password last time.
    schemes: Mutex<HashMap<String, Arc<Mutex<Option<Scheme>>>>>,
    covers: Covers,
    /// Search templates read from OpenSearch descriptions, by description URL.
    templates: Mutex<HashMap<String, String>>,
    downloading: Mutex<HashSet<String>>,
    /// Streamed pages being fetched, by cache key.
    streaming: Mutex<HashMap<u64, Arc<Mutex<()>>>>,
    /// The sizes of the pages of the comics streamed in this run.
    sizes: Mutex<HashMap<String, stream::Sizes>>,
}

/// A catalog ready to be asked: its full address, the keys to hide, and its sign-in.
struct Source {
    catalog: SavedCatalog,
    address: Url,
    keys: Keys,
    auth: Option<Auth>,
}

impl Source {
    /// A link the page was given, with the catalog's key back in place.
    fn linked(&self, href: &str) -> Option<Url> {
        linked(&self.keys.show(href))
    }
}

#[derive(Debug, PartialEq)]
enum Failure {
    /// The catalog couldn't be reached.
    Offline,
    /// It wants a user name and password, or a token (or different ones).
    SignIn(Box<Ask>),
    Status(u16),
    TooLarge,
    Invalid(String),
}

impl Failure {
    fn response(&self, what: &str) -> Response {
        match self {
            Failure::Offline => {
                Response::error(503, &format!("Couldn't reach {what}. Check your connection and try again."))
            }
            // 403, not 401: a 401 from the app's own API means its session ended (web/src/api.ts).
            Failure::SignIn(ask) => {
                let message = match (ask.password, ask.token) {
                    (true, false) => format!("{what} needs a user name and password."),
                    (false, true) => format!("{what} needs a token."),
                    _ => format!("{what} needs you to sign in."),
                };
                Response { status: 403, ..Response::json(&json!({ "error": message, "signIn": ask })) }
            }
            Failure::Status(404 | 410) => Response::error(404, &format!("{what} doesn't have this page any more.")),
            Failure::Status(status) => {
                Response::error(502, &format!("{what} answered with an error ({status}). Try again later."))
            }
            Failure::TooLarge => Response::error(413, "This is larger than Monterrey downloads from a catalog."),
            Failure::Invalid(message) => Response::error(502, message),
        }
    }
}

impl Opds {
    pub(crate) fn new(secrets: Arc<dyn Secrets>) -> Self {
        Self {
            secrets,
            session: Mutex::default(),
            addresses: Mutex::default(),
            schemes: Mutex::default(),
            covers: Covers::new("opds-covers"),
            templates: Mutex::default(),
            downloading: Mutex::default(),
            streaming: Mutex::default(),
            sizes: Mutex::default(),
        }
    }

    fn key(id: &str) -> String {
        format!("opds:{id}")
    }

    fn address_key(id: &str) -> String {
        format!("opds-address:{id}")
    }

    fn secret(&self, key: &str) -> Option<String> {
        if let Some(p) = self.session.lock().ok().and_then(|s| s.get(key).cloned()) {
            return Some(p);
        }
        self.secrets.get(key)
    }

    /// Keeps a secret in the keychain, or for this run when it can't. Returns why.
    fn keep(&self, key: &str, secret: Option<&str>) -> Option<String> {
        let mut session = self.session.lock().unwrap_or_else(|e| e.into_inner());
        session.remove(key);
        let Some(secret) = secret else {
            self.secrets.delete(key);
            return None;
        };
        let error = self.secrets.set(key, secret).err()?;
        session.insert(key.to_string(), secret.to_string());
        Some(error)
    }

    /// Keeps the password or token, and returns a warning when it can't be kept for later.
    fn keep_password(&self, id: &str, password: Option<&str>) -> Option<String> {
        if let Ok(mut schemes) = self.schemes.lock() {
            schemes.remove(id);
        }
        let error = self.keep(&Self::key(id), password)?;
        Some(format!("The password couldn't be saved in the keychain, so it lasts until you quit. {error}"))
    }

    /// Puts the full address in `catalog`, or in the keychain when it has a key in it.
    fn keep_address(&self, catalog: &mut SavedCatalog, address: &Url) -> Option<String> {
        if let Ok(mut known) = self.addresses.lock() {
            known.remove(&catalog.id);
        }
        catalog.private = !Keys::of(address).is_empty();
        if !catalog.private {
            catalog.url = address.to_string();
            self.keep(&Self::address_key(&catalog.id), None);
            return None;
        }
        catalog.url = format!("{}/", address.origin().ascii_serialization());
        let error = self.keep(&Self::address_key(&catalog.id), Some(address.as_str()))?;
        Some(format!(
            "The catalog's address couldn't be saved in the keychain, so you'll enter it again after you quit. {error}"
        ))
    }

    fn address(&self, catalog: &SavedCatalog) -> Option<Url> {
        if !catalog.private {
            return Url::parse(&catalog.url).ok();
        }
        if let Some(url) = self.addresses.lock().ok()?.get(&catalog.id) {
            return Some(url.clone());
        }
        let url = Url::parse(&self.secret(&Self::address_key(&catalog.id))?).ok()?;
        self.addresses.lock().ok()?.insert(catalog.id.clone(), url.clone());
        Some(url)
    }

    /// Moves addresses with keys in them from the profile to the keychain, for catalogs
    /// added before B13.1. Returns whether any moved. Without a keychain they stay, and
    /// it tries again next time: forgetting them would lose the catalog.
    pub(crate) fn hide_addresses(&self, store: &Store) -> bool {
        let mut moved = Vec::new();
        for mut catalog in store.catalogs().into_iter().filter(|c| !c.private) {
            let Ok(address) = Url::parse(&catalog.url) else { continue };
            if Keys::of(&address).is_empty() {
                continue;
            }
            if self.keep_address(&mut catalog, &address).is_none() {
                moved.push(catalog);
            } else {
                self.keep(&Self::address_key(&catalog.id), None);
            }
        }
        if moved.is_empty() {
            return false;
        }
        let saved = store.forget_catalog_addresses(|list| {
            for catalog in list.iter_mut() {
                if let Some(new) = moved.iter().find(|m| m.id == catalog.id) {
                    *catalog = new.clone();
                }
            }
        });
        if saved.is_err() {
            return false;
        }
        for catalog in &moved {
            // Saved pages had the key in their links.
            let _ = fs::remove_dir_all(pages_dir(store).join(&catalog.id));
        }
        true
    }

    fn credentials(&self, catalog: &SavedCatalog) -> Option<Credentials> {
        match catalog.sign_in {
            SignIn::Password if catalog.user.is_empty() => None,
            SignIn::Password => Some(Credentials::Login {
                user: catalog.user.clone(),
                password: self.secret(&Self::key(&catalog.id)).unwrap_or_default(),
            }),
            SignIn::Token => self.secret(&Self::key(&catalog.id)).map(Credentials::Token),
            SignIn::Oauth => self.grant(catalog).map(|g| Credentials::Token(g.access)),
        }
    }

    fn grant(&self, catalog: &SavedCatalog) -> Option<Grant> {
        serde_json::from_str(&self.secret(&Self::key(&catalog.id))?).ok()
    }

    fn catalog(store: &Store, id: &str) -> Result<SavedCatalog, Response> {
        store
            .catalogs()
            .into_iter()
            .find(|c| c.id == id)
            .ok_or_else(|| Response::error(404, "That catalog isn't in your list.").no_store())
    }

    fn source(&self, store: &Store, id: &str) -> Result<Source, Response> {
        let catalog = Self::catalog(store, id)?;
        let Some(address) = self.address(&catalog) else {
            let message = format!("{}'s address isn't in your computer's keychain. Enter it again.", catalog.name);
            let body = json!({ "error": message, "address": true });
            return Err(Response { status: 403, ..Response::json(&body) }.no_store());
        };
        Ok(self.ready(catalog, address))
    }

    fn ready(&self, catalog: SavedCatalog, address: Url) -> Source {
        let scheme =
            self.schemes.lock().map(|mut s| s.entry(catalog.id.clone()).or_default().clone()).unwrap_or_default();
        let auth = self.credentials(&catalog).map(|credentials| Auth { origin: address.origin(), credentials, scheme });
        Source { keys: Keys::of(&address), address, auth, catalog }
    }

    /// Runs `ask`, and once more with a new token when an OAuth one has run out.
    fn asking<T>(&self, source: &mut Source, mut ask: impl FnMut(&Source) -> Result<T, Failure>) -> Result<T, Failure> {
        let result = ask(source);
        if source.catalog.sign_in != SignIn::Oauth || !matches!(result, Err(Failure::SignIn(_))) {
            return result;
        }
        let Some(old) = self.grant(&source.catalog) else { return result };
        let (Some(token), Some(url)) = (&old.refresh, &old.refresh_url) else { return result };
        let Ok(mut new) = exchange(url, &[("grant_type", "refresh_token"), ("refresh_token", token)]) else {
            return result;
        };
        new.refresh = new.refresh.or(old.refresh);
        new.refresh_url = old.refresh_url;
        self.keep(&Self::key(&source.catalog.id), serde_json::to_string(&new).ok().as_deref());
        if let Some(auth) = &mut source.auth {
            auth.credentials = Credentials::Token(new.access);
        }
        ask(source)
    }

    /// The reader's catalogs, and some to add: `server` is the one they're signed in to.
    pub(crate) fn listing(&self, store: &Store, server: Option<&Account>) -> Response {
        let catalogs = store.catalogs();
        let added: HashSet<&str> = catalogs.iter().map(|c| c.url.as_str()).collect();
        let held: HashSet<String> = self.session.lock().map(|s| s.keys().cloned().collect()).unwrap_or_default();
        // The older version: it streams comics and says where you are in them.
        let own = server.map(|a| (a, format!("{}/opds", a.url.trim_end_matches('/')))).filter(|(_, url)| {
            !catalogs.iter().any(|c| c.url.starts_with(url.as_str())) && catalog_address(url).is_ok()
        });
        let own = own.map(|(a, url)| json!({
            "name": a.name,
            "url": format!("{url}/v1/"),
            "about": "The server you’re signed in to. Its catalog shows its books and comics beside your other catalogs. \
                      Enter your password there, or a catalog token.",
            "user": "User name",
            "login": a.username,
        }));
        Response::json(&json!({
            "catalogs": catalogs.iter().map(|c| json!({
                "id": c.id,
                "name": c.name,
                "user": c.user,
                "token": c.sign_in == SignIn::Token,
                "address": label(&c.url),
                // The keychain couldn't keep these: they're asked for again after a restart.
                "passwordUntilQuit": held.contains(&Self::key(&c.id)),
                "addressUntilQuit": held.contains(&Self::address_key(&c.id)),
            })).collect::<Vec<_>>(),
            "suggestions": own.into_iter().chain(SUGGESTIONS.iter().filter(|s| !added.contains(s.url)).map(|s| json!({
                "name": s.name,
                "url": s.url,
                "about": s.about,
                "user": s.user,
            }))).collect::<Vec<_>>(),
        }))
        .no_store()
    }

    /// Loads `url` with what the reader typed, swapping a password for a token when the
    /// catalog works that way. Returns what the keychain should hold.
    fn connect(
        &self,
        url: &Url,
        origin: url::Origin,
        typed: Option<Credentials>,
    ) -> Result<(Feed, SignIn, Option<String>), Failure> {
        let auth =
            |credentials: Credentials| Auth { origin: origin.clone(), credentials, scheme: Arc::new(Mutex::new(None)) };
        let Some(typed) = typed else { return Ok((load_feed(url, None)?, SignIn::Password, None)) };
        let refused = match load_feed(url, Some(&auth(typed.clone()))) {
            Ok(feed) => {
                return Ok(match typed {
                    Credentials::Login { password, .. } => (feed, SignIn::Password, Some(password)),
                    Credentials::Token(token) => (feed, SignIn::Token, Some(token)),
                });
            }
            Err(failure) => failure,
        };
        let (Failure::SignIn(ask), Credentials::Login { user, password }) = (&refused, &typed) else {
            return Err(refused);
        };
        let Some(oauth) = ask.oauth.as_ref().filter(|_| !ask.basic) else { return Err(refused) };
        let form = [("grant_type", "password"), ("username", user), ("password", password)];
        let mut grant = match exchange(&oauth.authenticate, &form) {
            Ok(grant) => grant,
            Err(Failure::Status(400 | 401 | 403)) => return Err(refused),
            Err(failure) => return Err(failure),
        };
        grant.refresh_url = oauth.refresh.clone().or_else(|| Some(oauth.authenticate.clone()));
        let feed = load_feed(url, Some(&auth(Credentials::Token(grant.access.clone()))))?;
        Ok((feed, SignIn::Oauth, serde_json::to_string(&grant).ok()))
    }

    /// Adds a catalog: `{url, name?, user?, password?, token?}`. Its first page is
    /// loaded to check the address, and becomes the offline copy.
    pub(crate) fn add(&self, store: &Store, body: Value) -> Response {
        let text = |key: &str| body.get(key).and_then(Value::as_str).unwrap_or_default().trim().to_string();
        let url = match catalog_address(&text("url")) {
            Ok(url) => url,
            Err(message) => return Response::error(400, &message).no_store(),
        };
        if text("name").chars().count() > 120 {
            return Response::error(400, "Use a shorter name.").no_store();
        }
        let typed = match typed(&body) {
            Ok(typed) => typed,
            Err(message) => return Response::error(400, message).no_store(),
        };
        let existing = store.catalogs();
        if let Some(c) = existing.iter().find(|c| self.address(c).as_ref() == Some(&url)) {
            return Response::error(409, &format!("{} is already in your catalogs.", c.name)).no_store();
        }
        if existing.len() >= MAX_CATALOGS {
            return Response::error(400, "Remove a catalog before adding another.").no_store();
        }
        let suggestion = SUGGESTIONS.iter().find(|s| s.url == url.as_str());
        let mut catalog = SavedCatalog {
            id: new_id(url.as_str()),
            name: text("name"),
            user: user_of(&typed),
            search: suggestion.map(|s| s.search.to_string()).unwrap_or_default(),
            added_at: now_ms(),
            ..SavedCatalog::default()
        };
        let what = if catalog.name.is_empty() { "The catalog".to_string() } else { catalog.name.clone() };
        // catalog_address allows plain http only on the local network.
        let (mut feed, sign_in, secret) = match self.connect(&url, url.origin(), typed) {
            Ok(connected) => connected,
            Err(failure) => return failure.response(&what).no_store(),
        };
        Keys::of(&url).hide_feed(&mut feed);
        catalog.sign_in = sign_in;
        if catalog.name.is_empty() {
            catalog.name = if feed.title.is_empty() { label(url.as_str()) } else { feed.title.clone() };
            catalog.name = catalog.name.chars().take(120).collect();
        }
        let address_warning = self.keep_address(&mut catalog, &url);
        let warning = secret.and_then(|secret| self.keep_password(&catalog.id, Some(&secret))).or(address_warning);
        if let Err(error) = store.update_catalogs(|list| list.push(catalog.clone())) {
            self.forget(&catalog.id);
            return Response::error(500, &error).no_store();
        }
        save_page(store, &catalog.id, &feed);
        Response::json(&json!({ "id": catalog.id, "name": catalog.name, "warning": warning })).no_store()
    }

    /// Takes a catalog's password and address out of the keychain.
    fn forget(&self, id: &str) {
        self.keep_password(id, None);
        self.keep(&Self::address_key(id), None);
        if let Ok(mut known) = self.addresses.lock() {
            known.remove(id);
        }
    }

    pub(crate) fn remove(&self, store: &Store, id: &str, server: Option<&Account>) -> Response {
        let catalog = match Self::catalog(store, id) {
            Ok(catalog) => catalog,
            Err(response) => return response,
        };
        if let Err(error) = store.update_catalogs(|list| list.retain(|c| c.id != id)) {
            return Response::error(500, &error).no_store();
        }
        let _ = store.update_streams(|list| list.retain(|s| s.catalog != id));
        let _ = store.forget_origins(id);
        self.forget(&catalog.id);
        let _ = fs::remove_dir_all(pages_dir(store).join(&catalog.id));
        self.listing(store, server)
    }

    fn update(&self, store: &Store, new: &SavedCatalog) -> Result<(), Response> {
        store
            .update_catalogs(|list| {
                if let Some(c) = list.iter_mut().find(|c| c.id == new.id) {
                    *c = new.clone();
                }
            })
            .map_err(|error| Response::error(500, &error).no_store())
    }

    /// Changes the sign-in: `{user, password}` or `{token}`, checked against `url` (the
    /// page that asked) or the first page. A refused one leaves the old one in place.
    pub(crate) fn sign_in(&self, store: &Store, id: &str, body: Value) -> Response {
        let source = match self.source(store, id) {
            Ok(source) => source,
            Err(response) => return response,
        };
        let typed = match typed(&body) {
            Ok(typed) => typed,
            Err(message) => return Response::error(400, message).no_store(),
        };
        let mut catalog = source.catalog.clone();
        catalog.user = user_of(&typed);
        // A download that asked isn't a feed, so the page it's on is what's checked.
        let page = body.get("url").and_then(Value::as_str).filter(|u| !u.is_empty()).and_then(|u| source.linked(u));
        let page = page.unwrap_or_else(|| source.address.clone());
        let secret = match self.connect(&page, source.address.origin(), typed) {
            Ok((_, sign_in, secret)) => {
                catalog.sign_in = sign_in;
                secret
            }
            Err(failure) => return failure.response(&catalog.name).no_store(),
        };
        if let Err(response) = self.update(store, &catalog) {
            return response;
        }
        let warning = self.keep_password(id, secret.as_deref());
        Response::json(&json!({ "id": catalog.id, "warning": warning })).no_store()
    }

    /// Changes a catalog's address: `{url}`. Its name, sign-in and downloads stay.
    pub(crate) fn move_to(&self, store: &Store, id: &str, body: Value) -> Response {
        let mut catalog = match Self::catalog(store, id) {
            Ok(catalog) => catalog,
            Err(response) => return response,
        };
        let url = match catalog_address(body.get("url").and_then(Value::as_str).unwrap_or_default()) {
            Ok(url) => url,
            Err(message) => return Response::error(400, &message).no_store(),
        };
        if let Some(c) = store.catalogs().iter().find(|c| c.id != id && self.address(c).as_ref() == Some(&url)) {
            return Response::error(409, &format!("{} already has this address.", c.name)).no_store();
        }
        let old = Url::parse(&catalog.url).ok();
        let same_origin = old.as_ref().is_some_and(|old| old.origin() == url.origin());
        if !same_origin {
            // The password was for the old address, so it isn't sent to the new one.
            catalog.user = String::new();
            catalog.sign_in = SignIn::Password;
        }
        let mut source = self.ready(catalog.clone(), url.clone());
        match self.asking(&mut source, |s| load_feed(&url, s.auth.as_ref())) {
            // It may have to be signed in to again, which its page asks for.
            Ok(_) | Err(Failure::SignIn(_)) => {}
            Err(failure) => return failure.response("The catalog").no_store(),
        }
        let before = self.address(&catalog);
        let warning = self.keep_address(&mut catalog, &url);
        if let Err(response) = self.update(store, &catalog) {
            if let Some(before) = before {
                self.keep_address(&mut catalog, &before);
            }
            return response;
        }
        if !same_origin {
            self.keep_password(id, None);
        }
        let shape = |url: &Url| Keys::of(url).hide(url.as_str());
        if before.is_none_or(|before| shape(&before) != shape(&url)) {
            let _ = fs::remove_dir_all(pages_dir(store).join(id));
        }
        Response::json(&json!({ "id": catalog.id, "warning": warning })).no_store()
    }

    /// One page of a catalog: its first page, or `url` from one of its links.
    pub(crate) fn page(&self, store: &Store, id: &str, url: Option<&str>) -> Response {
        let mut source = match self.source(store, id) {
            Ok(source) => source,
            Err(response) => return response,
        };
        let target = match url.filter(|u| !u.is_empty()) {
            None => Some(source.address.clone()),
            Some(u) => source.linked(u),
        };
        let Some(target) = target else {
            return Response::error(400, "That link isn't a web address.").no_store();
        };
        self.show(store, &mut source, &target)
    }

    fn show(&self, store: &Store, source: &mut Source, target: &Url) -> Response {
        let loaded = self.asking(source, |s| load_feed(target, s.auth.as_ref()));
        let catalog = &source.catalog;
        match loaded {
            Ok(mut feed) => {
                source.keys.hide_feed(&mut feed);
                if feed.search.is_none() && !catalog.search.is_empty() {
                    feed.search = Some(catalog.search.clone());
                }
                save_page(store, &catalog.id, &feed);
                page_response(source, &feed, None)
            }
            Err(Failure::Offline) => match saved_page(store, &catalog.id, &source.keys.hide(target.as_str())) {
                Some((feed, saved_at)) => page_response(source, &feed, Some(saved_at)),
                None => Failure::Offline.response(&catalog.name).no_store(),
            },
            Err(failure) => failure.response(&catalog.name).no_store(),
        }
    }

    /// Searches a catalog for `q`, with the search link of the page it's on.
    pub(crate) fn search(&self, store: &Store, id: &str, q: &str, link: Option<&str>) -> Response {
        let mut source = match self.source(store, id) {
            Ok(source) => source,
            Err(response) => return response,
        };
        let q = q.trim();
        if q.is_empty() || q.chars().count() > 200 {
            return Response::error(400, "Search for something with 200 characters or fewer.").no_store();
        }
        let own = source.catalog.search.clone();
        let name = source.catalog.name.clone();
        let link = link.filter(|l| !l.is_empty()).map(str::to_string).or_else(|| {
            (!own.is_empty()).then(|| own.clone()).or_else(|| {
                saved_page(store, id, &source.keys.hide(source.address.as_str())).and_then(|(feed, _)| feed.search)
            })
        });
        let Some(link) = link.map(|link| source.keys.show(&link)) else {
            return Response::error(400, &format!("{name} doesn't offer search.")).no_store();
        };
        let template = if link.contains('{') || link.contains("%7B") {
            Ok(link.clone())
        } else {
            self.asking(&mut source, |s| self.description(&link, s.auth.as_ref()))
        };
        let template = match template {
            Ok(t) => t,
            // The catalog's own template, when the description is missing or broken.
            Err(_) if !own.is_empty() && own != link => own,
            Err(failure) => return failure.response(&name).no_store(),
        };
        let Some(target) = fill(&template, q).as_deref().and_then(linked) else {
            return Response::error(502, &format!("{name} has a search link Monterrey can't use.")).no_store();
        };
        self.show(store, &mut source, &target)
    }

    /// The Atom search template in an OpenSearch description.
    fn description(&self, href: &str, auth: Option<&Auth>) -> Result<String, Failure> {
        if let Some(t) = self.templates.lock().ok().and_then(|m| m.get(href).cloned()) {
            return Ok(t);
        }
        let url = linked(href).ok_or(Failure::Invalid("The search link isn't a web address.".into()))?;
        let mut bytes = Vec::new();
        let fetched =
            fetch(&url, auth, "application/opensearchdescription+xml, application/xml;q=0.9", FEED_LIMIT, &mut bytes)?;
        let template = opensearch_template(&String::from_utf8_lossy(&bytes))
            .and_then(|t| resolve(&fetched.url, &t))
            .ok_or(Failure::Invalid("This catalog's search description can't be read.".into()))?;
        if let Ok(mut m) = self.templates.lock() {
            if m.len() > 100 {
                m.clear();
            }
            m.insert(href.to_string(), template.clone());
        }
        Ok(template)
    }

    pub(crate) fn cover(&self, store: &Store, id: &str, url: &str) -> Response {
        let Ok(mut source) = self.source(store, id) else {
            return Response::error(404, "Cover not found.").no_store();
        };
        let Some(target) = source.linked(url) else {
            return Response::error(404, "Cover not found.").no_store();
        };
        // Without its key, so covers are kept when the key changes.
        let name = if source.keys.is_empty() { target.to_string() } else { format!("{id}\n{url}") };
        let key = u64::from_be_bytes(Sha256::digest(name)[..8].try_into().unwrap_or_default());
        self.covers.get(&store.cache, key, || {
            let mut bytes = Vec::new();
            let fetched = self.asking(&mut source, |s| {
                bytes.clear();
                fetch(&target, s.auth.as_ref(), "image/avif;q=0, image/*", IMAGE_LIMIT, &mut bytes)
            });
            cover(fetched, &bytes)
        })
    }

    /// Downloads a book into the library: `{href, kind, title}`. Returns its id.
    pub(crate) fn read(&self, store: &Store, id: &str, body: Value) -> Response {
        let mut source = match self.source(store, id) {
            Ok(source) => source,
            Err(response) => return response,
        };
        let text = |key: &str| body.get(key).and_then(Value::as_str).unwrap_or_default().trim().to_string();
        let (href, kind, title) = (text("href"), text("kind"), text("title"));
        let Some(url) = source.linked(&href) else {
            return Response::error(400, "That download link isn't a web address.").no_store();
        };
        if !KINDS.contains(&kind.as_str()) {
            return Response::error(400, "Monterrey reads EPUB, PDF and comic archives (CBZ, CBR, CB7, CBT).")
                .no_store();
        }
        match self.acquire(store, &mut source, &url, &kind, &title) {
            Ok(book) => {
                // A book without one still opens; it only can't tell Kavita where you are.
                let _ = store.set_origin(&book, Origin { catalog: id.into(), href });
                Response::json(&json!({ "id": book })).no_store()
            }
            Err(response) => response.no_store(),
        }
    }

    fn acquire(
        &self,
        store: &Store,
        source: &mut Source,
        url: &Url,
        kind: &str,
        title: &str,
    ) -> Result<String, Response> {
        let catalog = source.catalog.clone();
        let error = |status: u16, message: String| Response::error(status, &message);
        let folder_for = |url: &str| hex(&Sha256::digest(format!("{}\n{url}", catalog.id))[..10]);
        // Named without the catalog's key, so a new key finds the same book. Before
        // B13.1 the key was part of the name.
        let mut key = folder_for(&source.keys.hide(url.as_str()));
        let earlier = folder_for(url.as_str());
        if !books_dir(store).join(&key).is_dir() && books_dir(store).join(&earlier).is_dir() {
            key = earlier;
        }
        let folder = books_dir(store).join(&key);
        {
            let mut active = self.downloading.lock().unwrap_or_else(|e| e.into_inner());
            if active.contains(&key) {
                return Err(Response::error(409, "This book is already downloading. Try again in a moment."));
            }
            if active.len() >= 3 {
                return Err(Response::error(429, "Several books are downloading. Try again when one finishes."));
            }
            active.insert(key.clone());
        }
        let _transfer = Transfer { active: &self.downloading, key: key.clone() };

        // Downloaded before: open that copy.
        if let Some(existing) = book_file(&folder, kind) {
            match register(store, &existing) {
                Ok(id) => return Ok(id),
                Err(_) => {
                    let _ = fs::remove_file(&existing);
                }
            }
        }
        fs::create_dir_all(&folder).map_err(|e| error(507, disk_message(&e)))?;
        let mut temp = tempfile::Builder::new()
            .prefix(".download-")
            .tempfile_in(&folder)
            .map_err(|e| error(507, disk_message(&e)))?;
        let downloaded = self.asking(source, |s| {
            let file = temp.as_file_mut();
            file.set_len(0).and_then(|()| file.rewind()).map_err(|e| Failure::Invalid(disk_message(&e)))?;
            let mut out = io::BufWriter::new(file);
            let fetched = fetch(url, s.auth.as_ref(), "*/*", BOOK_LIMIT, &mut out)?;
            out.flush().map_err(|e| Failure::Invalid(disk_message(&e)))?;
            Ok(fetched.filename)
        });
        let served = match downloaded {
            Ok(name) => name,
            Err(failure) => return Err(failure.response(&catalog.name)),
        };
        if !looks_like(temp.path(), kind) {
            return Err(error(502, format!("{} didn't send a readable {} file.", catalog.name, kind.to_uppercase())));
        }
        temp.as_file().sync_all().map_err(|e| error(507, disk_message(&e)))?;
        let name = file_name(served.as_deref(), title, kind);
        let path = folder.join(name);
        temp.persist(&path).map_err(|e| error(507, disk_message(&e.error)))?;
        register(store, &path).inspect_err(|_| {
            let _ = fs::remove_file(&path);
        })
    }
}

struct Transfer<'a> {
    active: &'a Mutex<HashSet<String>>,
    key: String,
}

impl Drop for Transfer<'_> {
    fn drop(&mut self) {
        self.active.lock().unwrap_or_else(|e| e.into_inner()).remove(&self.key);
    }
}

/// `feed` has its keys hidden, as the page and the saved copy get it.
fn page_response(source: &Source, feed: &Feed, saved_at: Option<i64>) -> Response {
    let catalog = &source.catalog;
    let mut value = serde_json::to_value(feed).unwrap_or_default();
    value["catalog"] = json!({ "id": catalog.id, "name": catalog.name, "user": catalog.user });
    value["home"] = json!(feed.url == source.keys.hide(source.address.as_str()));
    if let Some(at) = saved_at {
        value["offline"] = json!(true);
        value["savedAt"] = json!(at);
    }
    Response::json(&value).no_store()
}

fn register(store: &Store, path: &Path) -> Result<String, Response> {
    let id = store.add_file(path, None).map_err(|message| Response::error(422, &message))?;
    store.set_hidden(&id, false).map_err(|message| Response::error(507, &message))?;
    store
        .book(&id)
        .map(|book| book.presented().id)
        .ok_or_else(|| Response::error(500, "The book was saved, but Monterrey couldn't open its library record."))
}

fn disk_message(error: &io::Error) -> String {
    format!("Couldn't save this book on this computer. {error}")
}

fn books_dir(store: &Store) -> PathBuf {
    // Downloaded books are kept, not derived files the cache may evict.
    store.data_dir().join("catalogs").join("books")
}

fn pages_dir(store: &Store) -> PathBuf {
    store.cache_dir().join("opds-pages")
}

const KINDS: &[&str] = &["epub", "pdf", "cbz", "cbr", "cb7", "cbt"];

/// The book already downloaded into `folder`, if any.
fn book_file(folder: &Path, kind: &str) -> Option<PathBuf> {
    fs::read_dir(folder).ok()?.flatten().map(|e| e.path()).find(|p| {
        p.extension().is_some_and(|e| e.eq_ignore_ascii_case(kind))
            && !p.file_name().is_some_and(|n| n.to_string_lossy().starts_with('.'))
            && p.symlink_metadata().is_ok_and(|m| m.is_file())
    })
}

/// A quick check of the file's signature before it goes into the library.
fn looks_like(path: &Path, kind: &str) -> bool {
    let mut head = [0u8; 8];
    let n = File::open(path).and_then(|mut f| f.read(&mut head)).unwrap_or(0);
    let head = &head[..n];
    match kind {
        "epub" => head.starts_with(b"PK") && Epub::open(path).is_ok(),
        "cbz" => head.starts_with(b"PK"),
        "pdf" => head.starts_with(b"%PDF"),
        "cbr" => head.starts_with(b"Rar!"),
        "cb7" => head.starts_with(b"7z\xbc\xaf\x27\x1c"),
        "cbt" => n > 0,
        _ => false,
    }
}

/// The server's file name when it sent one, else the title; always with the
/// extension Monterrey reads it by. Comic names carry the series and issue.
fn file_name(served: Option<&str>, title: &str, kind: &str) -> String {
    let base = served
        .map(|n| match n.rsplit_once('.') {
            Some((stem, _)) if !stem.is_empty() => stem.to_string(),
            _ => n.to_string(),
        })
        .filter(|n| !n.trim().is_empty())
        .unwrap_or_else(|| title.to_string());
    let mut clean: String = base
        .chars()
        .map(|c| if c.is_control() || "/\\:*?\"<>|".contains(c) { ' ' } else { c })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    clean = clean.trim_start_matches('.').chars().take(120).collect::<String>().trim().to_string();
    if clean.is_empty() {
        clean = "Book".into();
    }
    format!("{clean}.{kind}")
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn new_id(url: &str) -> String {
    hex(&Sha256::digest(format!("{url}\n{}", now_ms()))[..6])
}

/// "books.example.org" or "192.168.1.10:5000", for the list.
fn label(url: &str) -> String {
    Url::parse(url)
        .ok()
        .and_then(|u| u.host_str().map(|h| u.port().map_or(h.to_string(), |p| format!("{h}:{p}"))))
        .unwrap_or_else(|| url.to_string())
}

/// Checks a typed catalog address. Plain HTTP is allowed only on the local
/// network, as for a Monterrey server. Without a scheme, local hosts get http.
pub(crate) fn catalog_address(input: &str) -> Result<Url, String> {
    const HELP: &str = "Enter the catalog's address, such as https://example.org/opds.";
    let value = input.trim();
    if value.is_empty() || value.len() > 2000 || value.contains(char::is_whitespace) {
        return Err(HELP.into());
    }
    let explicit = value.contains("://");
    let parsed = if explicit { Url::parse(value) } else { Url::parse(&format!("https://{value}")) };
    let mut url = parsed.map_err(|_| HELP.to_string())?;
    if !matches!(url.scheme(), "http" | "https") || url.host_str().is_none() {
        return Err(HELP.into());
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err("Enter the user name and password in their own fields, not in the address.".into());
    }
    let local = url.host_str().is_some_and(local_host);
    if url.scheme() == "http" && !local {
        return Err("Use an https address for catalogs outside your local network.".into());
    }
    if !explicit && local {
        let _ = url.set_scheme("http");
    }
    url.set_fragment(None);
    Ok(url)
}

/// A link from a feed, as an http(s) address.
fn linked(href: &str) -> Option<Url> {
    let url = Url::parse(href).ok()?;
    (matches!(url.scheme(), "http" | "https") && url.host_str().is_some()).then_some(url)
}

fn resolve(base: &Url, href: &str) -> Option<String> {
    let href = href.trim();
    if href.is_empty() || href.starts_with("data:") {
        return None;
    }
    let url = base.join(href).ok()?;
    matches!(url.scheme(), "http" | "https").then(|| url.to_string())
}

/// Fills a search template: OpenSearch `{searchTerms}` or an OPDS 2 `{?query}`.
fn fill(template: &str, q: &str) -> Option<String> {
    let encoded: String = url::form_urlencoded::byte_serialize(q.as_bytes()).collect::<String>().replace('+', "%20");
    let mut out = template.replace("%7B", "{").replace("%7D", "}").replace("%7b", "{").replace("%7d", "}");
    let mut filled = false;
    for name in ["searchTerms", "query"] {
        if out.contains(&format!("{{{name}}}")) {
            out = out.replace(&format!("{{{name}}}"), &encoded);
            filled = true;
        }
    }
    // RFC 6570 form-style query expansion: {?query} or {?query,page}.
    while let Some(start) = out.find("{?") {
        let end = start + out[start..].find('}')?;
        let names: Vec<&str> = out[start + 2..end].split(',').map(str::trim).collect();
        let pairs: Vec<String> = names
            .iter()
            .filter(|n| matches!(**n, "query" | "q" | "searchTerms" | "title"))
            .map(|n| format!("{n}={encoded}"))
            .collect();
        filled |= !pairs.is_empty();
        let sep = if out[..start].contains('?') { "&" } else { "?" };
        let expansion = if pairs.is_empty() { String::new() } else { format!("{sep}{}", pairs.join("&")) };
        out.replace_range(start..=end, &expansion);
    }
    // Optional OpenSearch parameters ({startPage?}, {language?}) are left empty;
    // the common required ones get their first values.
    while let Some(start) = out.find('{') {
        let end = start + out[start..].find('}')?;
        let name = out[start + 1..end].trim_end_matches('?').to_string();
        let value = match name.as_str() {
            "startPage" | "startIndex" if !out[start + 1..end].ends_with('?') => "1",
            "count" if !out[start + 1..end].ends_with('?') => "25",
            _ => "",
        };
        out.replace_range(start..=end, value);
    }
    filled.then_some(out)
}

// ---- Fetching -----------------------------------------------------------------------------------

struct Fetched {
    url: Url,
    mime: String,
    filename: Option<String>,
}

fn agent(long: bool) -> &'static Agent {
    static FEEDS: OnceLock<Agent> = OnceLock::new();
    static FILES: OnceLock<Agent> = OnceLock::new();
    let build = |long: bool| -> Agent {
        let config = Agent::config_builder()
            .max_redirects(0)
            .http_status_as_error(false)
            .timeout_connect(Some(Duration::from_secs(10)))
            .user_agent(concat!("MonterreyDesktop/", env!("CARGO_PKG_VERSION")));
        let config = if long {
            config
                .timeout_recv_response(Some(Duration::from_secs(60)))
                .timeout_recv_body(Some(Duration::from_secs(30 * 60)))
        } else {
            config.timeout_global(Some(Duration::from_secs(45)))
        };
        config.build().into()
    };
    if long { FILES.get_or_init(|| build(true)) } else { FEEDS.get_or_init(|| build(false)) }
}

/// GETs `url` into `out`, following up to five redirects. The password goes
/// only to the catalog's own origin, and never over a downgrade to http.
fn fetch(url: &Url, auth: Option<&Auth>, accept: &str, limit: u64, out: &mut dyn Write) -> Result<Fetched, Failure> {
    let mut current = url.clone();
    let mut redirects = 0;
    // Whether the catalog has asked for a sign-in during this request.
    let mut asked = false;
    let mut signed = false;
    // What the first refusal said. The one after a wrong password may say less.
    let mut described: Option<Ask> = None;
    loop {
        let mut request = agent(limit > FEED_LIMIT).get(current.as_str()).header("Accept", accept);
        let auth = auth.filter(|a| a.origin == current.origin());
        if let Some(header) = auth.and_then(|a| a.header(&current)) {
            request = request.header("Authorization", &header);
        }
        let mut response = request.call().map_err(|_| Failure::Offline)?;
        let status = response.status().as_u16();
        let header = |name: &str| response.headers().get(name).and_then(|v| v.to_str().ok()).map(str::to_string);
        if matches!(status, 301 | 302 | 303 | 307 | 308) {
            redirects += 1;
            if redirects > MAX_REDIRECTS {
                return Err(Failure::Invalid("The catalog redirected too many times.".into()));
            }
            let next = header("location").and_then(|l| current.join(&l).ok()).ok_or(Failure::Status(status))?;
            let downgrade = current.scheme() == "https" && next.scheme() == "http";
            if !matches!(next.scheme(), "http" | "https") || (downgrade && !next.host_str().is_some_and(local_host)) {
                return Err(Failure::Invalid("The catalog sent Monterrey to an address it won't follow.".into()));
            }
            current = next;
            asked = false;
            continue;
        }
        if status == 401 || status == 403 {
            let mut challenges: Vec<Challenge> = response
                .headers()
                .get_all("www-authenticate")
                .iter()
                .filter_map(|v| v.to_str().ok())
                .flat_map(auth::challenges)
                .collect();
            let is_document = |mime: Option<String>| mime.is_some_and(|m| m.starts_with(auth::DOCUMENT));
            let linked = response
                .headers()
                .get_all("link")
                .iter()
                .filter_map(|v| v.to_str().ok())
                .find_map(|v| auth::document_link(v, &current));
            let mut document = Vec::new();
            let mut document_url = current.clone();
            if is_document(header("content-type")) {
                let _ = response.body_mut().as_reader().take(64 << 10).read_to_end(&mut document);
            } else if let Some(link) = linked.as_deref().and_then(linked_address)
                && let Ok(mut answer) = agent(false).get(link.as_str()).header("Accept", auth::DOCUMENT).call()
                && answer.status().is_success()
            {
                let _ = answer.body_mut().as_reader().take(64 << 10).read_to_end(&mut document);
                document_url = link;
            }
            let ask = Ask::new(&challenges, (!document.is_empty()).then_some((document.as_slice(), &document_url)));
            // Some catalogs offer Basic only in their document.
            if challenges.is_empty() && ask.basic {
                challenges.push(Challenge::named("basic"));
            }
            if status == 401 && auth.is_some_and(|a| a.answer(&challenges, asked)) {
                asked = true;
                described = Some(ask);
                continue;
            }
            let ask = described.filter(|first| ask.title.is_empty() && !first.title.is_empty()).unwrap_or(ask);
            return Err(Failure::SignIn(Box::new(ask)));
        }
        if !(200..300).contains(&status) {
            return Err(Failure::Status(status));
        }
        // A page anyone can see may have more on it for someone signed in.
        if let Some(auth) = auth.filter(|a| !a.known() && !signed) {
            signed = true;
            auth.set(Scheme::Basic);
            continue;
        }
        if header("content-length").and_then(|n| n.parse::<u64>().ok()).is_some_and(|n| n > limit) {
            return Err(Failure::TooLarge);
        }
        let mime = header("content-type").unwrap_or_default().to_ascii_lowercase();
        let filename = header("content-disposition").as_deref().and_then(disposition_filename);
        let mut body = response.body_mut().as_reader();
        let mut buf = vec![0; 64 * 1024];
        let mut size = 0u64;
        loop {
            let n = match body.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(_) => return Err(Failure::Offline),
            };
            size += n as u64;
            if size > limit {
                return Err(Failure::TooLarge);
            }
            out.write_all(&buf[..n]).map_err(|e| Failure::Invalid(disk_message(&e)))?;
        }
        return Ok(Fetched { url: current, mime, filename });
    }
}

/// An address a catalog's sign-in points to: https, or http on the local network.
fn linked_address(href: &str) -> Option<Url> {
    linked(href).filter(|u| u.scheme() == "https" || u.host_str().is_some_and(local_host))
}

/// Gets an OAuth token (RFC 6749). The form holds a password or a refresh token.
fn exchange(address: &str, form: &[(&str, &str)]) -> Result<Grant, Failure> {
    let unusable = || Failure::Invalid("The catalog's sign-in didn't answer in a way Monterrey can use.".into());
    let url = linked_address(address).ok_or_else(unusable)?;
    let mut request = agent(false).post(url.as_str()).header("Accept", "application/json");
    // RFC 6749 names a client; OPDS gives every reading app the same one.
    request = request.header("Content-Type", "application/x-www-form-urlencoded");
    let body = url::form_urlencoded::Serializer::new(String::new())
        .extend_pairs(form)
        .append_pair("client_id", "http://opds-spec.org/auth/client")
        .finish();
    let mut response = request.send(body.as_bytes()).map_err(|_| Failure::Offline)?;
    if !response.status().is_success() {
        return Err(Failure::Status(response.status().as_u16()));
    }
    let mut bytes = Vec::new();
    response.body_mut().as_reader().take(64 << 10).read_to_end(&mut bytes).map_err(|_| Failure::Offline)?;
    let value: Value = serde_json::from_slice(&bytes).map_err(|_| unusable())?;
    let access = value["access_token"].as_str().filter(|t| !t.is_empty()).ok_or_else(unusable)?;
    Ok(Grant { access: access.into(), refresh: value["refresh_token"].as_str().map(str::to_string), refresh_url: None })
}

/// The sign-in the reader typed: `{token}`, or `{user, password}`, or nothing.
fn typed(body: &Value) -> Result<Option<Credentials>, &'static str> {
    let text = |key: &str| body.get(key).and_then(Value::as_str).unwrap_or_default();
    let token = text("token").trim();
    if token.len() > 8000 || token.chars().any(|c| c.is_control() || c.is_whitespace() || !c.is_ascii()) {
        return Err("Check the token. It can't have spaces in it.");
    }
    if !token.is_empty() {
        return Ok(Some(Credentials::Token(token.into())));
    }
    let user = text("user").trim();
    if user.chars().count() > 200 {
        return Err("Use a shorter user name.");
    }
    if user.contains(char::is_control) || text("password").contains(['\r', '\n', '\0']) {
        return Err("Check the user name and password.");
    }
    Ok((!user.is_empty()).then(|| Credentials::Login { user: user.into(), password: text("password").into() }))
}

fn user_of(credentials: &Option<Credentials>) -> String {
    match credentials {
        Some(Credentials::Login { user, .. }) => user.clone(),
        _ => String::new(),
    }
}

fn load_feed(url: &Url, auth: Option<&Auth>) -> Result<Feed, Failure> {
    let mut bytes = Vec::new();
    let fetched = fetch(url, auth, ACCEPT_FEED, FEED_LIMIT, &mut bytes).map_err(|failure| match failure {
        Failure::SignIn(mut ask) => {
            ask.logo = ask.logo_url.as_deref().and_then(linked_address).and_then(|url| logo(&url));
            Failure::SignIn(ask)
        }
        failure => failure,
    })?;
    parse(&bytes, &fetched.mime, &fetched.url).map_err(Failure::Invalid)
}

/// A sign-in page's logo, small enough to send with the form.
fn logo(url: &Url) -> Option<String> {
    let mut bytes = Vec::new();
    fetch(url, None, "image/png, image/jpeg", 256 << 10, &mut bytes).ok()?;
    let mime = if bytes.starts_with(b"\x89PNG\r\n") {
        "image/png"
    } else if bytes.starts_with(&[0xff, 0xd8]) {
        "image/jpeg"
    } else {
        return None;
    };
    Some(format!("data:{mime};base64,{}", base64::engine::general_purpose::STANDARD.encode(bytes)))
}

fn cover(fetched: Result<Fetched, Failure>, bytes: &[u8]) -> Lookup {
    match fetched {
        Ok(_) => {}
        Err(Failure::Status(404 | 410) | Failure::TooLarge | Failure::Invalid(_)) => return Lookup::Missing,
        Err(_) => return Lookup::Unavailable,
    }
    match images::resize_jpeg(bytes, images::COVER_SIZES[0].1) {
        Ok(Some(jpeg)) => Lookup::Image(jpeg),
        _ => Lookup::Missing,
    }
}

// ---- Offline copies -----------------------------------------------------------------------------

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SavedPage {
    saved_at: i64,
    feed: Feed,
}

fn page_file(store: &Store, catalog: &str, url: &str) -> PathBuf {
    pages_dir(store).join(catalog).join(format!("{}.json", hex(&Sha256::digest(url)[..12])))
}

fn save_page(store: &Store, catalog: &str, feed: &Feed) {
    let path = page_file(store, catalog, &feed.url);
    let Some(dir) = path.parent() else { return };
    let Ok(bytes) = serde_json::to_vec(&SavedPage { saved_at: now_ms(), feed: feed.clone() }) else { return };
    let write = || -> io::Result<()> {
        fs::create_dir_all(dir)?;
        let mut temp = tempfile::NamedTempFile::new_in(dir)?;
        temp.write_all(&bytes)?;
        temp.persist(&path)?;
        Ok(())
    };
    if write().is_ok() {
        prune_pages(dir);
    }
}

fn prune_pages(dir: &Path) {
    let Ok(entries) = fs::read_dir(dir) else { return };
    let mut files: Vec<(std::time::SystemTime, PathBuf)> = entries
        .flatten()
        .filter_map(|e| Some((e.metadata().ok()?.modified().ok()?, e.path())))
        .filter(|(_, p)| p.extension().is_some_and(|x| x == "json"))
        .collect();
    if files.len() <= MAX_SAVED_PAGES {
        return;
    }
    files.sort();
    for (_, path) in &files[..files.len() - MAX_SAVED_PAGES] {
        let _ = fs::remove_file(path);
    }
}

fn saved_page(store: &Store, catalog: &str, url: &str) -> Option<(Feed, i64)> {
    let bytes = fs::read(page_file(store, catalog, url)).ok()?;
    let page: SavedPage = serde_json::from_slice(&bytes).ok()?;
    Some((page.feed, page.saved_at))
}

// ---- Parsing ------------------------------------------------------------------------------------

pub(crate) fn parse(bytes: &[u8], mime: &str, url: &Url) -> Result<Feed, String> {
    let text = String::from_utf8_lossy(bytes);
    let start = text.trim_start_matches('\u{feff}').trim_start();
    let feed = if start.starts_with('{') || mime.contains("json") {
        parse_json(start, url)
    } else if start.starts_with('<') {
        parse_atom(start, url)
    } else {
        Err(String::new())
    };
    feed.map_err(|_| {
        "This address isn't an OPDS catalog. Check it, or ask whoever runs the catalog for its OPDS address.".into()
    })
}

fn kind_of(mime: &str, href: &str) -> Option<&'static str> {
    let mime = mime.split(';').next().unwrap_or_default().trim().to_ascii_lowercase();
    let by_type = match mime.as_str() {
        "application/epub+zip" => Some("epub"),
        "application/pdf" => Some("pdf"),
        "application/x-cbz" | "application/vnd.comicbook+zip" => Some("cbz"),
        "application/x-cbr"
        | "application/vnd.comicbook-rar"
        | "application/x-rar-compressed"
        | "application/vnd.rar" => Some("cbr"),
        "application/x-cb7" | "application/x-7z-compressed" => Some("cb7"),
        "application/x-cbt" => Some("cbt"),
        _ => None,
    };
    if by_type.is_some() {
        return by_type;
    }
    // Generic types: go by the file name in the link.
    if matches!(mime.as_str(), "application/zip" | "application/octet-stream" | "application/x-zip-compressed" | "") {
        let path = Url::parse(href).map(|u| u.path().to_ascii_lowercase()).unwrap_or_default();
        return KINDS
            .iter()
            .find(|k| path.ends_with(&format!(".{k}")))
            .copied()
            .or_else(|| (mime == "application/zip" || mime == "application/x-zip-compressed").then_some("cbz"));
    }
    None
}

/// A format name for a file Monterrey doesn't read.
fn format_label(mime: &str, title: &str) -> String {
    if !title.trim().is_empty() {
        return title.trim().to_string();
    }
    let mime = mime.split(';').next().unwrap_or_default().trim();
    match mime {
        "application/x-mobipocket-ebook" => "Kindle".into(),
        "application/vnd.amazon.ebook" => "Kindle".into(),
        "application/x-fictionbook+xml" => "FictionBook".into(),
        "text/html" => "Web page".into(),
        "text/plain" => "Plain text".into(),
        m if m.starts_with("audio/") => "Audiobook".into(),
        m => m.rsplit('/').next().unwrap_or(m).trim_start_matches("x-").to_uppercase(),
    }
}

/// Kavita's link titles are file names as they'd be in an address.
fn unescaped(title: &str) -> String {
    let encoded = title.contains("%20") && !title.contains(' ');
    let pair = if encoded { format!("t={}", title.replace('+', "%2B")) } else { String::new() };
    url::form_urlencoded::parse(pair.as_bytes()).next().map_or_else(|| title.to_string(), |(_, t)| t.into_owned())
}

fn acquisition(rel: &str) -> bool {
    rel == "http://opds-spec.org/acquisition"
        || rel == "http://opds-spec.org/acquisition/open-access"
        || rel == "http://opds-spec.org/acquisition/sample"
        || rel == "http://opds-spec.org/acquisition/preview"
}

fn catalog_type(mime: &str) -> bool {
    let mime = mime.to_ascii_lowercase();
    mime.contains("opds-catalog") || mime.starts_with("application/atom+xml") || mime.contains("opds+json")
}

/// One link of an entry, in either format.
struct RawLink {
    rel: Vec<String>,
    href: String,
    mime: String,
    title: String,
    length: Option<u64>,
    count: Option<u64>,
    /// The last page read, in a page stream's link.
    last_read: Option<u64>,
    /// A filter's group, and whether it's on.
    facet: String,
    active: bool,
}

#[derive(Default)]
struct Builder {
    entry: Entry,
    cover: Option<String>,
    thumbnail: Option<String>,
    formats: Vec<(usize, Format)>,
    /// The shelf an Atom entry is on: its title and page.
    group: Option<(String, String)>,
}

impl Builder {
    fn link(&mut self, base: &Url, link: RawLink) {
        let Some(href) = resolve(base, &link.href) else { return };
        let rel = |name: &str| link.rel.iter().any(|r| r == name);
        if rel("http://opds-spec.org/image") || rel("http://opds-spec.org/cover") || rel("x-stanza-cover-image") {
            self.cover.get_or_insert(href);
        } else if rel("http://opds-spec.org/image/thumbnail") || rel("x-stanza-cover-image-thumbnail") {
            self.thumbnail.get_or_insert(href);
        } else if rel("http://vaemendis.net/opds-pse/stream") {
            // The address is a template ({pageNumber}, {maxWidth}): keep its braces.
            if let (Some(count), Some(resolved)) = (link.count.filter(|&c| c > 0), resolve(base, &link.href)) {
                if let Some(page) = link.last_read {
                    self.entry.progress = Some((page.min(count) * 100 / count) as u8);
                }
                let href = resolved.replace("%7B", "{").replace("%7D", "}");
                self.entry.pages = Some(Pages { href, count, last_read: link.last_read });
            }
        } else if link.rel.iter().any(|r| acquisition(r)) {
            let sample =
                rel("http://opds-spec.org/acquisition/sample") || rel("http://opds-spec.org/acquisition/preview");
            match kind_of(&link.mime, &href) {
                Some(kind) => {
                    let mut label = unescaped(link.title.trim());
                    if label.is_empty() {
                        label = kind.to_uppercase();
                    }
                    if sample {
                        label = format!("{label} (sample)");
                    }
                    let order = self.formats.len() + if sample { 1000 } else { 0 };
                    self.formats.push((order, Format { kind: kind.into(), href, label, size: link.length }));
                }
                None => {
                    let label = format_label(&link.mime, &link.title);
                    if !self.entry.other_formats.contains(&label) {
                        self.entry.other_formats.push(label);
                    }
                }
            }
        } else if (rel("collection") || rel("http://opds-spec.org/group")) && !link.title.trim().is_empty() {
            self.group.get_or_insert((one_line(&link.title), href));
        } else if rel("related") && catalog_type(&link.mime) {
            if self.entry.related.len() < 12 {
                self.entry.related.push(Link { title: link.title.trim().to_string(), href, ..Link::default() });
            }
        } else if catalog_type(&link.mime)
            && (link.rel.is_empty()
                || rel("subsection")
                || rel("alternate")
                || rel("self")
                || rel("http://opds-spec.org/sort/new")
                || rel("http://opds-spec.org/sort/popular")
                || rel("collection"))
        {
            self.entry.open.get_or_insert(href);
        }
    }

    fn finish(mut self) -> Entry {
        self.entry.cover = self.cover.or(self.thumbnail);
        let rank = |f: &Format| {
            let text = format!("{} {}", f.label, f.href).to_ascii_lowercase();
            (
                KINDS.iter().position(|k| *k == f.kind).unwrap_or(KINDS.len()),
                text.contains("noimages") || text.contains("no images"),
                !(text.contains("epub3") || text.contains("epub 3")),
            )
        };
        self.formats.sort_by_key(|(order, f)| (*order >= 1000, rank(f), *order));
        self.entry.formats = self.formats.into_iter().map(|(_, f)| f).collect();
        self.entry.title = one_line(&self.entry.title);
        self.entry.read_marks();
        self.entry.summary = tidy(&self.entry.summary);
        self.entry
    }
}

impl Entry {
    /// Kavita writes progress into titles: "Continue Reading from: ◑ Saga - Issue #4".
    fn read_marks(&mut self) {
        let mut title = self.title.as_str();
        for prefix in ["Continue Reading from: ", "Continue From: "] {
            if let Some(rest) = title.strip_prefix(prefix) {
                (title, self.resume) = (rest, true);
            }
        }
        let marks = [("⭘", 0), ("◔", 25), ("◑", 50), ("◕", 75), ("⬤", 100)];
        if let Some((rest, percent)) = marks.iter().find_map(|(mark, n)| Some((title.strip_prefix(mark)?, *n))) {
            title = rest.trim_start_matches('\u{fe0e}').trim_start();
            // The page stream's own count is closer than a quarter.
            self.progress.get_or_insert(percent);
        }
        if !title.is_empty() {
            self.title = title.to_string();
        }
    }
}

fn one_line(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn tidy(text: &str) -> String {
    let lines: Vec<String> = text.lines().map(one_line).filter(|l| !l.is_empty()).collect();
    let joined = lines.join("\n");
    if joined.chars().count() > 2000 { joined.chars().take(2000).collect::<String>() + "…" } else { joined }
}

/// Entries without a book, a cover or an author are places to go.
fn place(entry: Entry, navigation: &mut Vec<Link>, entries: &mut Vec<Entry>) {
    let book = !entry.formats.is_empty() || entry.pages.is_some() || entry.cover.is_some() || !entry.authors.is_empty();
    match (&entry.open, book) {
        (Some(open), false) => navigation.push(Link {
            title: entry.title.clone(),
            href: open.clone(),
            about: entry.summary,
            ..Link::default()
        }),
        _ if book || !entry.other_formats.is_empty() => entries.push(entry),
        _ => {}
    }
}

impl Feed {
    fn place(&mut self, mut builder: Builder) {
        let Some((title, href)) = builder.group.take() else {
            return place(builder.finish(), &mut self.navigation, &mut self.entries);
        };
        let href = Some(href);
        let i = self.groups.iter().position(|g| g.href == href).unwrap_or_else(|| {
            self.groups.push(Group { title, href, ..Group::default() });
            self.groups.len() - 1
        });
        let group = &mut self.groups[i];
        place(builder.finish(), &mut group.navigation, &mut group.entries);
    }

    /// Adds a filter to its group.
    fn facet(&mut self, group: &str, title: &str, href: Option<String>, count: Option<u64>, active: bool) {
        let (Some(href), title) = (href, one_line(title)) else { return };
        if title.is_empty() {
            return;
        }
        let group = Some(one_line(group)).filter(|g| !g.is_empty()).unwrap_or_else(|| "Show".into());
        let link = Link { title, href, count, active, ..Link::default() };
        match self.facets.iter_mut().find(|f| f.title == group) {
            Some(facet) => facet.links.push(link),
            None => self.facets.push(Facet { title: group, links: vec![link] }),
        }
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Capture {
    FeedTitle,
    Total,
    Title,
    Id,
    Author,
    /// `xhtml`: inline markup, where line breaks in the source are only spaces.
    Summary {
        html: bool,
        xhtml: bool,
    },
}

fn parse_atom(text: &str, url: &Url) -> Result<Feed, String> {
    let mut reader = Reader::from_str(text);
    let mut feed = Feed { url: url.to_string(), ..Feed::default() };
    let base = url.clone();
    let mut path: Vec<String> = Vec::new();
    let mut entry: Option<Builder> = None;
    let mut capture: Option<(Capture, usize, String)> = None;
    let mut root = false;
    let mut summary_from_content = false;
    loop {
        let event = reader.read_event().map_err(|e| e.to_string())?;
        match event {
            Event::Start(e) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).into_owned();
                if path.is_empty() {
                    if name != "feed" {
                        return Err("not a feed".into());
                    }
                    root = true;
                }
                if let Some((Capture::Summary { .. }, _, buffer)) = capture.as_mut()
                    && matches!(name.as_str(), "p" | "div" | "br" | "li" | "tr" | "h1" | "h2" | "h3" | "h4")
                {
                    buffer.push('\n');
                }
                path.push(name.clone());
                if capture.is_none() {
                    capture = start_capture(&path, &e, entry.is_some(), &mut summary_from_content, &entry)
                        .map(|c| (c, path.len(), String::new()));
                }
                if name == "entry" && path.len() == 2 {
                    entry = Some(Builder::default());
                    summary_from_content = false;
                }
                if name == "link" {
                    atom_link(&e, &path, &mut feed, &mut entry, &base);
                }
            }
            Event::Empty(e) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).into_owned();
                if let Some((Capture::Summary { .. }, _, buffer)) = capture.as_mut()
                    && matches!(name.as_str(), "br" | "p" | "div")
                {
                    buffer.push('\n');
                }
                if name == "link" {
                    path.push(name);
                    atom_link(&e, &path, &mut feed, &mut entry, &base);
                    path.pop();
                }
            }
            Event::Text(t) => {
                if let Some((kind, _, buffer)) = capture.as_mut() {
                    let text = t.decode().unwrap_or_default();
                    if matches!(kind, Capture::Summary { xhtml: true, .. }) {
                        buffer.push_str(&text.replace(['\n', '\r'], " "));
                    } else {
                        buffer.push_str(&text);
                    }
                }
            }
            Event::CData(t) => {
                if let Some((_, _, buffer)) = capture.as_mut() {
                    buffer.push_str(&String::from_utf8_lossy(&t));
                }
            }
            Event::GeneralRef(r) => {
                if let Some((_, _, buffer)) = capture.as_mut() {
                    buffer.push_str(&entity(&r));
                }
            }
            Event::End(_) => {
                if let Some((kind, depth, _)) = &capture
                    && *depth == path.len()
                {
                    let kind = *kind;
                    let (_, _, value) = capture.take().unwrap_or((kind, 0, String::new()));
                    finish_capture(kind, value, &mut feed, &mut entry);
                }
                if path.len() == 2
                    && path.last().is_some_and(|n| n == "entry")
                    && let Some(builder) = entry.take()
                {
                    feed.place(builder);
                }
                path.pop();
            }
            Event::Eof => break,
            _ => {}
        }
    }
    if !root {
        return Err("empty".into());
    }
    feed.title = one_line(&feed.title);
    Ok(feed)
}

fn start_capture(
    path: &[String],
    e: &BytesStart,
    in_entry: bool,
    summary_from_content: &mut bool,
    entry: &Option<Builder>,
) -> Option<Capture> {
    let names: Vec<&str> = path.iter().map(String::as_str).collect();
    match names.as_slice() {
        ["feed", "title"] => Some(Capture::FeedTitle),
        ["feed", "totalResults"] => Some(Capture::Total),
        ["feed", "entry", "title"] if in_entry => Some(Capture::Title),
        ["feed", "entry", "id"] if in_entry => Some(Capture::Id),
        ["feed", "entry", "author", "name"] if in_entry => Some(Capture::Author),
        ["feed", "entry", field @ ("summary" | "content")] if in_entry => {
            // Prefer <summary>; use <content> when there's no summary.
            let has_summary = entry.as_ref().is_some_and(|b| !b.entry.summary.is_empty());
            if *field == "content" && has_summary && !*summary_from_content {
                return None;
            }
            *summary_from_content = *field == "content";
            let kind = attrs(e).get("type").cloned().unwrap_or_default();
            Some(Capture::Summary { html: kind == "html" || kind == "text/html", xhtml: kind == "xhtml" })
        }
        _ => None,
    }
}

fn finish_capture(kind: Capture, value: String, feed: &mut Feed, entry: &mut Option<Builder>) {
    let value_trimmed = value.trim().to_string();
    match (kind, entry.as_mut()) {
        (Capture::FeedTitle, _) => feed.title = value_trimmed,
        (Capture::Total, _) => feed.total = value_trimmed.parse().ok(),
        (Capture::Title, Some(b)) => b.entry.title = value_trimmed,
        (Capture::Id, Some(b)) => b.entry.id = value_trimmed,
        (Capture::Author, Some(b)) => {
            if !value_trimmed.is_empty() && b.entry.authors.len() < 10 {
                b.entry.authors.push(display_name(&value_trimmed));
            }
        }
        (Capture::Summary { html, .. }, Some(b)) => {
            // Komga escapes line breaks in text it doesn't call HTML.
            let text = if html || value.contains("<br") { plain_text(&value) } else { value };
            if !text.trim().is_empty() {
                b.entry.summary = text;
            }
        }
        _ => {}
    }
}

/// "Austen, Jane" reads as "Jane Austen"; dates after the name are dropped.
fn display_name(name: &str) -> String {
    let mut parts = name.split(", ");
    let last = parts.next().unwrap_or_default();
    match parts.next().filter(|p| !p.starts_with(|c: char| c.is_ascii_digit())) {
        Some(first) if !last.contains(' ') => format!("{first} {last}"),
        _ => name.to_string(),
    }
}

fn atom_link(e: &BytesStart, path: &[String], feed: &mut Feed, entry: &mut Option<Builder>, base: &Url) {
    let a = attrs(e);
    let link = RawLink {
        rel: a.get("rel").map(|r| vec![r.trim().to_string()]).unwrap_or_default(),
        href: a.get("href").cloned().unwrap_or_default(),
        mime: a.get("type").cloned().unwrap_or_default(),
        title: a.get("title").cloned().unwrap_or_default(),
        length: a.get("length").and_then(|n| n.parse().ok()),
        count: a.get("count").and_then(|n| n.parse().ok()),
        last_read: a.get("lastRead").and_then(|n| n.parse().ok()),
        facet: a.get("facetGroup").cloned().unwrap_or_default(),
        active: a.get("activeFacet").is_some_and(|v| v == "true"),
    };
    match (path.len(), entry.as_mut()) {
        (3, Some(builder)) => builder.link(base, link),
        (2, None) => feed_link(feed, base, link),
        _ => {}
    }
}

fn feed_link(feed: &mut Feed, base: &Url, link: RawLink) {
    let rel = link.rel.first().map(String::as_str).unwrap_or_default();
    match rel {
        "next" => feed.next = feed.next.take().or_else(|| resolve(base, &link.href)),
        "previous" | "prev" => feed.previous = feed.previous.take().or_else(|| resolve(base, &link.href)),
        "http://opds-spec.org/facet" => {
            feed.facet(&link.facet, &link.title, resolve(base, &link.href), link.count, link.active);
        }
        "search" => {
            let atom = link.mime.contains("atom") || link.mime.contains("opds");
            let description = link.mime.contains("opensearchdescription");
            let templated = link.href.contains('{');
            // An Atom template beats a description; either beats an unknown type.
            if (atom && templated) || (feed.search.is_none() && (description || templated)) {
                feed.search = resolve(base, &link.href).map(|u| u.replace("%7B", "{").replace("%7D", "}"));
            }
        }
        _ => {}
    }
}

/// The Atom (or, failing that, any) URL template in an OpenSearch description.
fn opensearch_template(text: &str) -> Option<String> {
    let mut reader = Reader::from_str(text);
    let mut best: Option<(u8, String)> = None;
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) | Ok(Event::Empty(e)) if e.local_name().as_ref() == b"Url" => {
                let a = attrs(&e);
                let Some(template) = a.get("template").cloned() else { continue };
                let mime = a.get("type").cloned().unwrap_or_default();
                let score = if mime.contains("opds-catalog") {
                    3
                } else if mime.contains("atom") {
                    2
                } else if mime.contains("html") {
                    0
                } else {
                    1
                };
                if score > 0 && best.as_ref().is_none_or(|(s, _)| score > *s) {
                    best = Some((score, template));
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    best.map(|(_, t)| t)
}

fn parse_json(text: &str, url: &Url) -> Result<Feed, String> {
    let value: Value = serde_json::from_str(text).map_err(|e| e.to_string())?;
    if !value.is_object() || (value.get("metadata").is_none() && value.get("publications").is_none()) {
        return Err("not a feed".into());
    }
    let base = json_links(&value).find(|l| l.rel.iter().any(|r| r == "self")).and_then(|l| url.join(&l.href).ok());
    let base = base.unwrap_or_else(|| url.clone());
    let mut feed = Feed { url: url.to_string(), ..Feed::default() };
    feed.title = localized(&value["metadata"]["title"]);
    feed.total = value["metadata"]["numberOfItems"].as_u64();
    for link in json_links(&value) {
        let rel = |name: &str| link.rel.iter().any(|r| r == name);
        if rel("next") {
            feed.next = feed.next.take().or_else(|| resolve(&base, &link.href));
        } else if rel("previous") || rel("prev") {
            feed.previous = feed.previous.take().or_else(|| resolve(&base, &link.href));
        } else if rel("search") && feed.search.is_none() {
            feed.search = resolve(&base, &link.href).map(|u| u.replace("%7B", "{").replace("%7D", "}"));
        }
    }
    json_section(&value, &base, &mut feed.navigation, &mut feed.entries);
    for value in value["groups"].as_array().into_iter().flatten() {
        let href = json_links(value).find(|l| l.rel.iter().any(|r| r == "self")).and_then(|l| resolve(&base, &l.href));
        let mut group = Group { title: one_line(&localized(&value["metadata"]["title"])), href, ..Group::default() };
        json_section(value, &base, &mut group.navigation, &mut group.entries);
        if !group.navigation.is_empty() || !group.entries.is_empty() {
            feed.groups.push(group);
        }
    }
    for value in value["facets"].as_array().into_iter().flatten() {
        let group = localized(&value["metadata"]["title"]);
        for link in json_links(value) {
            let active = link.rel.iter().any(|r| r == "self");
            feed.facet(&group, &link.title, resolve(&base, &link.href), link.count, active);
        }
    }
    Ok(feed)
}

fn json_section(value: &Value, base: &Url, navigation: &mut Vec<Link>, entries: &mut Vec<Entry>) {
    for nav in value["navigation"].as_array().into_iter().flatten() {
        if let Some(href) = nav["href"].as_str().and_then(|h| resolve(base, h)) {
            let title = localized(&nav["title"]);
            if !title.is_empty() && !navigation.iter().any(|l| l.href == href) {
                let count = nav["properties"]["numberOfItems"].as_u64();
                navigation.push(Link { title, href, count, ..Link::default() });
            }
        }
    }
    for publication in value["publications"].as_array().into_iter().flatten() {
        let metadata = &publication["metadata"];
        let mut builder = Builder::default();
        builder.entry.id = metadata["identifier"].as_str().unwrap_or_default().to_string();
        builder.entry.title = localized(&metadata["title"]);
        builder.entry.authors = contributors(&metadata["author"]);
        if builder.entry.authors.is_empty() {
            builder.entry.authors = contributors(&metadata["contributor"]);
        }
        builder.entry.summary = metadata["description"].as_str().map(plain_text).unwrap_or_default();
        for link in json_links(publication) {
            if link.rel.is_empty() && link.mime.contains("opds-publication") {
                builder.entry.open.get_or_insert_with(|| resolve(base, &link.href).unwrap_or_default());
                continue;
            }
            builder.link(base, link);
        }
        let image = publication["images"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|i| Some((i["width"].as_u64().unwrap_or(0), i["href"].as_str()?)))
            .filter(|(w, _)| *w == 0 || *w >= 120)
            .min_by_key(|(w, _)| if *w == 0 { 10_000 } else { *w })
            .and_then(|(_, href)| resolve(base, href));
        if image.is_some() {
            builder.cover = image;
        }
        if entries.iter().any(|e| !builder.entry.id.is_empty() && e.id == builder.entry.id) {
            continue;
        }
        place(builder.finish(), navigation, entries);
    }
}

fn json_links(value: &Value) -> impl Iterator<Item = RawLink> + '_ {
    value["links"].as_array().into_iter().flatten().filter_map(|l| {
        let rel = match &l["rel"] {
            Value::String(s) => vec![s.clone()],
            Value::Array(a) => a.iter().filter_map(|r| r.as_str().map(str::to_string)).collect(),
            _ => Vec::new(),
        };
        Some(RawLink {
            rel,
            href: l["href"].as_str()?.to_string(),
            mime: l["type"].as_str().unwrap_or_default().to_string(),
            title: localized(&l["title"]),
            length: l["properties"]["size"].as_u64(),
            count: l["properties"]["numberOfItems"].as_u64(),
            last_read: None,
            facet: String::new(),
            active: false,
        })
    })
}

/// A title in OPDS 2 is a string or a map of languages to strings.
fn localized(value: &Value) -> String {
    match value {
        Value::String(s) => s.trim().to_string(),
        Value::Object(map) => map.get("en").or_else(|| map.values().next()).map(localized).unwrap_or_default(),
        _ => String::new(),
    }
}

fn contributors(value: &Value) -> Vec<String> {
    match value {
        Value::String(s) => vec![s.trim().to_string()],
        Value::Object(_) => vec![localized(&value["name"])],
        Value::Array(list) => list.iter().flat_map(contributors).collect(),
        _ => Vec::new(),
    }
    .into_iter()
    .filter(|s| !s.is_empty())
    .take(10)
    .collect()
}

#[cfg(test)]
mod tests;
