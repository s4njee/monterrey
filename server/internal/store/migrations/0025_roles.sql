-- What a reader may do and see besides their libraries (backlog B14.2). Admins may do
-- and see everything; their columns are kept that way.
ALTER TABLE users ADD COLUMN can_download INTEGER NOT NULL DEFAULT 1;
ALTER TABLE users ADD COLUMN can_upload INTEGER NOT NULL DEFAULT 0;
ALTER TABLE users ADD COLUMN can_edit INTEGER NOT NULL DEFAULT 0;
ALTER TABLE users ADD COLUMN max_age INTEGER;                          -- NULL: any age rating
ALTER TABLE users ADD COLUMN hide_unrated INTEGER NOT NULL DEFAULT 1;  -- only with max_age

-- The youngest age a book's rating is for; NULL when it has none that's understood.
-- The server fills it in from credits right after this migration.
ALTER TABLE books ADD COLUMN min_age INTEGER;

-- An invite can now make a new reader, not just let one choose a password.
CREATE TABLE new_invites (
    id         INTEGER PRIMARY KEY,
    token_hash TEXT NOT NULL UNIQUE,
    user_id    INTEGER UNIQUE REFERENCES users(id) ON DELETE CASCADE, -- NULL: a new reader
    note       TEXT NOT NULL DEFAULT '',    -- who it's for, for admins
    access     TEXT NOT NULL DEFAULT '{}',  -- JSON: what the new reader may do and see
    created_at INTEGER NOT NULL DEFAULT 0,
    expires_at INTEGER NOT NULL
);
INSERT INTO new_invites (token_hash, user_id, expires_at) SELECT token_hash, user_id, expires_at FROM invites;
DROP TABLE invites;
ALTER TABLE new_invites RENAME TO invites;
