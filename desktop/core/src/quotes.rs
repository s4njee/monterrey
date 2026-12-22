//! Device-local book identities and saved quotations. Source files, reader
//! preferences, and the server's annotation protocol remain unchanged.
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::time::Duration;

use rusqlite::{Connection, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::{
    model::{Book, Kind},
    store::SyncItem,
    util::now_ms,
};

const TEXT_MAX: usize = 16_000;
const ANCHOR_MAX: usize = 32_000;
pub(crate) const UNAVAILABLE: &str =
    "Could not access the book annotations database. Check that this profile is writable.";

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TextOffset {
    item: u32,
    offset: u32,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "format", rename_all = "lowercase")]
pub enum Anchor {
    Epub { locator: Value },
    Pdf { page: u32, first: TextOffset, last: TextOffset },
}

impl Anchor {
    pub fn valid(&self, text: &str, kind: Kind, pages: usize) -> bool {
        let size = serde_json::to_vec(self).map_or(usize::MAX, |encoded| encoded.len());
        !text.trim().is_empty()
            && text.len() <= TEXT_MAX
            && size <= ANCHOR_MAX
            && match (self, kind) {
                (Self::Epub { locator }, Kind::Epub) => {
                    locator["href"].as_str().is_some_and(|href| !href.is_empty() && href.len() <= 2048)
                        && locator["type"].as_str().is_some_and(|mime| !mime.is_empty() && mime.len() <= 128)
                        && locator["text"]["highlight"].as_str() == Some(text)
                }
                (Self::Pdf { page, first, last }, Kind::Pdf) => {
                    *page > 0
                        && (*page as usize <= pages || pages == 0)
                        && first.item <= 2_000_000
                        && last.item <= 2_000_000
                        && first.offset <= 2_000_000
                        && last.offset <= 2_000_000
                        && (first.item, first.offset) < (last.item, last.offset)
                }
                _ => false,
            }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Quote {
    pub id: String,
    pub text: String,
    pub anchor: Anchor,
    pub created_at: i64,
}

#[derive(Serialize, Deserialize)]
pub(crate) struct QuoteBackupRow {
    key: String,
    title: String,
    format: String,
    quote: Quote,
    deleted: bool,
}

pub(crate) struct Quotes {
    path: PathBuf,
    conn: Mutex<Option<Connection>>,
}

pub(crate) fn book_key(book: &Book) -> String {
    // The local library and the server record the same full content fingerprint
    // even when linking changes the public id. Never use the path or title.
    let id = if book.fingerprint.len() == 32 && book.fingerprint.bytes().all(|b| b.is_ascii_hexdigit()) {
        &book.fingerprint
    } else if !book.local_id.is_empty() {
        &book.local_id
    } else {
        &book.id
    };
    format!("{}:{}", book.kind.format(), id.to_ascii_lowercase())
}

fn open(path: &Path) -> Result<Connection, String> {
    if let Ok(meta) = path.symlink_metadata()
        && !meta.is_file()
    {
        return Err(UNAVAILABLE.into());
    }
    std::fs::create_dir_all(path.parent().ok_or(UNAVAILABLE)?).map_err(|_| UNAVAILABLE)?;
    let db = Connection::open(path).map_err(|_| UNAVAILABLE)?;
    db.busy_timeout(Duration::from_secs(3)).map_err(|_| UNAVAILABLE)?;
    db.pragma_update(None, "foreign_keys", true).map_err(|_| UNAVAILABLE)?;
    let version: u32 = db.pragma_query_value(None, "user_version", |row| row.get(0)).map_err(|_| UNAVAILABLE)?;
    if version > 2 {
        return Err("The annotations database was created by a newer version of Monterrey.".into());
    }
    db.execute_batch(
        "BEGIN IMMEDIATE;
         CREATE TABLE IF NOT EXISTS books (
            key TEXT PRIMARY KEY NOT NULL,
            title TEXT NOT NULL,
            format TEXT NOT NULL
         );
         CREATE TABLE IF NOT EXISTS quotes (
            book_key TEXT NOT NULL REFERENCES books(key),
            id TEXT NOT NULL,
            text TEXT NOT NULL,
            locator TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            deleted INTEGER NOT NULL DEFAULT 0 CHECK(deleted IN (0, 1)),
            PRIMARY KEY (book_key, id)
         );
         CREATE INDEX IF NOT EXISTS quotes_order ON quotes(book_key, deleted, created_at DESC, id);
         CREATE TABLE IF NOT EXISTS notes (
            book_key TEXT NOT NULL REFERENCES books(key),
            id TEXT NOT NULL,
            body TEXT NOT NULL,
            target TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted INTEGER NOT NULL DEFAULT 0 CHECK(deleted IN (0, 1)),
            PRIMARY KEY (book_key, id)
         );
         CREATE INDEX IF NOT EXISTS notes_order ON notes(book_key, deleted, updated_at DESC, id);
         -- Kept words (words.rs). The version stays 2: the others are unchanged,
         -- and an older app can go on using them.
         CREATE TABLE IF NOT EXISTS words (
            book_key TEXT NOT NULL REFERENCES books(key),
            id TEXT NOT NULL,
            value TEXT NOT NULL,
            updated_at INTEGER NOT NULL,
            PRIMARY KEY (book_key, id)
         );
         PRAGMA user_version = 2;
         COMMIT;",
    )
    .map_err(|_| UNAVAILABLE)?;
    Ok(db)
}

pub(crate) fn register(db: &Connection, key: &str, title: &str, format: &str) -> rusqlite::Result<()> {
    db.execute(
        "INSERT INTO books(key, title, format) VALUES (?1, ?2, ?3)
         ON CONFLICT(key) DO UPDATE SET title=excluded.title, format=excluded.format
         WHERE title != excluded.title OR format != excluded.format",
        params![key, title, format],
    )
    .map(|_| ())
}

fn write(db: &Connection, key: &str, quote: &Quote, deleted: bool) -> rusqlite::Result<()> {
    let locator = serde_json::to_string(&quote.anchor)
        .map_err(|error| rusqlite::Error::ToSqlConversionFailure(Box::new(error)))?;
    db.execute(
        "INSERT INTO quotes(book_key,id,text,locator,created_at,deleted) VALUES (?1,?2,?3,?4,?5,?6)
         ON CONFLICT(book_key,id) DO UPDATE SET deleted=excluded.deleted
         WHERE quotes.deleted < excluded.deleted",
        params![key, quote.id, quote.text, locator, quote.created_at, deleted],
    )
    .map(|_| ())
}

fn decode(row: &rusqlite::Row<'_>, i: usize) -> rusqlite::Result<Quote> {
    let locator: String = row.get(i + 2)?;
    let anchor = serde_json::from_str(&locator).map_err(|error| {
        rusqlite::Error::FromSqlConversionFailure(i + 2, rusqlite::types::Type::Text, Box::new(error))
    })?;
    Ok(Quote { id: row.get(i)?, text: row.get(i + 1)?, anchor, created_at: row.get(i + 3)? })
}

impl Quotes {
    pub fn new(root: &Path) -> Self {
        Self { path: root.join("quotes.sqlite3"), conn: Mutex::new(None) }
    }

    pub(crate) fn lock(&self) -> Result<MutexGuard<'_, Option<Connection>>, String> {
        let mut slot = self.conn.lock().map_err(|_| UNAVAILABLE)?;
        if slot.is_none() {
            *slot = Some(open(&self.path)?);
        }
        Ok(slot)
    }

    pub fn register<'a>(&self, books: impl IntoIterator<Item = &'a Book>) -> Result<(), String> {
        let mut slot = self.lock()?;
        let db = slot.as_mut().unwrap();
        let tx = db.transaction().map_err(|_| UNAVAILABLE)?;
        for book in books {
            register(&tx, &book_key(book), &book.title, book.kind.format()).map_err(|_| UNAVAILABLE)?;
        }
        tx.commit().map_err(|_| UNAVAILABLE.into())
    }

    pub fn list(&self, book: &Book, legacy: &[SyncItem]) -> Result<Vec<Quote>, String> {
        let key = book_key(book);
        let mut slot = self.lock()?;
        let db = slot.as_mut().unwrap();
        let tx = db.transaction().map_err(|_| UNAVAILABLE)?;
        register(&tx, &key, &book.title, book.kind.format()).map_err(|_| UNAVAILABLE)?;
        // Plain legacy highlights are projected once, leaving existing notes and
        // the original sync data intact. A removed quote keeps a tombstone.
        for item in legacy {
            let id = format!("legacy-{:x}", Sha256::digest(item.id.as_bytes()));
            if item.value["deleted"].as_bool().unwrap_or(false) {
                tx.execute("UPDATE quotes SET deleted=1 WHERE book_key=?1 AND id=?2 AND deleted=0", params![key, id])
                    .map_err(|_| UNAVAILABLE)?;
                continue;
            }
            if item.value["note"].as_str().is_some_and(|note| !note.trim().is_empty()) {
                continue;
            }
            let locator = item.value["locator"].clone();
            let Some(text) = locator["text"]["highlight"].as_str().map(str::to_string) else { continue };
            let anchor = Anchor::Epub { locator };
            if !anchor.valid(&text, book.kind, book.page_count) {
                continue;
            }
            write(&tx, &key, &Quote { id, text, anchor, created_at: item.updated_at }, false)
                .map_err(|_| UNAVAILABLE)?;
        }
        let rows = {
            let mut statement = tx.prepare(
                "SELECT id,text,locator,created_at FROM quotes WHERE book_key=?1 AND deleted=0 ORDER BY created_at DESC,id"
            ).map_err(|_| UNAVAILABLE)?;
            statement
                .query_map([&key], |row| decode(row, 0))
                .map_err(|_| UNAVAILABLE)?
                .collect::<rusqlite::Result<Vec<_>>>()
                .map_err(|_| UNAVAILABLE)?
        };
        tx.commit().map_err(|_| UNAVAILABLE)?;
        Ok(rows)
    }

    pub fn add(&self, book: &Book, text: String, anchor: Anchor) -> Result<Quote, String> {
        let key = book_key(book);
        let locator = serde_json::to_vec(&anchor).map_err(|_| UNAVAILABLE)?;
        let id = format!("quote-{:x}", Sha256::digest(locator));
        let quote = Quote { id, text, anchor, created_at: now_ms() };
        let mut slot = self.lock()?;
        let tx = slot.as_mut().unwrap().transaction().map_err(|_| UNAVAILABLE)?;
        register(&tx, &key, &book.title, book.kind.format()).map_err(|_| UNAVAILABLE)?;
        // Explicitly quoting a passage again after removing it is allowed.
        write(&tx, &key, &quote, false).map_err(|_| UNAVAILABLE)?;
        tx.execute("UPDATE quotes SET deleted=0 WHERE book_key=?1 AND id=?2 AND deleted=1", params![key, quote.id])
            .map_err(|_| UNAVAILABLE)?;
        let stored = tx
            .query_row(
                "SELECT id,text,locator,created_at FROM quotes WHERE book_key=?1 AND id=?2",
                params![key, quote.id],
                |row| decode(row, 0),
            )
            .map_err(|_| UNAVAILABLE)?;
        tx.commit().map_err(|_| UNAVAILABLE)?;
        Ok(stored)
    }

    pub fn remove(&self, book: &Book, id: &str) -> Result<(), String> {
        let slot = self.lock()?;
        slot.as_ref()
            .unwrap()
            .execute("UPDATE quotes SET deleted=1 WHERE book_key=?1 AND id=?2", params![book_key(book), id])
            .map(|_| ())
            .map_err(|_| UNAVAILABLE.into())
    }

    pub fn snapshot(&self) -> Result<Vec<QuoteBackupRow>, String> {
        let slot = self.lock()?;
        let mut statement = slot
            .as_ref()
            .unwrap()
            .prepare(
                "SELECT q.book_key,b.title,b.format,q.id,q.text,q.locator,q.created_at,q.deleted
             FROM quotes q JOIN books b ON b.key=q.book_key ORDER BY q.book_key,q.id",
            )
            .map_err(|_| UNAVAILABLE)?;
        statement
            .query_map([], |row| {
                Ok(QuoteBackupRow {
                    key: row.get(0)?,
                    title: row.get(1)?,
                    format: row.get(2)?,
                    quote: decode(row, 3)?,
                    deleted: row.get(7)?,
                })
            })
            .map_err(|_| UNAVAILABLE)?
            .collect::<rusqlite::Result<Vec<_>>>()
            .map_err(|_| UNAVAILABLE.into())
    }

    pub fn validate_backup(rows: &[QuoteBackupRow]) -> Result<(), String> {
        for row in rows {
            let kind = match row.format.as_str() {
                "epub" => Kind::Epub,
                "pdf" => Kind::Pdf,
                _ => return Err("Invalid quote format.".into()),
            };
            let valid_key = row.key.strip_prefix(&format!("{}:", row.format)).is_some_and(|key| {
                !key.is_empty()
                    && key.len() <= 128
                    && key.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
            });
            let valid_id = row
                .quote
                .id
                .strip_prefix("quote-")
                .or_else(|| row.quote.id.strip_prefix("legacy-"))
                .is_some_and(|id| id.len() == 64 && id.bytes().all(|b| b.is_ascii_hexdigit()));
            if !valid_key || !valid_id || row.title.len() > 16_000 || !row.quote.anchor.valid(&row.quote.text, kind, 0)
            {
                return Err("This backup contains an invalid quote.".into());
            }
        }
        Ok(())
    }

    pub fn restore(&self, rows: Vec<QuoteBackupRow>) -> Result<(), String> {
        let mut slot = self.lock()?;
        let tx = slot.as_mut().unwrap().transaction().map_err(|_| UNAVAILABLE)?;
        for row in rows {
            register(&tx, &row.key, &row.title, &row.format).map_err(|_| UNAVAILABLE)?;
            write(&tx, &row.key, &row.quote, row.deleted).map_err(|_| UNAVAILABLE)?;
        }
        tx.commit().map_err(|_| UNAVAILABLE.into())
    }
}
