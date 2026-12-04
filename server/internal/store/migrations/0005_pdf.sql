-- foreign_keys: off
-- PDFs join EPUB and CBZ (backlog F1.1). SQLite can't change a CHECK constraint
-- in place, so the books table is rebuilt with the same columns and indexes.
-- A PDF stores one spine item whose positions are its pages, so contents
-- entries and reading positions work as they do for EPUBs.
CREATE TABLE books_new (
    id                 TEXT PRIMARY KEY,
    library_id         INTEGER NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    rel_path           TEXT NOT NULL,
    format             TEXT NOT NULL CHECK (format IN ('epub', 'cbz', 'pdf')),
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
    page_count         INTEGER NOT NULL DEFAULT 0, -- EPUB: Readium positions; CBZ and PDF: pages
    print_page_count   INTEGER,
    word_count         INTEGER NOT NULL DEFAULT 0,
    reading_direction  TEXT NOT NULL DEFAULT 'ltr',
    toc                TEXT NOT NULL DEFAULT '[]',
    spine              TEXT NOT NULL DEFAULT '[]', -- JSON [{href, positions, words}] (EPUB; PDF: one item)
    pages              TEXT NOT NULL DEFAULT '[]',
    has_cover          INTEGER NOT NULL DEFAULT 0,
    added_at           INTEGER NOT NULL,
    updated_at         INTEGER NOT NULL,
    missing_since      INTEGER,
    extract_version    INTEGER NOT NULL DEFAULT 1,
    UNIQUE (library_id, rel_path)
);
INSERT INTO books_new (id, library_id, rel_path, format, size, mtime, fingerprint, title, sort_title, subtitle,
    authors, sort_author, series, series_index, year, language, description, publisher, identifiers, page_count,
    print_page_count, word_count, reading_direction, toc, spine, pages, has_cover, added_at, updated_at,
    missing_since, extract_version)
SELECT id, library_id, rel_path, format, size, mtime, fingerprint, title, sort_title, subtitle,
    authors, sort_author, series, series_index, year, language, description, publisher, identifiers, page_count,
    print_page_count, word_count, reading_direction, toc, spine, pages, has_cover, added_at, updated_at,
    missing_since, extract_version
FROM books;
DROP TABLE books;
ALTER TABLE books_new RENAME TO books;
CREATE INDEX books_fingerprint ON books (fingerprint);
CREATE INDEX books_added ON books (added_at);
