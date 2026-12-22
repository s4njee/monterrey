-- Text recognised on scanned PDFs (B6.8). It's kept apart from the text a file
-- has, so a rescan keeps it and it can be deleted.
CREATE TABLE recognitions (
    book_id     TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
    fingerprint TEXT NOT NULL,
    language    TEXT NOT NULL,
    state       TEXT NOT NULL CHECK (state IN ('waiting', 'stopped', 'done', 'failed')),
    page        INTEGER NOT NULL DEFAULT 0, -- the last page looked at
    error       TEXT NOT NULL DEFAULT '',
    updated_at  INTEGER NOT NULL
);
CREATE TABLE recognised_pages (
    book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    page    INTEGER NOT NULL,
    body    TEXT NOT NULL,
    PRIMARY KEY (book_id, page)
) WITHOUT ROWID;
ALTER TABLE book_passages ADD COLUMN recognised INTEGER NOT NULL DEFAULT 0;
