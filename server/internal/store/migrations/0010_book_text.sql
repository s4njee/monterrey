CREATE TABLE book_passages (
    id INTEGER PRIMARY KEY,
    book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    href TEXT NOT NULL,
    position INTEGER NOT NULL,
    positions INTEGER NOT NULL,
    start REAL NOT NULL,
    span REAL NOT NULL,
    body TEXT NOT NULL
);
CREATE INDEX book_passages_book ON book_passages(book_id);

CREATE VIRTUAL TABLE book_text_fts USING fts5(
    body, content='book_passages', content_rowid='id', tokenize='unicode61 remove_diacritics 2'
);
CREATE TRIGGER book_text_insert AFTER INSERT ON book_passages BEGIN
    INSERT INTO book_text_fts(rowid, body) VALUES (new.id, new.body);
END;
CREATE TRIGGER book_text_delete AFTER DELETE ON book_passages BEGIN
    INSERT INTO book_text_fts(book_text_fts, rowid, body) VALUES ('delete', old.id, old.body);
END;
