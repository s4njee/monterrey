//! Desktop notes share the quotes database and its edition identity, while
//! retaining their own anchors, revisions and deletion records.
use std::collections::BTreeSet;

use rusqlite::{OptionalExtension, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::{
    model::{Book, Kind},
    quotes::{Anchor, Quotes, UNAVAILABLE, book_key, register},
    util::now_ms,
};

pub(crate) const BODY_LIMIT: usize = 16_000;

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub(crate) enum Target {
    Text {
        text: String,
        anchor: Anchor,
    },
    Page {
        page: u32,
        #[serde(skip_serializing_if = "Option::is_none")]
        locator: Option<Value>,
    },
}

impl Target {
    /// Where a page note is, as the readers save it.
    pub fn place(&self, book: &Book) -> Option<Value> {
        let Self::Page { page, locator } = self else { return None };
        if locator.is_some() {
            return locator.clone();
        }
        let page = *page as usize;
        let total = page as f64 / book.page_count.max(page) as f64;
        Some(match book.kind {
            Kind::Epub => {
                let mut before = 0;
                let file = book.spine.iter().find(|file| {
                    before += file.positions;
                    page <= before
                })?;
                let within = page - 1 - (before - file.positions);
                json!({"href": file.href, "type": "application/xhtml+xml", "locations": {"position": page,
                    "progression": within as f64 / file.positions as f64,
                    "totalProgression": (page - 1) as f64 / book.page_count.max(page) as f64}})
            }
            Kind::Pdf => json!({"href": "publication.pdf", "type": "application/pdf", "locations": {"position": page,
                "fragments": [format!("page={page}")], "progression": 0, "totalProgression": total}}),
            _ => json!({"href": format!("page-{page}"), "type": "image/jpeg",
                "locations": {"position": page, "progression": 0, "totalProgression": total}}),
        })
    }

    pub fn valid(&self, kind: Kind, pages: usize) -> bool {
        match self {
            Self::Text { text, anchor } => anchor.valid(text, kind, pages),
            Self::Page { page, locator } => {
                *page > 0
                    && *page <= 2_000_000
                    && (pages == 0 || *page as usize <= pages)
                    && locator.as_ref().is_none_or(|value| {
                        kind == Kind::Epub
                            && value["href"].as_str().is_some_and(|href| !href.is_empty() && href.len() <= 2048)
                            && value["type"].as_str().is_some_and(|mime| !mime.is_empty() && mime.len() <= 128)
                            && value["locations"]["position"]
                                .as_u64()
                                .is_none_or(|position| position == u64::from(*page))
                            && serde_json::to_vec(value).is_ok_and(|bytes| bytes.len() <= 32_000)
                    })
            }
        }
    }
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Note {
    pub id: String,
    pub body: String,
    pub target: Target,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Serialize, Deserialize)]
pub(crate) struct NoteBackup {
    key: String,
    title: String,
    format: String,
    note: Note,
    deleted: bool,
}

fn read(row: &rusqlite::Row<'_>, start: usize) -> rusqlite::Result<Note> {
    let raw: String = row.get(start + 2)?;
    let target = serde_json::from_str(&raw).map_err(|error| {
        rusqlite::Error::FromSqlConversionFailure(start + 2, rusqlite::types::Type::Text, Box::new(error))
    })?;
    Ok(Note {
        id: row.get(start)?,
        body: row.get(start + 1)?,
        target,
        created_at: row.get(start + 3)?,
        updated_at: row.get(start + 4)?,
    })
}

pub(crate) fn valid_body(body: &str) -> bool {
    !body.trim().is_empty() && body.len() <= BODY_LIMIT && !body.contains('\0')
}

impl Quotes {
    pub fn list_notes(&self, book: &Book) -> Result<Vec<Note>, String> {
        let slot = self.lock()?;
        let mut statement = slot
            .as_ref()
            .unwrap()
            .prepare(
                "SELECT id,body,target,created_at,updated_at FROM notes
             WHERE book_key=?1 AND deleted=0 ORDER BY updated_at DESC,id",
            )
            .map_err(|_| UNAVAILABLE)?;
        statement
            .query_map([book_key(book)], |row| read(row, 0))
            .map_err(|_| UNAVAILABLE)?
            .collect::<rusqlite::Result<Vec<_>>>()
            .map_err(|_| UNAVAILABLE.into())
    }

    pub fn add_note(&self, book: &Book, body: &str, target: Target) -> Result<Note, String> {
        let key = book_key(book);
        let json = serde_json::to_string(&target).map_err(|_| UNAVAILABLE)?;
        let time = now_ms();
        let mut slot = self.lock()?;
        let tx = slot.as_mut().unwrap().transaction().map_err(|_| UNAVAILABLE)?;
        register(&tx, &key, &book.title, book.kind.format()).map_err(|_| UNAVAILABLE)?;
        let id: String = tx
            .query_row(
                "INSERT INTO notes(book_key,id,body,target,created_at,updated_at)
            VALUES(?1,lower(hex(randomblob(16))),?2,?3,?4,?4) RETURNING id",
                params![key, body, json, time],
                |row| row.get(0),
            )
            .map_err(|_| UNAVAILABLE)?;
        tx.commit().map_err(|_| UNAVAILABLE)?;
        Ok(Note { id, body: body.into(), target, created_at: time, updated_at: time })
    }

    pub fn edit_note(&self, book: &Book, id: &str, body: &str) -> Result<Option<Note>, String> {
        let slot = self.lock()?;
        slot.as_ref()
            .unwrap()
            .query_row(
                "UPDATE notes SET body=?3,updated_at=max(updated_at+1,?4)
             WHERE book_key=?1 AND id=?2 AND deleted=0 RETURNING id,body,target,created_at,updated_at",
                params![book_key(book), id, body, now_ms()],
                |row| read(row, 0),
            )
            .optional()
            .map_err(|_| UNAVAILABLE.into())
    }

    pub fn delete_note(&self, book: &Book, id: &str) -> Result<(), String> {
        let slot = self.lock()?;
        slot.as_ref()
            .unwrap()
            .execute(
                "UPDATE notes SET deleted=1,updated_at=max(updated_at+1,?3) WHERE book_key=?1 AND id=?2 AND deleted=0",
                params![book_key(book), id, now_ms()],
            )
            .map(|_| ())
            .map_err(|_| UNAVAILABLE.into())
    }

    /// Every note on a page, with the key of its book. New ones are marks (B4.2).
    pub fn page_notes(&self) -> Result<Vec<(String, Note)>, String> {
        let slot = self.lock()?;
        let mut statement = slot
            .as_ref()
            .unwrap()
            .prepare("SELECT book_key,id,body,target,created_at,updated_at FROM notes WHERE deleted=0")
            .map_err(|_| UNAVAILABLE)?;
        let mut notes = statement
            .query_map([], |row| Ok((row.get(0)?, read(row, 1)?)))
            .map_err(|_| UNAVAILABLE)?
            .collect::<rusqlite::Result<Vec<_>>>()
            .map_err(|_| UNAVAILABLE)?;
        notes.retain(|(_, note)| matches!(note.target, Target::Page { .. }));
        Ok(notes)
    }

    pub fn remove_notes(&self, of: &BTreeSet<(String, String)>) -> Result<(), String> {
        let slot = self.lock()?;
        for (key, id) in of {
            slot.as_ref()
                .unwrap()
                .execute(
                    "UPDATE notes SET deleted=1,updated_at=max(updated_at+1,?3) WHERE book_key=?1 AND id=?2",
                    params![key, id, now_ms()],
                )
                .map_err(|_| UNAVAILABLE)?;
        }
        Ok(())
    }

    pub fn notes_snapshot(&self) -> Result<Vec<NoteBackup>, String> {
        let slot = self.lock()?;
        let mut statement = slot
            .as_ref()
            .unwrap()
            .prepare(
                "SELECT n.book_key,b.title,b.format,n.id,n.body,n.target,n.created_at,n.updated_at,n.deleted
             FROM notes n JOIN books b ON b.key=n.book_key ORDER BY n.book_key,n.id",
            )
            .map_err(|_| UNAVAILABLE)?;
        statement
            .query_map([], |row| {
                Ok(NoteBackup {
                    key: row.get(0)?,
                    title: row.get(1)?,
                    format: row.get(2)?,
                    note: read(row, 3)?,
                    deleted: row.get(8)?,
                })
            })
            .map_err(|_| UNAVAILABLE)?
            .collect::<rusqlite::Result<Vec<_>>>()
            .map_err(|_| UNAVAILABLE.into())
    }

    pub fn validate_notes_backup(rows: &[NoteBackup]) -> Result<(), String> {
        for row in rows {
            let kind = match row.format.as_str() {
                "epub" => Kind::Epub,
                "pdf" => Kind::Pdf,
                "cbz" => Kind::Cbz,
                _ => return Err("This backup contains an invalid note format.".into()),
            };
            let key_valid = row.key.strip_prefix(&format!("{}:", row.format)).is_some_and(|key| {
                !key.is_empty()
                    && key.len() <= 128
                    && key.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
            });
            if !key_valid
                || row.title.len() > BODY_LIMIT
                || row.note.id.len() != 32
                || !row.note.id.bytes().all(|b| b.is_ascii_hexdigit())
                || !valid_body(&row.note.body)
                || !row.note.target.valid(kind, 0)
                || !(0..i64::MAX - 1).contains(&row.note.updated_at)
                || !(0..=row.note.updated_at).contains(&row.note.created_at)
            {
                return Err("This backup contains an invalid note.".into());
            }
        }
        Ok(())
    }

    pub fn restore_notes(&self, rows: Vec<NoteBackup>) -> Result<(), String> {
        let mut slot = self.lock()?;
        let tx = slot.as_mut().unwrap().transaction().map_err(|_| UNAVAILABLE)?;
        for row in rows {
            register(&tx, &row.key, &row.title, &row.format).map_err(|_| UNAVAILABLE)?;
            let target = serde_json::to_string(&row.note.target).map_err(|_| UNAVAILABLE)?;
            tx.execute(
                "INSERT INTO notes(book_key,id,body,target,created_at,updated_at,deleted) VALUES (?1,?2,?3,?4,?5,?6,?7)
                 ON CONFLICT(book_key,id) DO UPDATE SET body=excluded.body,updated_at=excluded.updated_at,deleted=excluded.deleted
                 WHERE notes.updated_at < excluded.updated_at
                   OR (notes.updated_at = excluded.updated_at AND notes.deleted < excluded.deleted)",
                params![row.key, row.note.id, row.note.body, target, row.note.created_at, row.note.updated_at, row.deleted],
            ).map_err(|_| UNAVAILABLE)?;
        }
        tx.commit().map_err(|_| UNAVAILABLE.into())
    }
}
