package backup

import (
	"context"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/store"
	"monterrey/server/internal/tasks"
)

func TestUpdateCopiesAreKeptApart(t *testing.T) {
	ctx := context.Background()
	data := t.TempDir()
	st := openStore(t, data)
	dir := filepath.Join(data, "backups")
	start := time.Date(2026, 12, 4, 3, 0, 0, 0, time.UTC)
	for i := range 5 {
		if _, err := ForUpdate(ctx, st.DB, dir, 30+i, start.Add(time.Duration(i)*time.Hour)); err != nil {
			t.Fatal(err)
		}
		if _, err := Create(ctx, st.DB, dir, 1, start.Add(time.Duration(i)*time.Hour)); err != nil {
			t.Fatal(err)
		}
	}
	all, err := updateCopies(dir)
	if err != nil || len(all) != keepUpdates || all[0].schema != 34 || all[2].schema != 32 {
		t.Fatalf("copies = %+v, %v", all, err)
	}
	if nightly, _ := List(dir); len(nightly) != 1 {
		t.Fatalf("nightly = %+v", nightly)
	}
	if got := filepath.Base(UsableBy(dir, 33)); got != "before-update-20261204-060000-v33.db" {
		t.Fatalf("usable by 33: %q", got)
	}
	if got := UsableBy(dir, 31); got != "" {
		t.Fatalf("usable by 31: %q", got)
	}
}

// script writes a program for a backup command, or skips where there's no shell.
func script(t *testing.T, body string) string {
	t.Helper()
	if _, err := os.Stat("/bin/sh"); err != nil {
		t.Skip("no /bin/sh")
	}
	file := filepath.Join(t.TempDir(), "copy off.sh")
	if err := os.WriteFile(file, []byte("#!/bin/sh\n"+body), 0o755); err != nil {
		t.Fatal(err)
	}
	return file
}

func copier(t *testing.T, command ...string) (*Scheduler, *store.Store) {
	t.Helper()
	data := t.TempDir()
	st := openStore(t, data)
	log := slog.New(slog.DiscardHandler)
	return &Scheduler{DB: st.DB, Dir: filepath.Join(data, "back ups"), Keep: 14, Interval: 24 * time.Hour,
		Log: log, Tasks: tasks.New(st, log), Command: command}, st
}

func TestCommandCopiesEachBackup(t *testing.T) {
	t.Setenv("MONTERREY_ADMIN_PASSWORD", "hunter22")
	off := t.TempDir()
	s, st := copier(t, script(t, `[ -z "$MONTERREY_ADMIN_PASSWORD" ] && [ "$1" = "$MONTERREY_BACKUP_FILE" ] && cp "$1" "$2"`), "{file}", off)
	ctx, stop := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { s.Run(ctx, time.Hour); close(done) }()
	copies := func(n int) {
		t.Helper()
		var got []Info
		for range 500 {
			// The file is there before the command that writes it has ended.
			if got, _ = List(off); len(got) == n && !s.copyDue(ctx) {
				return
			}
			time.Sleep(10 * time.Millisecond)
		}
		runs, _ := s.Tasks.Last(ctx)
		t.Fatalf("%d copies, want %d; last run %+v", len(got), n, runs[tasks.Copy])
	}
	copies(1)                             // the backup made at the start
	time.Sleep(1100 * time.Millisecond)   // names have seconds
	if _, err := s.Now(ctx); err != nil { // "Back up now" doesn't wait for the next check
		t.Fatal(err)
	}
	copies(2)
	stop()
	<-done

	// A restarted server knows the newest was copied, and copies one made without it.
	s.Tasks = tasks.New(st, s.Log)
	if s.copyDue(context.Background()) {
		t.Fatal("due again after a restart")
	}
	if _, err := Create(context.Background(), st.DB, s.Dir, 14, time.Now().Add(2*time.Second)); err != nil {
		t.Fatal(err)
	}
	if !s.copyDue(context.Background()) {
		t.Fatal("a backup made by the command line isn't due")
	}
}

func TestAFailedCopyIsToldAndTriedAgain(t *testing.T) {
	ctx := context.Background()
	s, _ := copier(t, script(t, "echo no room at https://bucket.example/x?key=abc >&2; exit 3"))
	if s.copyDue(ctx) {
		t.Fatal("due with nothing to copy")
	}
	if _, err := s.Now(ctx); err != nil {
		t.Fatal(err)
	}
	err := s.Copy(ctx)
	if err == nil || !strings.Contains(err.Error(), "exit status 3: no room at https://bucket.example/") || strings.Contains(err.Error(), "abc") {
		t.Fatalf("err = %v", err)
	}
	runs, _ := s.Tasks.Last(ctx)
	if runs[tasks.Copy].Error != err.Error() {
		t.Fatalf("recorded %+v", runs[tasks.Copy])
	}
	if s.copyDue(ctx) {
		t.Fatal("tried again at once")
	}
	s.now = func() time.Time { return time.Now().Add(time.Hour) }
	if !s.copyDue(ctx) {
		t.Fatal("not tried again after an hour")
	}
	// The backup itself is fine.
	if st := s.Status(); st.LastError != "" {
		t.Fatalf("status = %+v", st)
	}
	s.Command = []string{"/no/such/program"}
	if err := s.Copy(ctx); err == nil || !strings.Contains(err.Error(), "/no/such/program") {
		t.Fatalf("err = %v", err)
	}
}
