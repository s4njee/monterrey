-- How an EPUB is laid out (backlog F1.2): "reflowable" text, or "fixed" pages
-- (pre-paginated picture books, cookbooks and manga). Comics and PDFs are
-- reflowable here only by default: readers go by their format.
ALTER TABLE books ADD COLUMN layout TEXT NOT NULL DEFAULT 'reflowable'
    CHECK (layout IN ('reflowable', 'fixed'));
