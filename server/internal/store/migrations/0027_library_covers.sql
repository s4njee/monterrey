-- A library's own cover (backlog B14.11): when its picture was last set, or 0 for none.
ALTER TABLE libraries ADD COLUMN cover_at INTEGER NOT NULL DEFAULT 0;
