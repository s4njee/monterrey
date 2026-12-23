-- Finished volumes sent to AniList (backlog B12.8), for readers who gave it a token and
-- only for the series each of them chose.
CREATE TABLE trackers (
    user_id    INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    token      TEXT NOT NULL,
    name       TEXT NOT NULL,              -- theirs at AniList
    expires_at INTEGER NOT NULL DEFAULT 0, -- Unix seconds, 0 when unknown
    refused    INTEGER NOT NULL DEFAULT 0  -- 1 once AniList stopped taking the token
);
CREATE TABLE tracked_series (
    user_id   INTEGER NOT NULL REFERENCES trackers(user_id) ON DELETE CASCADE,
    series_id TEXT NOT NULL REFERENCES series(id) ON DELETE CASCADE,
    media_id  INTEGER NOT NULL,
    title     TEXT NOT NULL,
    page      TEXT NOT NULL,
    volumes   INTEGER NOT NULL DEFAULT 0,  -- the last sent
    chapters  INTEGER NOT NULL DEFAULT 0,
    sent_at   INTEGER NOT NULL DEFAULT 0,
    due       INTEGER NOT NULL DEFAULT 0,  -- when to send next, in Unix seconds; 0 when it's all sent
    error     TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (user_id, series_id)
) WITHOUT ROWID;
CREATE INDEX tracked_series_due ON tracked_series (due) WHERE due > 0;
