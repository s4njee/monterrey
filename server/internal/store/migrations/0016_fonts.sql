-- Fonts an admin uploads for everyone on the server (backlog B3.9). The file
-- is kept in the database, so backups carry it. id is a content hash.
CREATE TABLE fonts (
    id         TEXT PRIMARY KEY,
    family     TEXT NOT NULL,
    format     TEXT NOT NULL CHECK (format IN ('ttf', 'otf', 'woff2')),
    size       INTEGER NOT NULL,
    data       BLOB NOT NULL,
    created_at INTEGER NOT NULL
);
