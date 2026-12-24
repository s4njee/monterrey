//! Private shelves (backlog B14.10): the books and libraries a reader keeps out of what's
//! listed until they give their PIN. The server checks the PIN and keeps what's private;
//! this computer has its own copy of the library, so it hides them itself, offline too.

use std::collections::{BTreeSet, HashSet};
use std::time::{Duration, SystemTime};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::api::{Core, Response};
use crate::model::Book;
use crate::remote::{Client, Error};
use crate::server::{Server, lock, optional};

/// How long the shelves stay unlocked without use, as on the server.
const UNLOCKED_FOR: Duration = Duration::from_secs(30 * 60);

/// What the server said is private.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub(crate) struct Shelves {
    pub on: bool,
    #[serde(default)]
    pub books: BTreeSet<String>,
    #[serde(default)]
    pub libraries: BTreeSet<i64>,
}

impl Shelves {
    pub fn is_empty(&self) -> bool {
        *self == Self::default()
    }

    fn read(answer: &Value) -> Self {
        let list = |name: &str| answer[name].as_array().cloned().unwrap_or_default();
        Self {
            on: answer["on"] == true,
            books: list("books").iter().filter_map(|id| id.as_str().map(String::from)).collect(),
            libraries: list("libraries").iter().filter_map(Value::as_i64).collect(),
        }
    }

    pub fn holds(&self, book: &Book) -> bool {
        self.books.contains(&book.id) || self.libraries.contains(&book.library_id)
    }
}

impl Server {
    /// What to leave out of a listing now: while unlocked, only what's private to other accounts.
    pub(crate) fn locked_away(&self) -> Shelves {
        let unlocked = self.private_unlocked();
        let file = lock(&self.file);
        let mut away = if unlocked { Shelves::default() } else { file.private.clone() };
        away.books.extend(file.private_elsewhere());
        away
    }

    /// Everything kept private, locked or not.
    fn private_ever(&self) -> Shelves {
        let file = lock(&self.file);
        let mut private = file.private.clone();
        private.books.extend(file.private_elsewhere());
        private
    }

    fn private_unlocked(&self) -> bool {
        // By the clock on the wall, since an Instant may stand still while the computer
        // sleeps. One that was set back locks.
        lock(&self.live).unlocked.is_some_and(|used| used.elapsed().is_ok_and(|unused| unused < UNLOCKED_FOR))
    }

    /// Notes that the app is in use, which keeps unlocked shelves so.
    pub(crate) fn keep_unlocked(&self) {
        if self.private_unlocked() {
            lock(&self.live).unlocked = Some(SystemTime::now());
        }
    }

    /// Asks the server what's private. Returns whether that changed.
    pub(crate) fn refresh_private(&self, client: &Client) -> Result<bool, Error> {
        let shelves = Shelves::read(&optional(client.json("GET", "/api/me/private", None))?);
        self.keep_private(shelves).map_err(|error| Error::Status(507, error))
    }

    fn keep_private(&self, shelves: Shelves) -> Result<bool, String> {
        if lock(&self.file).private == shelves {
            return Ok(false);
        }
        self.update(|file| file.private = shelves)?;
        Ok(true)
    }
}

impl Core {
    /// The ids of the books kept private, locked or not: for what's written outside Monterrey,
    /// where it can't be locked again.
    pub fn private_ids(&self) -> HashSet<String> {
        let private = self.server.private_ever();
        if private.is_empty() {
            return HashSet::new();
        }
        self.every_book().into_iter().filter(|book| private.holds(book)).map(|book| book.id).collect()
    }

    /// Answers `/api/me/private` for the pages, as the server does for a browser.
    pub(crate) fn private_state(&self) -> Response {
        let shelves = lock(&self.server.file).private.clone();
        let unlocked = shelves.on && self.server.private_unlocked();
        let mut out = json!({"on": shelves.on, "unlocked": unlocked});
        if unlocked {
            out["books"] = json!(shelves.books);
            out["libraries"] = json!(shelves.libraries);
        }
        Response::json(&out).no_store()
    }

    pub(crate) fn lock_private(&self) -> Response {
        lock(&self.server.live).unlocked = None;
        self.private_state()
    }

    /// Passes a change on to the server, and keeps what it leads to.
    pub(crate) fn change_private(&self, method: &str, path: &str, body: &Value) -> Response {
        if body["private"] == false && !self.server.private_unlocked() {
            return Response::error(403, "Unlock your private shelves first.");
        }
        let answer = match self.account_call(method, &format!("/api/me/private{path}"), Some(body)) {
            Ok(answer) => answer,
            Err(error) => return error,
        };
        if let Err(error) = self.server.keep_private(Shelves::read(&answer)) {
            return Response::error(507, &error);
        }
        // Marking a book private says nothing about whether this computer is unlocked.
        if method != "PATCH" {
            lock(&self.server.live).unlocked = (answer["unlocked"] == true).then(SystemTime::now);
        }
        self.private_state()
    }
}
