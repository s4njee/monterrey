-- Each library's own scan interval (backlog B14.1), in seconds: -1 follows
-- MONTERREY_SCAN_INTERVAL, 0 scans only when asked or when files change.
ALTER TABLE libraries ADD COLUMN scan_interval INTEGER NOT NULL DEFAULT -1;

-- The last run of each of the server's tasks, for Admin's Tasks page.
CREATE TABLE task_runs (
    task       TEXT PRIMARY KEY,   -- "backup", "covers", "search", "scan:<library id>"
    started_at INTEGER NOT NULL,   -- Unix seconds
    took_ms    INTEGER NOT NULL,
    error      TEXT NOT NULL DEFAULT ''
);
