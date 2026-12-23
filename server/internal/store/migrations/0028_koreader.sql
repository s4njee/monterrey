-- KOReader's progress sync (backlog B12.2). KOReader sends the MD5 of a password, which can't
-- be checked against an account's own, so each reader makes one for it. key_hash is what's
-- stored of that MD5.
CREATE TABLE koreader_keys (
    user_id      INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    key_hash     TEXT NOT NULL,
    created_at   INTEGER NOT NULL,
    last_used_at INTEGER
);
-- The last place KOReader sent for each file, known by the file's own hash: it may be of a
-- book that isn't in a library here, which e-readers can still share between them.
CREATE TABLE koreader_places (
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    document   TEXT NOT NULL,
    progress   TEXT NOT NULL,
    percentage REAL NOT NULL,
    device     TEXT NOT NULL,
    device_id  TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, document)
) WITHOUT ROWID;
