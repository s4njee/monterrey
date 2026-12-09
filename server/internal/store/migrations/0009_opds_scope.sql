-- Restrict an integration token without changing device and session IDs.
ALTER TABLE tokens ADD COLUMN scope TEXT NOT NULL DEFAULT '' CHECK (scope IN ('', 'opds'));
