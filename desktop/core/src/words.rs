//! Words the reader looked up and chose to keep (backlog B4.7), in the quotes
//! database. The desktop keeps its own; on a server they sync.
use std::collections::HashMap;

use rusqlite::params;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::{
    model::Book,
    quotes::{Quotes, UNAVAILABLE, book_key, register},
};

/// The flash cards' last box (design/words.json).
const LAST_BOX: u8 = 6;

fn kept(deleted: &bool) -> bool {
    !*deleted
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Word {
    word: String,
    meaning: String,
    sentence: String,
    language: String,
    #[serde(rename = "box")]
    card: u8,
    due: i64,
    created_at: i64,
    #[serde(skip_serializing_if = "kept")]
    deleted: bool,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct WordBackup {
    key: String,
    title: String,
    format: String,
    id: String,
    updated_at: i64,
    word: Word,
}

fn valid_id(id: &str) -> bool {
    (1..=64).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}

impl Word {
    fn valid(&self) -> bool {
        self.deleted
            || (!self.word.trim().is_empty()
                && self.word.chars().count() <= 60
                && self.meaning.len() <= 16_000
                && self.sentence.len() <= 4_000
                && self.language.len() <= 35
                && self.card <= LAST_BOX
                && self.due >= 0
                && self.created_at >= 0)
    }

    /// What a request asks to keep, or None if it isn't a word.
    pub fn from_request(id: &str, body: &Value) -> Option<(Self, i64)> {
        let word: Self = serde_json::from_value(body.clone()).ok()?;
        let updated_at = body["updatedAt"].as_i64().filter(|at| *at > 0)?;
        (valid_id(id) && word.valid()).then_some((word, updated_at))
    }
}

const SAVE: &str = "INSERT INTO words(book_key,id,value,updated_at) VALUES (?1,?2,?3,?4)
     ON CONFLICT(book_key,id) DO UPDATE SET value=excluded.value,updated_at=excluded.updated_at
     WHERE words.updated_at < excluded.updated_at";

impl Quotes {
    /// The kept words of the books here, newest first.
    pub fn list_words(&self, books: &[Book]) -> Result<Value, String> {
        let books: HashMap<String, &Book> = books.iter().map(|book| (book_key(book), book)).collect();
        let mut words: Vec<(Value, i64)> = self
            .words_snapshot()?
            .into_iter()
            .filter(|row| !row.word.deleted)
            .filter_map(|row| {
                let book = books.get(&row.key)?;
                let at = row.word.created_at;
                let value = json!({"bookId": book.id, "bookTitle": book.title, "id": row.id, "updatedAt": row.updated_at, "value": row.word});
                Some((value, at))
            })
            .collect();
        words.sort_by_key(|(_, at)| std::cmp::Reverse(*at));
        Ok(words.into_iter().map(|(value, _)| value).collect())
    }

    /// Saves a word, or its deletion. An older change than the one here is
    /// ignored.
    pub fn save_word(&self, book: &Book, id: &str, word: &Word, updated_at: i64) -> Result<(), String> {
        let key = book_key(book);
        let word = if word.deleted { &Word { deleted: true, ..Word::default() } } else { word };
        let value = serde_json::to_string(word).map_err(|_| UNAVAILABLE)?;
        let mut slot = self.lock()?;
        let tx = slot.as_mut().unwrap().transaction().map_err(|_| UNAVAILABLE)?;
        register(&tx, &key, &book.title, book.kind.format()).map_err(|_| UNAVAILABLE)?;
        tx.execute(SAVE, params![key, id, value, updated_at]).map_err(|_| UNAVAILABLE)?;
        tx.commit().map_err(|_| UNAVAILABLE.into())
    }

    pub fn words_snapshot(&self) -> Result<Vec<WordBackup>, String> {
        let slot = self.lock()?;
        let mut statement = slot
            .as_ref()
            .unwrap()
            .prepare(
                "SELECT w.book_key,b.title,b.format,w.id,w.updated_at,w.value
             FROM words w JOIN books b ON b.key=w.book_key ORDER BY w.book_key,w.id",
            )
            .map_err(|_| UNAVAILABLE)?;
        statement
            .query_map([], |row| {
                let value: String = row.get(5)?;
                Ok(WordBackup {
                    key: row.get(0)?,
                    title: row.get(1)?,
                    format: row.get(2)?,
                    id: row.get(3)?,
                    updated_at: row.get(4)?,
                    word: serde_json::from_str(&value).map_err(|error| {
                        rusqlite::Error::FromSqlConversionFailure(5, rusqlite::types::Type::Text, Box::new(error))
                    })?,
                })
            })
            .map_err(|_| UNAVAILABLE)?
            .collect::<rusqlite::Result<Vec<_>>>()
            .map_err(|_| UNAVAILABLE.into())
    }

    pub fn validate_words_backup(rows: &[WordBackup]) -> Result<(), String> {
        let valid = rows.iter().all(|row| {
            matches!(row.format.as_str(), "epub" | "pdf" | "cbz")
                && row
                    .key
                    .strip_prefix(&format!("{}:", row.format))
                    .is_some_and(|key| key.len() <= 128 && valid_id_long(key))
                && row.title.len() <= 16_000
                && valid_id(&row.id)
                && row.updated_at > 0
                && row.word.valid()
        });
        if valid { Ok(()) } else { Err("This backup contains an invalid kept word.".into()) }
    }

    pub fn restore_words(&self, rows: Vec<WordBackup>) -> Result<(), String> {
        let mut slot = self.lock()?;
        let tx = slot.as_mut().unwrap().transaction().map_err(|_| UNAVAILABLE)?;
        for row in rows {
            register(&tx, &row.key, &row.title, &row.format).map_err(|_| UNAVAILABLE)?;
            let value = serde_json::to_string(&row.word).map_err(|_| UNAVAILABLE)?;
            tx.execute(SAVE, params![row.key, row.id, value, row.updated_at]).map_err(|_| UNAVAILABLE)?;
        }
        tx.commit().map_err(|_| UNAVAILABLE.into())
    }
}

fn valid_id_long(key: &str) -> bool {
    !key.is_empty() && key.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}
