-- foreign_keys: off
-- Bookmarks and page notes sync (PR-8) as a new kind of item. SQLite can't change
-- a CHECK constraint in place, so the table is rebuilt with the same columns and
-- indexes. The sequence carries over, so no device's cursor is ever ahead of it.
CREATE TABLE sync_items_new (
    seq        INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    book_id    TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    kind       TEXT NOT NULL CHECK (kind IN ('book', 'highlight', 'collection', 'mark')),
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
