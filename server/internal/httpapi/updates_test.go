package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"monterrey/server/internal/backup"
	"monterrey/server/internal/release"
	"monterrey/server/internal/store"
	"monterrey/server/internal/tasks"
)

type updatesView struct {
	Copies *copyStatus
	Update *struct {
		Check, Fixed bool
		Newer        *release.Release
	}
	Warnings []string
}

func TestAdminSeesANewerRelease(t *testing.T) {
	was := Version
	Version = "1.0.0"
	defer func() { Version = was }()
	github := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"tag_name":"v1.1.0","html_url":"https://github.com/s4njee/cafe/releases/tag/v1.1.0","body":"## Breaking changes\n\nNone."}`))
	}))
	defer github.Close()
	var checker *release.Checker
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) {
		o.Tasks = tasks.New(o.Store, o.Logger)
		checker = &release.Checker{Store: o.Store, Tasks: o.Tasks, Log: o.Logger, URL: github.URL}
		o.Updates = checker
	})
	admin := app.setupAdmin()
	var st updatesView
	admin.json("GET", "/api/admin/status", nil, 200, &st)
	if st.Update == nil || !st.Update.Check || st.Update.Newer != nil {
		t.Fatalf("before asking: %+v", st.Update)
	}
	if err := checker.Check(context.Background()); err != nil {
		t.Fatal(err)
	}
	admin.json("GET", "/api/admin/status", nil, 200, &st)
	if st.Update.Newer == nil || st.Update.Newer.Version != "1.1.0" || !strings.Contains(st.Update.Newer.Notes, "Breaking") {
		t.Fatalf("after asking: %+v", st.Update)
	}
	Version = "1.1.0" // updated since
	st = updatesView{}
	admin.json("GET", "/api/admin/status", nil, 200, &st)
	if st.Update.Newer != nil {
		t.Fatalf("offers the version it is: %+v", st.Update.Newer)
	}
	Version = "1.0.0"
	admin.json("PUT", "/api/admin/updates", map[string]any{"check": false}, 200, nil)
	st = updatesView{}
	admin.json("GET", "/api/admin/status", nil, 200, &st)
	if st.Update.Check || st.Update.Newer != nil {
		t.Fatalf("turned off: %+v", st.Update)
	}
	checker.Off = true
	admin.json("PUT", "/api/admin/updates", map[string]any{"check": true}, 409, nil)
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bob", "password": pw}, 201, nil)
	app.device("bob", pw).json("PUT", "/api/admin/updates", map[string]any{"check": true}, 403, nil)
}

func TestAdminSeesAFailedCopy(t *testing.T) {
	var backups *backup.Scheduler
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) {
		o.Tasks = tasks.New(o.Store, o.Logger)
		backups = &backup.Scheduler{DB: o.Store.DB, Dir: filepath.Join(t.TempDir(), "backups"), Keep: 1, Log: o.Logger,
			Tasks: o.Tasks, Command: []string{"/no/such/program", "{file}"}}
		o.Backups = backups
	})
	admin := app.setupAdmin()
	admin.json("POST", "/api/admin/backups", nil, 201, nil)
	_ = backups.Copy(context.Background())
	var st updatesView
	admin.json("GET", "/api/admin/status", nil, 200, &st)
	if st.Copies == nil || st.Copies.Error == "" || st.Copies.Last == 0 || len(st.Warnings) != 1 || !strings.Contains(st.Warnings[0], "wasn't copied") {
		t.Fatalf("status = %+v, %+v", st.Copies, st.Warnings)
	}
	var list []taskInfo
	admin.json("GET", "/api/admin/tasks", nil, 200, &list)
	for _, task := range list {
		if task.Kind == tasks.Copy && task.Last != nil && task.Last.Error != "" {
			return
		}
	}
	t.Fatalf("tasks = %+v", list)
}

func TestOldClientsAreToldToUpdate(t *testing.T) {
	was := OldestApp
	OldestApp = "1.2.0"
	defer func() { OldestApp = was }()
	st, err := store.Open(context.Background(), ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	handler := New(Options{Store: st, DataDir: t.TempDir()})
	ask := func(path, client string) (int, map[string]any) {
		r := httptest.NewRequest("GET", path, nil)
		if client != "" {
			r.Header.Set(clientHeader, client)
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		var body map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &body)
		return w.Code, body
	}
	for client, want := range map[string]int{
		"app/1.1.9": 426, "app/1.0.0-rc.1": 426,
		"app/1.2.0": 200, "app/1.2.0-rc.1": 200, "app/1.3.0": 200, "app/dev": 200, "app": 200,
		"desktop/1.1.0": 200, "other/0.1.0": 200, "": 200,
	} {
		if code, body := ask("/api/setup", client); code != want {
			t.Errorf("%q: %d %v, want %d", client, code, body, want)
		}
	}
	if _, body := ask("/api/setup", "app/1.1.0"); body["oldest"] != "1.2.0" || !strings.Contains(body["error"].(string), "1.2.0 of the app") {
		t.Errorf("answer = %v", body)
	}
	for _, path := range []string{"/api/info", "/healthz"} {
		if code, _ := ask(path, "app/0.1.0"); code != 200 {
			t.Errorf("%s: %d for an old app", path, code)
		}
	}
}
