//! Notes from before they synced. Those on a page are marks now (B4.2), and those on
//! text are highlights (B7.6); see `Store::adopt_notes`.
use rusqlite::params;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::{
    model::{Book, Kind},
    quotes::{Anchor, Quotes, UNAVAILABLE, register},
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
    /// Every saved note that wasn't removed, with the key of its book.
    pub fn saved_notes(&self) -> Result<Vec<(String, Note)>, String> {
        Ok(self.notes_snapshot()?.into_iter().filter(|row| !row.deleted).map(|row| (row.key, row.note)).collect())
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
