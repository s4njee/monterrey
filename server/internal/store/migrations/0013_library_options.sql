-- Kavita-style library settings, set in Admin.
-- formats: the formats the library lists, comma-separated ('' lists every format).
-- exclude: patterns of files and folders the scan skips, one a line.
-- watch: whether file changes start a scan (periodic scans run either way).
-- on_home: whether the library's books are on Home's shelf.
-- in_search: whether a search across every library looks in it.
ALTER TABLE libraries ADD COLUMN formats TEXT NOT NULL DEFAULT '';
ALTER TABLE libraries ADD COLUMN exclude TEXT NOT NULL DEFAULT '';
ALTER TABLE libraries ADD COLUMN watch INTEGER NOT NULL DEFAULT 1;
ALTER TABLE libraries ADD COLUMN on_home INTEGER NOT NULL DEFAULT 1;
ALTER TABLE libraries ADD COLUMN in_search INTEGER NOT NULL DEFAULT 1;
