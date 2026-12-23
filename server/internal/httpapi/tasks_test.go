package httpapi

import (
	"context"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/backup"
	"monterrey/server/internal/logbuf"
	"monterrey/server/internal/tasks"
)

func until(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for end := time.Now().Add(20 * time.Second); !ok(); time.Sleep(20 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("waited too long for " + what)
		}
	}
}

func TestTasks(t *testing.T) {
	uploads := t.TempDir()
	app := newAppWithUploadDir(t, false, nil, uploads, func(o *Options) {
		log := slog.New(slog.NewTextHandler(io.Discard, nil))
		o.Tasks = tasks.New(o.Store, log)
		o.Scanner.Tasks = o.Tasks
		o.Backups = &backup.Scheduler{DB: o.Store.DB, Dir: filepath.Join(o.DataDir, "backups"), Keep: 3, Interval: time.Hour, Log: log, Tasks: o.Tasks}
	})
	admin := app.setupAdmin()
	list := func() map[string]taskInfo {
		var all []taskInfo
		admin.json("GET", "/api/admin/tasks", nil, 200, &all)
		out := map[string]taskInfo{}
		for _, task := range all {
			key := task.Kind
			if key == "scan" {
				key += " " + task.Library
			}
			out[key] = task
		}
		return out
	}
	first := list()
	if len(first) != 6 || first["backup"].Next == 0 || first["backup"].Every != 3600 || first["scan Uploads"].Last != nil {
		t.Fatalf("tasks = %+v", first)
	}
	for name, task := range first {
		admin.json("POST", "/api/admin/tasks/"+task.ID+"/start", nil, 202, nil)
		until(t, name, func() bool { now := list()[name]; return now.Last != nil && now.Running == nil })
		if last := list()[name].Last; last.Error != "" || last.TookMS == nil {
			t.Errorf("%s: %+v", name, last)
		}
	}
	if next := list()["backup"].Next; next < time.Now().Add(50*time.Minute).Unix() {
		t.Errorf("the next backup is at %d, soon after one was made", next)
	}
	admin.json("POST", "/api/admin/tasks/scan:999/start", nil, 404, nil)

	// A library's own interval.
	scan := first["scan Uploads"]
	path := fmt.Sprintf("/api/admin/libraries/%d", scan.LibraryID)
	for _, bad := range []int64{-2, 60, maxScanInterval + 1} {
		admin.json("PATCH", path, map[string]any{"scanInterval": bad}, 400, nil)
	}
	admin.json("PATCH", path, map[string]any{"scanInterval": 7200}, 200, nil)
	if now := list()["scan Uploads"]; now.Every != 7200 || now.Next < time.Now().Add(100*time.Minute).Unix() {
		t.Errorf("after setting its interval: %+v", now)
	}

	var status serverStatus
	admin.json("GET", "/api/admin/status", nil, 200, &status)
	if status.Totals.Libraries != 2 || status.Totals.Readers != 1 || status.Totals.Admins != 1 {
		t.Errorf("totals = %+v", status.Totals)
	}
}

func TestTryUnreadableFilesAgain(t *testing.T) {
	uploads := t.TempDir()
	app := newAppWithUploadDir(t, false, nil, uploads)
	admin := app.setupAdmin()
	root, _ := app.sc.UploadRoot()
	file := filepath.Join(uploads, "Broken 001.cbz")
	if err := os.WriteFile(file, []byte("not a comic"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}
	var errs []struct {
		LibraryID    int64
		Path         string
		SeenAt       int64
		Library, Err string
	}
	admin.json("GET", "/api/admin/errors", nil, 200, &errs)
	if len(errs) != 1 || errs[0].LibraryID != root.ID || errs[0].Path != "Broken 001.cbz" {
		t.Fatalf("errors = %+v", errs)
	}
	// Seen long ago, so that reading it again shows.
	if _, err := app.st.DB.Exec(`UPDATE scan_errors SET seen_at = 5`); err != nil {
		t.Fatal(err)
	}
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}
	admin.json("GET", "/api/admin/errors", nil, 200, &errs)
	if errs[0].SeenAt != 5 {
		t.Fatal("a scan reads an unchanged unreadable file again by itself")
	}
	admin.json("POST", "/api/admin/errors/retry", map[string]any{"libraryId": root.ID, "path": "Other.cbz"}, 404, nil)
	admin.json("POST", "/api/admin/errors/retry", map[string]any{"libraryId": 99}, 404, nil)
	admin.json("POST", "/api/admin/errors/retry", map[string]any{"libraryId": root.ID, "path": "Broken 001.cbz"}, 202, nil)
	until(t, "the file to be read again", func() bool {
		admin.json("GET", "/api/admin/errors", nil, 200, &errs)
		return len(errs) == 1 && errs[0].SeenAt > 5
	})
}

func TestReady(t *testing.T) {
	var data string
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) { data = o.DataDir })
	anyone := app.web()
	if res, body := anyone.do("GET", "/readyz", nil); res.StatusCode != 200 || string(body) != "ready" {
		t.Errorf("%d %s", res.StatusCode, body)
	}
	for _, problem := range []struct {
		name  string
		cause func()
		want  string
	}{
		{"no data folder", func() { _ = os.Rename(data, data+"-gone") }, "data folder"},
		{"no database", func() { _ = os.Rename(data+"-gone", data); app.st.Close() }, "database"},
	} {
		a := &api{Options: Options{Store: app.st, DataDir: data, Background: context.Background()}, log: slog.New(slog.NewTextHandler(io.Discard, nil))}
		problem.cause()
		if got, err := a.checkReady(); err == nil || !strings.Contains(got, problem.want) {
			t.Errorf("%s: %q, %v", problem.name, got, err)
		}
	}
	// The answer is kept a few seconds, so asking often doesn't wear a disk.
	if res, _ := anyone.do("GET", "/readyz", nil); res.StatusCode != 200 {
		t.Errorf("asked again at once: %d", res.StatusCode)
	}
}

func TestLogsAndMetrics(t *testing.T) {
	logs := logbuf.New()
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) {
		o.Logs, o.MetricsToken = logs, "a-long-metrics-token"
		o.Logger = slog.New(slog.NewJSONHandler(logs, nil))
	})
	admin := app.setupAdmin()
	var out struct{ Lines []map[string]any }
	admin.json("GET", "/api/admin/logs", nil, 200, &out)
	if len(out.Lines) == 0 || out.Lines[0]["msg"] == nil {
		t.Errorf("lines = %+v", out.Lines)
	}
	res, body := admin.do("GET", "/api/admin/logs?download=1", nil)
	if !strings.Contains(res.Header.Get("Content-Disposition"), "attachment") || strings.Contains(string(body), pw) {
		t.Errorf("download: %v\n%s", res.Header, body)
	}

	anyone := app.web()
	for path, want := range map[string]int{"/api/admin/logs": 401, "/api/admin/tasks": 401, "/metrics": 401} {
		if res, _ := anyone.do("GET", path, nil); res.StatusCode != want {
			t.Errorf("%s without signing in: %d", path, res.StatusCode)
		}
	}
	req, _ := http.NewRequest("GET", app.srv.URL+"/metrics", nil)
	req.Header.Set("Authorization", "Bearer a-long-metrics-token")
	got, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer got.Body.Close()
	text, _ := io.ReadAll(got.Body)
	if got.StatusCode != 200 || !strings.Contains(string(text), "\ncafe_readers 1\n") {
		t.Errorf("metrics: %d\n%s", got.StatusCode, text)
	}
	off := newApp(t, false, nil)
	if res, _ := off.web().do("GET", "/metrics", nil); res.StatusCode != 404 {
		t.Errorf("metrics without a token set: %d", res.StatusCode)
	}
}
