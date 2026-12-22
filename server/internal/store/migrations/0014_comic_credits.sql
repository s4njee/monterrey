-- A comic's people, characters, story arcs and tags from ComicInfo.xml, as a
-- JSON object (backlog B8.13). '{}' when the file has none.
ALTER TABLE books ADD COLUMN credits TEXT NOT NULL DEFAULT '{}';
