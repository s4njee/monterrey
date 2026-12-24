-- Private books and libraries (backlog B14.10): left out of what a reader browses until they
-- unlock them with their PIN. private_pin is its hash; NULL while the reader doesn't use this.
ALTER TABLE users ADD COLUMN private_pin TEXT;

CREATE TABLE private_books (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    PRIMARY KEY (user_id, book_id)
) WITHOUT ROWID;

CREATE TABLE private_libraries (
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    library_id INTEGER NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    PRIMARY KEY (user_id, library_id)
) WITHOUT ROWID;
