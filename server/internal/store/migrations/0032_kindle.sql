-- Where each reader's books are sent (backlog B12.3).
CREATE TABLE kindles (
    user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    address TEXT NOT NULL
);
