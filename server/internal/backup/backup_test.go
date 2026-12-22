package backup

import (
	"context"
	"database/sql"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/store"
)

// openStore makes a real Monterrey database on disk (WAL mode, like the server's).
func openStore(t *testing.T, dir string) *store.Store {
	t.Helper()
	st, err := store.Open(context.Background(), filepath.Join(dir, "monterrey.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	return st
}

func usernames(t *testing.T, file string) []string {
	t.Helper()
	db, err := sql.Open("sqlite", "file:"+file+"?mode=ro")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	rows, err := db.Query(`SELECT username FROM users ORDER BY username`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var u string
		_ = rows.Scan(&u)
		out = append(out, u)
	}
	return out
}

func TestCreateListAndPrune(t *testing.T) {
	ctx := context.Background()
	data := t.TempDir()
	st := openStore(t, data)
	if _, err := st.CreateUser(ctx, "ada", "hash", true); err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(data, "backups")
	start := time.Date(2026, 12, 4, 3, 0, 0, 0, time.UTC)
	for day := range 4 {
		info, err := Create(ctx, st.DB, dir, 3, start.AddDate(0, 0, day))
		if err != nil {
			t.Fatal(err)
		}
		if info.Size == 0 || info.Name != "monterrey-"+start.AddDate(0, 0, day).Format(stamp)+".db" {
			t.Fatalf("backup %d = %+v", day, info)
		}
	}
	// Files that aren't backups are left alone.
	if err := os.WriteFile(filepath.Join(dir, "notes.txt"), []byte("mine"), 0o644); err != nil {
		t.Fatal(err)
	}
	all, err := List(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(all) != 3 || all[0].Name != "monterrey-20261207-030000.db" || all[2].Name != "monterrey-20261205-030000.db" {
		t.Fatalf("after pruning to 3: %+v", all)
	}
	if got := usernames(t, filepath.Join(dir, all[0].Name)); len(got) != 1 || got[0] != "ada" {
		t.Fatalf("backup holds users %v", got)
	}
	if _, err := os.Stat(filepath.Join(dir, "notes.txt")); err != nil {
		t.Fatal("pruning removed a file that isn't a backup")
	}
	if _, err := Check(ctx, filepath.Join(dir, all[0].Name), store.LatestSchema()); err != nil {
		t.Fatalf("Check on a fresh backup: %v", err)
	}
}

func TestCheckRejectsBadFiles(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	junk := filepath.Join(dir, "junk.db")
	if err := os.WriteFile(junk, []byte(strings.Repeat("not sqlite ", 500)), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := Check(ctx, junk, 99); err == nil {
		t.Fatal("Check accepted a file that isn't SQLite")
	}

	other := filepath.Join(dir, "other.db")
	db, _ := sql.Open("sqlite", "file:"+other)
	if _, err := db.Exec(`CREATE TABLE t (x)`); err != nil {
		t.Fatal(err)
	}
	db.Close()
	if _, err := Check(ctx, other, 99); err == nil || !strings.Contains(err.Error(), "not a Monterrey database") {
		t.Fatalf("Check on another app's database: %v", err)
	}

	st := openStore(t, t.TempDir())
	newer, err := Create(ctx, st.DB, dir, 0, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if _, err := Check(ctx, filepath.Join(dir, newer.Name), store.LatestSchema()-1); err == nil ||
		!strings.Contains(err.Error(), "newer Monterrey") {
		t.Fatalf("Check on a backup from a newer server: %v", err)
	}
}

func TestRestoreKeepsTheCurrentDatabase(t *testing.T) {
	ctx := context.Background()
	data := t.TempDir()
	dbPath := filepath.Join(data, "monterrey.db")
	st := openStore(t, data)
	if _, err := st.CreateUser(ctx, "ada", "hash", true); err != nil {
		t.Fatal(err)
	}
	b, err := Create(ctx, st.DB, filepath.Join(data, "backups"), 14, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if _, err := st.CreateUser(ctx, "grace", "hash", false); err != nil {
		t.Fatal(err)
	}
	st.Close()

	before := st.History

	when := time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
	kept, err := Restore(ctx, filepath.Join(data, "backups", b.Name), dbPath, store.LatestSchema(), when)
	if err != nil {
		t.Fatal(err)
	}
	if kept != dbPath+".before-restore-20261204-120000" {
		t.Fatalf("kept = %q", kept)
	}
	if got := usernames(t, dbPath); strings.Join(got, ",") != "ada" {
		t.Fatalf("restored database has %v", got)
	}
	if got := usernames(t, kept); strings.Join(got, ",") != "ada,grace" {
		t.Fatalf("kept database has %v", got)
	}

	// The restored database opens and migrates like any other.
	again, err := store.Open(ctx, dbPath)
	if err != nil {
		t.Fatal(err)
	}
	if before == "" || again.History == "" || again.History == before {
		t.Fatalf("sync history %q after restoring, was %q; want another", again.History, before)
	}
	restored := again.History
	again.Close()
	if again, err = store.Open(ctx, dbPath); err != nil {
		t.Fatal(err)
	}
	if again.History != restored {
		t.Fatal("the sync history changed without a restore")
	}
	again.Close()

	// A bad file changes nothing.
	junk := filepath.Join(data, "junk.db")
	_ = os.WriteFile(junk, []byte("junk"), 0o644)
	if _, err := Restore(ctx, junk, dbPath, store.LatestSchema(), when.Add(time.Hour)); err == nil {
		t.Fatal("restored a junk file")
	}
	if got := usernames(t, dbPath); strings.Join(got, ",") != "ada" {
		t.Fatalf("after a refused restore: %v", got)
	}
}

func TestSchedulerFollowsTheFiles(t *testing.T) {
	ctx := context.Background()
	data := t.TempDir()
	st := openStore(t, data)
	now := time.Date(2026, 12, 4, 3, 0, 0, 0, time.UTC)
	s := &Scheduler{DB: st.DB, Dir: filepath.Join(data, "backups"), Keep: 14, Interval: 24 * time.Hour,
		Log: slog.New(slog.NewTextHandler(io.Discard, nil)), now: func() time.Time { return now }}

	if st := s.Status(); !st.Stale || st.Count != 0 || st.Last != nil {
		t.Fatalf("before any backup: %+v", st)
	}
	if !s.due() {
		t.Fatal("no backups yet, but not due")
	}
	if _, err := s.Now(ctx); err != nil {
		t.Fatal(err)
	}
	now = now.Add(23 * time.Hour)
	if s.due() {
		t.Fatal("due 23 h after a backup")
	}
	if st := s.Status(); st.Stale || st.Count != 1 || st.Last == nil || st.Interval != 86400 {
		t.Fatalf("after one backup: %+v", st)
	}
	now = now.Add(time.Hour)
	if !s.due() {
		t.Fatal("not due 24 h after a backup")
	}
	now = now.Add(25 * time.Hour)
	if st := s.Status(); !st.Stale {
		t.Fatalf("49 h after the last backup: %+v", st)
	}

	// A failure is reported until the next success.
	s.Dir = filepath.Join(data, "monterrey.db", "nope") // a file, not a folder
	if _, err := s.Now(ctx); err == nil {
		t.Fatal("backup into a file path succeeded")
	}
	if st := s.Status(); st.LastError == "" || !st.Stale {
		t.Fatalf("after a failure: %+v", st)
	}
}
