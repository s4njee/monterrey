-- Tokens for scripts (backlog B14.5) add two scopes: 'read', and 'write' which may also make
-- changes. SQLite can't change a column's check, so the table is made again. Nothing refers to it.
CREATE TABLE tokens_new (
    id                 INTEGER PRIMARY KEY,
    user_id            INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind               TEXT NOT NULL CHECK (kind IN ('device', 'session')),
    token_hash         TEXT NOT NULL UNIQUE,
    name               TEXT NOT NULL DEFAULT '',
    platform           TEXT NOT NULL DEFAULT '',
    created_at         INTEGER NOT NULL,
    last_used_at       INTEGER,
    expires_at         INTEGER,
    revoked_at         INTEGER,
    scope              TEXT NOT NULL DEFAULT '' CHECK (scope IN ('', 'opds', 'read', 'write'))
);
INSERT INTO tokens_new (id, user_id, kind, token_hash, name, platform, created_at, last_used_at, expires_at, revoked_at, scope)
    SELECT id, user_id, kind, token_hash, name, platform, created_at, last_used_at, expires_at, revoked_at, scope FROM tokens;
DROP TABLE tokens;
ALTER TABLE tokens_new RENAME TO tokens;
CREATE INDEX tokens_user ON tokens (user_id);
