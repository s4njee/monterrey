-- Other servers' catalogs, which readers browse through this one (backlog B13.9).
CREATE TABLE catalogs (
    id       TEXT PRIMARY KEY,
    name     TEXT NOT NULL,
    url      TEXT NOT NULL,             -- may hold a key, as Kavita's does; never sent to readers
    username TEXT NOT NULL DEFAULT '',
    sign_in  TEXT NOT NULL DEFAULT '',  -- password, token, oauth, or '' for none
    secret   TEXT NOT NULL DEFAULT '',  -- the password, the token, or OAuth's tokens as JSON
    search   TEXT NOT NULL DEFAULT '',  -- a template for a catalog that doesn't offer a working one
    shared   INTEGER NOT NULL DEFAULT 1, -- whether readers see it, or only admins
    seal     BLOB NOT NULL,             -- encrypts the links readers get
    added_at INTEGER NOT NULL
) WITHOUT ROWID;
