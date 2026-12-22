-- foreign_keys: off
-- A book someone stopped reading (backlog B10.8). SQLite can't change a CHECK
-- constraint in place, so both tables are rebuilt.
CREATE TABLE user_books_new (
    user_id              INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    book_id              TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    status               TEXT CHECK (status IN ('reading', 'want', 'finished', 'stopped')),
    locator              TEXT,                       -- Readium Locator JSON
    total_progression    REAL NOT NULL DEFAULT 0,
    progress_updated_at  INTEGER,
    last_opened_at       INTEGER,
    status_updated_at    INTEGER NOT NULL DEFAULT 0,
    opened_updated_at    INTEGER NOT NULL DEFAULT 0,
    progress_received_at INTEGER NOT NULL DEFAULT 0,
    progress_device_id   INTEGER NOT NULL DEFAULT 0,
    progress_device_name TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (user_id, book_id)
);
INSERT INTO user_books_new (user_id, book_id, status, locator, total_progression, progress_updated_at, last_opened_at,
    status_updated_at, opened_updated_at, progress_received_at, progress_device_id, progress_device_name)
SELECT user_id, book_id, status, locator, total_progression, progress_updated_at, last_opened_at,
    status_updated_at, opened_updated_at, progress_received_at, progress_device_id, progress_device_name FROM user_books;
DROP TABLE user_books;
ALTER TABLE user_books_new RENAME TO user_books;
CREATE INDEX user_books_opened ON user_books (user_id, last_opened_at);

-- Two more kinds of synced item: a 'review' (a rating and private notes, one per
-- book) and a 'reading' (one time through a book, with its dates).
CREATE TABLE sync_items_new (
    seq        INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    book_id    TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    kind       TEXT NOT NULL CHECK (kind IN ('book', 'highlight', 'collection', 'mark', 'word', 'review', 'reading')),
    item_id    TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    payload    TEXT NOT NULL,
    UNIQUE (user_id, book_id, kind, item_id)
);
INSERT INTO sync_items_new (seq, user_id, book_id, kind, item_id, updated_at, payload)
SELECT seq, user_id, book_id, kind, item_id, updated_at, payload FROM sync_items;
INSERT INTO sqlite_sequence (name, seq)
SELECT 'sync_items_new', 0 WHERE NOT EXISTS (SELECT 1 FROM sqlite_sequence WHERE name = 'sync_items_new');
UPDATE sqlite_sequence SET seq = max(seq, COALESCE((SELECT seq FROM sqlite_sequence WHERE name = 'sync_items'), 0))
WHERE name = 'sync_items_new';
DROP TABLE sync_items;
ALTER TABLE sync_items_new RENAME TO sync_items;
CREATE INDEX sync_items_cursor ON sync_items (user_id, seq);
CREATE INDEX sync_items_book ON sync_items (book_id);
-- Books finished before the diary existed keep the day they were marked finished.
INSERT INTO sync_items (user_id, book_id, kind, item_id, updated_at, payload)
SELECT user_id, book_id, 'reading', 'before-diary', status_updated_at, json_object('deleted', json('false'), 'finishedAt', status_updated_at)
FROM user_books WHERE status = 'finished' AND status_updated_at > 0 AND (last_opened_at IS NOT NULL OR total_progression > 0);

-- What a reader keeps that isn't about one book: saved filters, the home page's
-- shelves, the order of collections and a yearly goal. The newest edit wins.
CREATE TABLE user_items (
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind       TEXT NOT NULL,
    item_id    TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    payload    TEXT NOT NULL,
    PRIMARY KEY (user_id, kind, item_id)
) WITHOUT ROWID;

-- Time spent reading (B10.9), private to each reader. day is the reader's own day.
-- A session outlives its book, so the totals stay right.
CREATE TABLE reading_sessions (
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    session_id TEXT NOT NULL,
    book_id    TEXT REFERENCES books(id) ON DELETE SET NULL,
    day        TEXT NOT NULL,
    seconds    INTEGER NOT NULL,
    pages      INTEGER NOT NULL,
    PRIMARY KEY (user_id, session_id)
) WITHOUT ROWID;
CREATE INDEX reading_sessions_day ON reading_sessions (user_id, day);
CREATE INDEX reading_sessions_book ON reading_sessions (book_id);

-- Reading lists (B10.6). An entry without a book keeps what the list said it is.
CREATE TABLE reading_lists (
    id          TEXT PRIMARY KEY,
    user_id     INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name        TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    shared      INTEGER NOT NULL DEFAULT 0,
    created_at  INTEGER NOT NULL,
    updated_at  INTEGER NOT NULL
) WITHOUT ROWID;
CREATE INDEX reading_lists_user ON reading_lists (user_id);
CREATE TABLE reading_list_entries (
    list_id TEXT NOT NULL REFERENCES reading_lists(id) ON DELETE CASCADE,
    pos     INTEGER NOT NULL,
    book_id TEXT REFERENCES books(id) ON DELETE SET NULL,
    series  TEXT NOT NULL DEFAULT '',
    number  TEXT NOT NULL DEFAULT '',
    volume  TEXT NOT NULL DEFAULT '',
    year    TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (list_id, pos)
) WITHOUT ROWID;
CREATE INDEX reading_list_entries_book ON reading_list_entries (book_id);

-- When a reader last looked at a series, so later books are marked new (B10.14).
CREATE TABLE series_seen (
    user_id   INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    series_id TEXT NOT NULL REFERENCES series(id) ON DELETE CASCADE,
    seen_at   INTEGER NOT NULL,
    PRIMARY KEY (user_id, series_id)
) WITHOUT ROWID;

-- What an admin set up in the browser: online sources and where to send notices.
CREATE TABLE server_settings (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
) WITHOUT ROWID;
