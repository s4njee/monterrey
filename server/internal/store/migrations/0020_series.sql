-- A record for each series (backlog B10.1), one per library. Books are linked to it by
-- their series' name: series_keys holds every name that means this series, written as
-- comics.SeriesKey writes it, so a renamed or merged series still takes in new books.
CREATE TABLE series (
    id           TEXT PRIMARY KEY,
    library_id   INTEGER NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    name         TEXT NOT NULL,
    sort_name    TEXT NOT NULL,
    description  TEXT NOT NULL DEFAULT '', -- '' shows its first book's
    direction    TEXT NOT NULL DEFAULT '' CHECK (direction IN ('', 'ltr', 'rtl')), -- '' follows its books
    cover_book   TEXT,                     -- the book whose cover it shows; NULL is its first
    named        INTEGER NOT NULL DEFAULT 0, -- 1 when an admin chose the name, so scans leave it
    created_at   INTEGER NOT NULL
);
CREATE INDEX series_library ON series (library_id, sort_name);
CREATE TABLE series_keys (
    library_id   INTEGER NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    key          TEXT NOT NULL,
    series_id    TEXT NOT NULL REFERENCES series(id) ON DELETE CASCADE,
    PRIMARY KEY (library_id, key)
);
CREATE INDEX series_keys_series ON series_keys (series_id);

ALTER TABLE books ADD COLUMN series_id TEXT;
-- A volume, a manga chapter, and an annual, one-shot or extra (design/series-names.json).
ALTER TABLE books ADD COLUMN volume REAL;
ALTER TABLE books ADD COLUMN chapter REAL;
ALTER TABLE books ADD COLUMN special INTEGER NOT NULL DEFAULT 0;
-- What the file itself says about its series (comics.Tagged), so its library's rules can
-- be applied again when the library's kind changes.
ALTER TABLE books ADD COLUMN tagged TEXT NOT NULL DEFAULT '{}';
CREATE INDEX books_series ON books (series_id);
