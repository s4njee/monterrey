-- The app's local database as v1.0.0-rc.1 made it (schema 3), with one of each
-- record. upgrade_test.dart opens it with today's code: a migration must keep all of it.
-- Account e9a3f1ead49779cbafebe9c6c5b6572c4536f0928ae56302497ace9b05afd61b is sha256('http://192.168.1.10:8080|1').
PRAGMA user_version = 3;
CREATE TABLE downloads (
          account TEXT NOT NULL, id TEXT NOT NULL, book TEXT NOT NULL,
          PRIMARY KEY (account, id)
        );
CREATE TABLE reading_state (
          account TEXT NOT NULL, id TEXT NOT NULL,
          opened INTEGER, locator TEXT, progress REAL, status TEXT, progress_clock INTEGER,
          PRIMARY KEY (account, id)
        );
CREATE TABLE settings (
          account TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL,
          PRIMARY KEY (account, key)
        );
CREATE TABLE sync_outbox (
        account TEXT NOT NULL, kind TEXT NOT NULL, book_id TEXT NOT NULL,
        item_id TEXT NOT NULL, updated_at INTEGER NOT NULL, payload TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0, retry_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (account, kind, book_id, item_id)
      );
CREATE TABLE sync_cache (
        account TEXT NOT NULL, kind TEXT NOT NULL, book_id TEXT NOT NULL,
        item_id TEXT NOT NULL, seq INTEGER NOT NULL,
        updated_at INTEGER NOT NULL, payload TEXT NOT NULL,
        PRIMARY KEY (account, kind, book_id, item_id)
      );
CREATE TABLE reading_marks (
      account TEXT NOT NULL, book_id TEXT NOT NULL, kind TEXT NOT NULL,
      id TEXT NOT NULL, locator TEXT NOT NULL, note TEXT NOT NULL,
      created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
      PRIMARY KEY (account, book_id, kind, id)
    );
INSERT INTO downloads VALUES ('e9a3f1ead49779cbafebe9c6c5b6572c4536f0928ae56302497ace9b05afd61b', 'b1', '{"id":"b1","title":"A Downloaded Book","format":"epub","file":{"size":11}}');
INSERT INTO reading_state VALUES ('e9a3f1ead49779cbafebe9c6c5b6572c4536f0928ae56302497ace9b05afd61b', 'b1', 1765000000000, '{"href":"ch2.xhtml","type":"application/xhtml+xml","locations":{"progression":0.5,"totalProgression":0.42}}', 0.42, 'reading', 1765000001000);
INSERT INTO settings VALUES ('e9a3f1ead49779cbafebe9c6c5b6572c4536f0928ae56302497ace9b05afd61b', 'theme', 'dark');
INSERT INTO settings VALUES ('e9a3f1ead49779cbafebe9c6c5b6572c4536f0928ae56302497ace9b05afd61b', 'epub.pages', 'two');
INSERT INTO sync_outbox VALUES ('e9a3f1ead49779cbafebe9c6c5b6572c4536f0928ae56302497ace9b05afd61b', 'highlight', 'b1', 'h1', 1765000002000, '{"id":"h1","bookId":"b1","color":"yellow","text":"an unsent highlight","locator":{"href":"ch2.xhtml","type":"application/xhtml+xml"},"updatedAt":1765000002000}', 0, 0);
INSERT INTO sync_cache VALUES ('e9a3f1ead49779cbafebe9c6c5b6572c4536f0928ae56302497ace9b05afd61b', 'progress', 'b1', '', 12, 1765000000500, '{"bookId":"b1","locator":{"href":"ch1.xhtml","type":"application/xhtml+xml"},"totalProgression":0.1,"updatedAt":1765000000500,"deviceName":"Desk"}');
INSERT INTO reading_marks VALUES ('e9a3f1ead49779cbafebe9c6c5b6572c4536f0928ae56302497ace9b05afd61b', 'b1', 'bookmark', 'm1', '{"href":"ch2.xhtml","type":"application/xhtml+xml","locations":{"progression":0.5}}', '', 1765000003000, 1765000003000);
