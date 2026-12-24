package main

import (
	"bytes"
	"context"
	"database/sql"
	"log/slog"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"monterrey/server/internal/backup"
	"monterrey/server/internal/store"
)

const oldSchema = 31

// oldDatabase makes the database a server that knew schemas up to oldSchema had, with one
// reader in it, and runs the extra statements.
func oldDatabase(t *testing.T, dataDir string, extra ...string) {
	t.Helper()
	db, err := sql.Open("sqlite", "file:"+filepath.Join(dataDir, "monterrey.db")+"?_pragma=journal_mode(WAL)")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	run := func(q string, args ...any) {
		t.Helper()
		if _, err := db.Exec(q, args...); err != nil {
			t.Fatalf("%.60s: %v", q, err)
		}
	}
	run(`CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL)`)
	files, _ := filepath.Glob("../../internal/store/migrations/*.sql")
	for _, f := range files {
		version, _ := strconv.Atoi(filepath.Base(f)[:4])
		if version > oldSchema {
			break
		}
		body, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		run(string(body))
		run(`INSERT INTO schema_migrations (version, applied_at) VALUES (?, 0)`, version)
	}
	run(`INSERT INTO users (username, password_hash, is_admin, created_at) VALUES ('ada', 'x', 1, 0)`)
	run(`INSERT INTO server_settings (key, value) VALUES (?, '1.0.0'), (?, 'the-history')`, versionSetting, store.HistoryKey)
	for _, q := range extra {
		run(q)
	}
}

func backups(t *testing.T, dataDir string) []string {
	t.Helper()
	files, _ := filepath.Glob(filepath.Join(dataDir, "backups", "*"))
	return files
}

func TestAnUpdateIsBackedUp(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	oldDatabase(t, dir)
	var logged bytes.Buffer
	log := slog.New(slog.NewTextHandler(&logged, nil))
	st, err := openDatabase(ctx, dir, log)
	if err != nil {
		t.Fatal(err)
	}
	if v, _ := st.SchemaVersion(ctx); v != store.LatestSchema() || st.History != "the-history" {
		t.Fatalf("schema %d, history %q", v, st.History)
	}
	if _, err := st.UserByName(ctx, "ada"); err != nil {
		t.Fatal(err)
	}
	st.Close()
	files := backups(t, dir)
	if len(files) != 1 || !strings.HasSuffix(files[0], "-v31.db") || !strings.Contains(logged.String(), files[0]) ||
		!strings.Contains(logged.String(), "version 1.0.0") {
		t.Fatalf("backups %q, log %s", files, &logged)
	}
	// The copy is what the older server had, and it isn't one of the nightly backups.
	if v, err := backup.Check(ctx, files[0], oldSchema); err != nil || v != oldSchema {
		t.Fatalf("the copy: schema %d, %v", v, err)
	}
	if nightly, _ := backup.List(filepath.Join(dir, "backups")); len(nightly) != 0 {
		t.Fatalf("nightly backups = %+v", nightly)
	}
	// Starting again changes nothing, and a new database needs no copy.
	for _, d := range []string{dir, t.TempDir()} {
		before := len(backups(t, d))
		if st, err = openDatabase(ctx, d, log); err != nil {
			t.Fatal(err)
		}
		st.Close()
		if n := len(backups(t, d)); n != before {
			t.Fatalf("%d backups, then %d", before, n)
		}
	}
}

func TestAFailedUpdateChangesNothing(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	// 32 works and 33 doesn't, so the update stops half way.
	oldDatabase(t, dir, `CREATE TABLE trackers (x)`)
	for range 2 { // and again when the container restarts
		_, err := openDatabase(ctx, dir, slog.New(slog.DiscardHandler))
		if err == nil || !strings.Contains(err.Error(), "as it was") || !strings.Contains(err.Error(), "version 1.0.0") {
			t.Fatalf("err = %v", err)
		}
		dbPath := filepath.Join(dir, "monterrey.db")
		if v, err := backup.Check(ctx, dbPath, oldSchema); err != nil || v != oldSchema {
			t.Fatalf("after a failed update: schema %d, %v", v, err)
		}
		db, _ := sql.Open("sqlite", "file:"+dbPath+"?mode=ro")
		var user, history string
		err = db.QueryRow(`SELECT (SELECT username FROM users), (SELECT value FROM server_settings WHERE key = ?)`, store.HistoryKey).Scan(&user, &history)
		db.Close()
		if err != nil || user != "ada" || history != "the-history" {
			t.Fatalf("user %q, history %q, %v", user, history, err)
		}
	}
}

func TestNoUpdateWithoutABackup(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	oldDatabase(t, dir)
	if err := os.WriteFile(filepath.Join(dir, "backups"), nil, 0o644); err != nil { // not a folder
		t.Fatal(err)
	}
	if _, err := openDatabase(ctx, dir, slog.New(slog.DiscardHandler)); err == nil || !strings.Contains(err.Error(), "Nothing was changed") {
		t.Fatalf("err = %v", err)
	}
	if v, err := backup.Check(ctx, filepath.Join(dir, "monterrey.db"), oldSchema); err != nil || v != oldSchema {
		t.Fatalf("schema %d, %v", v, err)
	}
}

func TestAnOlderServerSaysHowToGoBack(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	oldDatabase(t, dir)
	st, err := openDatabase(ctx, dir, slog.New(slog.DiscardHandler))
	if err != nil {
		t.Fatal(err)
	}
	// As if a newer server had changed it since.
	if _, err := st.DB.Exec(`INSERT INTO schema_migrations (version, applied_at) VALUES (9999, 0)`); err != nil {
		t.Fatal(err)
	}
	st.Close()
	_, err = openDatabase(ctx, dir, slog.New(slog.DiscardHandler))
	if err == nil || !strings.Contains(err.Error(), "monterrey restore "+backups(t, dir)[0]) {
		t.Fatalf("err = %v", err)
	}
}
