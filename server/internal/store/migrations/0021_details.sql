-- Details an admin edited (backlog B10.4). Each field is locked: a scan that finds
-- something else keeps it as original, which comes back when the field is unlocked.
CREATE TABLE book_edits (
    book_id   TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    field     TEXT NOT NULL,
    value     TEXT NOT NULL, -- JSON
    original  TEXT NOT NULL, -- JSON
    edited_at INTEGER NOT NULL,
    PRIMARY KEY (book_id, field)
) WITHOUT ROWID;

-- Who made each book and what it's about, to browse and filter by (B10.5).
CREATE TABLE book_terms (
    book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    role    TEXT NOT NULL, -- author, artist, crew, genre, tag, publisher, character, team, arc
    name    TEXT NOT NULL COLLATE NOCASE,
    PRIMARY KEY (book_id, role, name)
) WITHOUT ROWID;
CREATE INDEX book_terms_name ON book_terms (role, name);
-- EPUBs and comics are read again for theirs; PDFs only have what's here already.
INSERT OR IGNORE INTO book_terms (book_id, role, name)
SELECT b.id, 'author', json_extract(a.value, '$.name') FROM books b, json_each(b.authors) a
WHERE json_extract(a.value, '$.name') <> '';
INSERT OR IGNORE INTO book_terms (book_id, role, name)
SELECT id, 'publisher', publisher FROM books WHERE COALESCE(publisher, '') <> '';

-- A book kept out of every list, for one in a folder the server can't change (B10.12).
ALTER TABLE books ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0;
-- An admin's choice between copies (B10.11): the book listed instead of this one, or ''
-- when this one is listed whatever a scan thinks.
CREATE TABLE duplicate_choices (
    book_id  TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
    shown_as TEXT NOT NULL
) WITHOUT ROWID;
