-- The Manga page (B9.6): the series each reader follows, and the country they
-- chose. seen is the newest issue they knew of, so later ones are marked new.
CREATE TABLE manga_follows (
    user_id     INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    series      TEXT NOT NULL,
    seen        INTEGER NOT NULL DEFAULT 0,
    followed_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, series)
) WITHOUT ROWID;
ALTER TABLE users ADD COLUMN manga_country TEXT NOT NULL DEFAULT '';
