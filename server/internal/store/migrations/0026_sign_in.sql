-- Codes from an authenticator app, and single sign-on (backlog B14.3).
ALTER TABLE users ADD COLUMN totp_secret TEXT;                       -- NULL: off
ALTER TABLE users ADD COLUMN totp_step INTEGER NOT NULL DEFAULT 0;   -- the last code used, so none works twice

-- Each works once, instead of a code. Only digests are kept.
CREATE TABLE recovery_codes (
    user_id   INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    code_hash TEXT NOT NULL,
    PRIMARY KEY (user_id, code_hash)
) WITHOUT ROWID;

-- Accounts at an OpenID Connect provider that sign in as a reader here.
CREATE TABLE identities (
    id         INTEGER PRIMARY KEY,
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    issuer     TEXT NOT NULL,
    subject    TEXT NOT NULL,             -- the provider's own id for them
    name       TEXT NOT NULL DEFAULT '',  -- to show in Account
    created_at INTEGER NOT NULL,
    UNIQUE (issuer, subject)
);
CREATE INDEX identities_user ON identities(user_id);
