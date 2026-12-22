-- Links that let a reader choose their own password (backlog B11.7). Only a digest is
-- kept, as for tokens. A reader has one at a time, and it works once.
CREATE TABLE invites (
    user_id    INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    token_hash TEXT NOT NULL UNIQUE,
    expires_at INTEGER NOT NULL
);
