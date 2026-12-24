//! Whether there's a newer release (backlog B1.7). Off until the reader turns it on; then
//! GitHub is asked once a day, and learns this computer's address and nothing about the
//! library. Nothing is downloaded or installed: the reader follows a link to the release.
//! The server does the same for itself (server/internal/release), with the same cases
//! (design/releases.json).

use std::fs;
use std::io::Read;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::api::{Core, Response};
use crate::util::now_ms;

/// The choice and the last answer, in the data folder (storage.rs counts it).
const FILE: &str = "updates.json";
const LATEST: &str = "https://api.github.com/repos/s4njee/cafe/releases/latest";
const PAGE: &str = "https://github.com/s4njee/cafe/releases";
const VERSION: &str = env!("CARGO_PKG_VERSION");
const DAY: i64 = 24 * 60 * 60 * 1000;
const RETRY: i64 = 60 * 60 * 1000;
const ANSWER_LIMIT: u64 = 4 << 20;
const NOTES_LIMIT: usize = 20_000;
const UNREACHABLE: &str = "GitHub couldn’t be reached. Check your connection and try again.";
const UNREADABLE: &str = "GitHub’s answer couldn’t be read.";

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default)]
struct Release {
    version: String,
    page: String,
    notes: String,
}

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct State {
    /// Whether the reader asked for a daily check.
    check: bool,
    /// When GitHub last answered, and when it was last asked.
    checked_at: i64,
    tried_at: i64,
    error: String,
    latest: Release,
    /// The version whose notice the reader closed.
    dismissed: String,
}

pub(crate) struct Updates {
    file: PathBuf,
    state: Mutex<State>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

impl Updates {
    /// An unreadable file means the check is off, as it is to begin with.
    pub(crate) fn new(data: &std::path::Path) -> Self {
        let file = data.join(FILE);
        let state = fs::read(&file).ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default();
        Self { file, state: Mutex::new(state) }
    }

    fn update(&self, change: impl FnOnce(&mut State)) -> Result<(), String> {
        let mut state = lock(&self.state);
        let mut next = state.clone();
        change(&mut next);
        let save = || -> std::io::Result<()> {
            let folder = self.file.parent().unwrap_or(&self.file);
            fs::create_dir_all(folder)?;
            let mut new = tempfile::NamedTempFile::new_in(folder)?;
            serde_json::to_writer(&mut new, &next)?;
            new.persist(&self.file)?;
            Ok(())
        };
        save().map_err(|e| format!("Your choice couldn’t be saved: {e}"))?;
        *state = next;
        Ok(())
    }
}

/// A release's number, 1.2.3 or 1.2.3-rc.1; a candidate comes before its release.
fn version(s: &str) -> Option<[u32; 4]> {
    let s = s.strip_prefix('v').unwrap_or(s);
    let (numbers, rest) = s.split_at(s.find(['-', '+']).unwrap_or(s.len()));
    let number = |n: &str| (n.len() <= 6 && n.bytes().all(|b| b.is_ascii_digit())).then(|| n.parse().ok()).flatten();
    let mut parts = numbers.split('.').map(number);
    let found = [parts.next()??, parts.next()??, parts.next()??];
    let candidate = rest.strip_prefix("-rc.").and_then(|n| number(n.split(['-', '+']).next()?)).unwrap_or(u32::MAX);
    parts.next().is_none().then_some([found[0], found[1], found[2], candidate])
}

/// Whether `a` is a newer release than `b`; false when either isn't a release.
fn newer(a: &str, b: &str) -> bool {
    matches!((version(a), version(b)), (Some(a), Some(b)) if a > b)
}

/// What's new from a release's page, without how to install it, which comes after.
fn changes(body: &str) -> String {
    let body = body.replace("\r\n", "\n");
    let body = body.split_once("\n## Install\n").map_or(body.as_str(), |(new, _)| new);
    let body = if body.starts_with("# ") { body.split_once('\n').map_or("", |(_, rest)| rest) } else { body };
    let body = body.trim();
    if body.len() <= NOTES_LIMIT {
        return body.to_owned();
    }
    format!("{}…", &body[..body.floor_char_boundary(NOTES_LIMIT)])
}

/// The newest release, or an empty one when there's none yet.
fn ask(address: &str) -> Result<Release, String> {
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .http_status_as_error(false)
        .timeout_global(Some(Duration::from_secs(20)))
        .user_agent("Cafe (desktop reader)")
        .build()
        .into();
    let answer = agent.get(address).header("Accept", "application/vnd.github+json").call().map_err(|_| UNREACHABLE)?;
    match answer.status().as_u16() {
        200 => {}
        404 => return Ok(Release::default()),
        status => return Err(format!("GitHub answered with an error ({status}).")),
    }
    let mut data = Vec::new();
    answer.into_body().into_reader().take(ANSWER_LIMIT).read_to_end(&mut data).map_err(|_| UNREACHABLE)?;
    let answer: Value = serde_json::from_slice(&data).map_err(|_| UNREADABLE)?;
    let text = |name: &str| answer[name].as_str().unwrap_or_default();
    let tag = text("tag_name");
    version(tag).ok_or(UNREADABLE)?;
    let page = text("html_url");
    Ok(Release {
        version: tag.trim_start_matches('v').to_owned(),
        page: if page.starts_with("https://github.com/") { page } else { PAGE }.to_owned(),
        notes: changes(text("body")),
    })
}

/// Once a day; a check that failed is tried again after an hour. A clock that was set back
/// doesn't stop it.
fn due(state: &State, now: i64) -> bool {
    state.check && !(0..DAY).contains(&(now - state.checked_at)) && !(0..RETRY).contains(&(now - state.tried_at))
}

impl Core {
    /// Asks when the reader wanted a daily check and it's time.
    pub fn check_updates(&self) {
        if due(&lock(&self.updates.state), now_ms()) {
            self.check_updates_at(&address());
        }
    }

    #[doc(hidden)]
    pub fn check_updates_at(&self, address: &str) {
        let found = ask(address);
        // An answer that can't be saved is asked for again.
        let _ = self.updates.update(|s| {
            s.tried_at = now_ms();
            match found {
                Ok(latest) => (s.checked_at, s.latest, s.error) = (s.tried_at, latest, String::new()),
                Err(error) => s.error = error,
            }
        });
    }

    pub(crate) fn updates(&self) -> Response {
        let s = lock(&self.updates.state).clone();
        let newer = newer(&s.latest.version, VERSION).then_some(&s.latest);
        Response::json(&json!({
            "version": VERSION, "check": s.check, "checkedAt": s.checked_at, "error": s.error, "newer": newer,
            "dismissed": newer.is_some_and(|latest| latest.version == s.dismissed),
        }))
        .no_store()
    }

    /// `{check}` turns the daily check on or off, and `{dismiss}` closes a version's notice.
    pub(crate) fn change_updates(&self, body: &Value) -> Response {
        let (check, dismiss) = (body["check"].as_bool(), body["dismiss"].as_str());
        if check.is_none() && dismiss.is_none() {
            return Response::error(400, "check must be true or false");
        }
        let saved = self.updates.update(|s| {
            if let Some(check) = check {
                s.check = check;
            }
            if let Some(version) = dismiss {
                s.dismissed = version.to_owned();
            }
        });
        match saved {
            Ok(()) => self.updates(),
            Err(error) => Response::error(507, &error),
        }
    }

    /// Asks now, because the reader pressed the button; the daily check can stay off.
    pub(crate) fn updates_now(&self) -> Response {
        self.check_updates_at(&address());
        self.updates()
    }
}

/// Test builds can ask a stand-in for GitHub.
fn address() -> String {
    if cfg!(debug_assertions)
        && let Ok(address) = std::env::var("MONTERREY_RELEASES_URL")
    {
        return address;
    }
    LATEST.to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_same_as_the_server() {
        let cases: Value = serde_json::from_str(include_str!("../../../design/releases.json")).unwrap();
        let list = |name: &str| -> Vec<String> { serde_json::from_value(cases[name].clone()).unwrap() };
        let order = list("order");
        for (i, a) in order.iter().enumerate() {
            for (j, b) in order.iter().enumerate() {
                assert_eq!(newer(a, b), i > j, "{a} {b}");
            }
            for other in list("notVersions") {
                assert!(!newer(a, &other) && !newer(&other, a), "{a} {other}");
            }
        }
        for page in cases["pages"].as_array().unwrap() {
            assert_eq!(changes(page["body"].as_str().unwrap()), page["notes"].as_str().unwrap());
        }
        assert!(version(VERSION).is_some());
        assert!(changes(&"é".repeat(NOTES_LIMIT)).len() <= NOTES_LIMIT + 3);
    }

    #[test]
    fn once_a_day_when_asked_for() {
        let now = 10 * DAY;
        let state = |check, checked_at, tried_at| State { check, checked_at, tried_at, ..State::default() };
        assert!(!due(&state(false, 0, 0), now));
        assert!(due(&state(true, 0, 0), now));
        assert!(!due(&state(true, now - DAY + 1, now - DAY + 1), now));
        assert!(due(&state(true, now - DAY, now - DAY), now));
        assert!(!due(&state(true, now - DAY, now - 1), now));
        assert!(due(&state(true, now + DAY, now + DAY), now));
    }
}
