-- foreign_keys: off
-- More comic containers (backlog B8.6): CB7 (7-Zip), CBT (TAR) and a folder of
-- images, read as a comic in a Comics or Manga library. The books table is
-- rebuilt to change its format CHECK constraint; every column is kept.
CREATE TABLE books_new (
    id                 TEXT PRIMARY KEY,
    library_id         INTEGER NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    rel_path           TEXT NOT NULL,
    format             TEXT NOT NULL CHECK (format IN ('epub', 'pdf', 'cbz', 'cbr', 'cb7', 'cbt', 'images')),
    size               INTEGER NOT NULL,
    mtime              INTEGER NOT NULL,
    fingerprint        TEXT NOT NULL,
    title              TEXT NOT NULL,
    sort_title         TEXT NOT NULL,
    subtitle           TEXT,
    authors            TEXT NOT NULL DEFAULT '[]',
    sort_author        TEXT NOT NULL DEFAULT '',
    series             TEXT,
    series_index       REAL,
    year               INTEGER,
    language           TEXT,
    description        TEXT,
    publisher          TEXT,
    identifiers        TEXT NOT NULL DEFAULT '[]',
    page_count         INTEGER NOT NULL DEFAULT 0, -- EPUB: Readium positions; comics and PDF: pages
    print_page_count   INTEGER,
    word_count         INTEGER NOT NULL DEFAULT 0,
    -- 'ltr' or 'rtl' when the file says; '' for a comic whose file doesn't (B8.5)
    reading_direction  TEXT NOT NULL DEFAULT 'ltr',
    toc                TEXT NOT NULL DEFAULT '[]', -- for a comic, its chapters (B8.12)
    spine              TEXT NOT NULL DEFAULT '[]', -- JSON [{href, positions, words}] (EPUB; PDF: one item)
    pages              TEXT NOT NULL DEFAULT '[]',
    has_cover          INTEGER NOT NULL DEFAULT 0,
    added_at           INTEGER NOT NULL,
    updated_at         INTEGER NOT NULL,
    missing_since      INTEGER,
    extract_version    INTEGER NOT NULL DEFAULT 1,
    layout             TEXT NOT NULL DEFAULT 'reflowable' CHECK (layout IN ('reflowable', 'fixed')),
    part               TEXT NOT NULL DEFAULT '', -- the issue folder inside a comic archive that holds several issues
    month              INTEGER, -- cover month (1-12), with year
    -- Where a comic's date came from: 'info' (ComicInfo.xml), 'name' (a YYYYMM prefix or a
    -- date in its name), 'year' (only a year in brackets), 'hint' (a chronology name or
    -- folder), 'series' (the series' nearest dated issue), or '' (undated).
    date_source        TEXT NOT NULL DEFAULT '',
    duplicate_of       TEXT, -- the book listed instead of this copy of the same issue (C2.3)
    credits            TEXT NOT NULL DEFAULT '{}', -- a comic's people and tags from ComicInfo (B8.13)
    UNIQUE (library_id, rel_path, part)
);
INSERT INTO books_new (id, library_id, rel_path, format, size, mtime, fingerprint, title, sort_title, subtitle,
    authors, sort_author, series, series_index, year, language, description, publisher, identifiers, page_count,
    print_page_count, word_count, reading_direction, toc, spine, pages, has_cover, added_at, updated_at,
    missing_since, extract_version, layout, part, month, date_source, duplicate_of, credits)
SELECT id, library_id, rel_path, format, size, mtime, fingerprint, title, sort_title, subtitle,
    authors, sort_author, series, series_index, year, language, description, publisher, identifiers, page_count,
    print_page_count, word_count, reading_direction, toc, spine, pages, has_cover, added_at, updated_at,
    missing_since, extract_version, layout, part, month, date_source, duplicate_of, credits
FROM books;
DROP TABLE books;
ALTER TABLE books_new RENAME TO books;
CREATE INDEX books_fingerprint ON books (fingerprint);
CREATE INDEX books_added ON books (added_at);
-- Comics that are re-dated after each scan.
CREATE INDEX books_comics ON books (library_id, format) WHERE format IN ('cbz', 'cbr', 'cb7', 'cbt', 'images');
