-- Libraries set up in the browser (backlog-server.md SRV-2) and kinds of library (SRV-8).
-- source: 'env' for MONTERREY_LIBRARIES (folders and name fixed there), 'web' for libraries
-- added in Admin. kind sets reading defaults: a Manga library's comics read right to left.
-- removed_at hides a library removed in Admin; its books are kept, marked missing, so
-- adding the same folder again brings back everyone's reading history.
ALTER TABLE libraries ADD COLUMN source TEXT NOT NULL DEFAULT 'env' CHECK (source IN ('env', 'web'));
ALTER TABLE libraries ADD COLUMN kind TEXT NOT NULL DEFAULT 'books' CHECK (kind IN ('books', 'comics', 'manga'));
ALTER TABLE libraries ADD COLUMN removed_at INTEGER;
