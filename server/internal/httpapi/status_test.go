package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/backup"
	"monterrey/server/internal/pagecache"
)

// TestLibraryAccess gives a reader one library (V1.7) and checks every way into the
// other one is closed.
func TestLibraryAccess(t *testing.T) {
	uploads := t.TempDir()
	manga, err := os.ReadFile(filepath.Join(sampleDir(t), "Comics/manga-rtl.cbz"))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(uploads, "Manga.cbz"), manga, 0o644); err != nil {
		t.Fatal(err)
	}
	app := newAppWithUploadDir(t, true, nil, uploads)
	admin := app.setupAdmin()

	var libs []struct {
		ID   int64
		Name string
	}
	admin.json("GET", "/api/admin/libraries", nil, 200, &libs)
	ids := map[string]int64{}
	for _, l := range libs {
		ids[l.Name] = l.ID
	}
	if _, err := app.sc.Scan(context.Background(), ids["Uploads"]); err != nil {
		t.Fatal(err)
	}

	// Unknown libraries are refused, on create and on edit.
	admin.json("POST", "/api/admin/users", map[string]any{"username": "nobody", "password": pw, "libraryIds": []int64{9999}}, 400, nil)
	var friend struct {
		ID         int64
		LibraryIDs []int64
	}
	admin.json("POST", "/api/admin/users",
		map[string]any{"username": "friend", "password": pw, "libraryIds": []int64{ids["Uploads"]}}, 201, &friend)
	if len(friend.LibraryIDs) != 1 || friend.LibraryIDs[0] != ids["Uploads"] {
		t.Fatalf("created user = %+v", friend)
	}
	userPath := fmt.Sprintf("/api/admin/users/%d", friend.ID)
	admin.json("PATCH", userPath, map[string]any{"libraryIds": []int64{ids["Uploads"], 9999}}, 400, nil)

	var all struct {
		Items []summary
		Total int
	}
	admin.json("GET", "/api/books?sort=title", nil, 200, &all)
	var hidden, hiddenComic string
	for _, b := range all.Items {
		switch b.Title {
		case "Middlemarch":
			hidden = b.ID
		case "Sample Series #1: The First One":
			hiddenComic = b.ID
		}
	}
	if all.Total != 4 || hidden == "" || hiddenComic == "" {
		t.Fatalf("admin sees %d books: %+v", all.Total, all.Items)
	}

	dev := app.device("friend", pw)
	var mine struct {
		Items []summary
		Total int
	}
	dev.json("GET", "/api/books", nil, 200, &mine)
	if mine.Total != 1 || mine.Items[0].Format != "cbz" {
		t.Fatalf("friend sees %+v", mine.Items)
	}
	var visible []struct{ Name string }
	dev.json("GET", "/api/libraries", nil, 200, &visible)
	if len(visible) != 1 || visible[0].Name != "Uploads" {
		t.Fatalf("friend's libraries = %+v", visible)
	}
	for _, path := range []string{
		"/api/books/" + hidden,
		"/api/books/" + hidden + "/cover",
		"/api/books/" + hidden + "/file",
		"/api/books/" + hidden + "/progress",
		"/api/books/" + hidden + "/highlights",
		"/api/books/" + hidden + "/search?q=the",
		"/api/books/" + hidden + "/pub/manifest.json",
		"/api/books/" + hiddenComic + "/pages",
		"/api/books/" + hiddenComic + "/pages/0",
	} {
		if res, body := dev.do("GET", path, nil); res.StatusCode != 404 {
			t.Errorf("GET %s: status %d, want 404: %.80s", path, res.StatusCode, body)
		}
	}
	progress := map[string]any{"locator": map[string]any{"href": "c1.xhtml", "type": "application/xhtml+xml", "locations": map[string]any{"progression": 0.5}}, "totalProgression": 0.1}
	dev.json("PUT", "/api/books/"+hidden+"/progress", progress, 404, nil)
	dev.json("PUT", "/api/books/"+hidden+"/state", map[string]any{"status": "reading"}, 404, nil)

	// An edit that doesn't mention libraries keeps the limit.
	admin.json("PATCH", userPath, map[string]any{"isAdmin": false}, 200, nil)
	dev.json("GET", "/api/books", nil, 200, &mine)
	if mine.Total != 1 {
		t.Fatalf("after an unrelated edit, friend sees %d books", mine.Total)
	}
	// An empty list lifts it.
	admin.json("PATCH", userPath, map[string]any{"libraryIds": []int64{}}, 200, nil)
	dev.json("GET", "/api/books", nil, 200, &mine)
	if mine.Total != 4 {
		t.Fatalf("with no limit, friend sees %d books", mine.Total)
	}
}

type statusResponse struct {
	Version      string
	Schema       int
	DatabaseSize int64
	MinFree      int64
	Disks        []struct {
		Name        string
		Free, Total uint64
		Low         bool
	}
	PageCache struct{ Size, Limit int64 }
	Backups   *struct {
		Count     int
		Last      *backup.Info
		LastError string
		Stale     bool
	}
	Warnings []string
}

func TestAdminStatusAndBackupNow(t *testing.T) {
	dataDir := t.TempDir()
	var backups *backup.Scheduler
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) {
		backups = &backup.Scheduler{
			DB: o.Store.DB, Dir: filepath.Join(dataDir, "backups"), Keep: 14, Interval: 24 * time.Hour,
			Log: slog.New(slog.NewTextHandler(io.Discard, nil)),
		}
		o.Backups = backups
		o.MinFree = 1
	})
	admin := app.setupAdmin()
	var status statusResponse
	admin.json("GET", "/api/admin/status", nil, 200, &status)
	if status.Version == "" || status.Schema < 1 || len(status.Disks) != 1 || status.Disks[0].Name != "Data" ||
		status.Disks[0].Total == 0 || status.Disks[0].Low || status.PageCache.Limit != 2_000_000_000 {
		t.Fatalf("status = %+v", status)
	}
	if status.Backups == nil || status.Backups.Count != 0 || !status.Backups.Stale ||
		len(status.Warnings) != 1 || !strings.Contains(status.Warnings[0], "no backup") {
		t.Fatalf("before a backup: %+v, warnings %q", status.Backups, status.Warnings)
	}

	var made backup.Info
	admin.json("POST", "/api/admin/backups", nil, 201, &made)
	if made.Size == 0 || !strings.HasPrefix(made.Name, "monterrey-") {
		t.Fatalf("backup = %+v", made)
	}
	admin.json("GET", "/api/admin/status", nil, 200, &status)
	if status.Backups.Count != 1 || status.Backups.Last.Name != made.Name || status.Backups.Stale || len(status.Warnings) != 0 {
		t.Fatalf("after a backup: %+v, warnings %q", status.Backups, status.Warnings)
	}

	// Readers can't see the status or make backups.
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bob", "password": pw}, 201, nil)
	bob := app.device("bob", pw)
	bob.json("GET", "/api/admin/status", nil, 403, nil)
	bob.json("POST", "/api/admin/backups", nil, 403, nil)
}

func TestBackupNowWithoutScheduler(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	admin.json("POST", "/api/admin/backups", nil, 404, nil)
	var status statusResponse
	admin.json("GET", "/api/admin/status", nil, 200, &status)
	if status.Backups != nil {
		t.Fatalf("backups = %+v", status.Backups)
	}
}

// TestLowDisk sets the space kept free above what any disk has: uploads are refused
// with 507, the status warns, and resized pages are served but not cached.
func TestLowDisk(t *testing.T) {
	uploads := t.TempDir()
	var cache *pagecache.Cache
	app := newAppWithUploadDir(t, true, nil, uploads, func(o *Options) {
		o.MinFree = 1 << 62
		cache = pagecache.New(filepath.Join(o.DataDir, "cache", "pages"), 1<<30)
		o.PageCache = cache
	})
	admin := app.setupAdmin()

	cbz, err := os.ReadFile(filepath.Join(sampleDir(t), "Comics/manga-rtl.cbz"))
	if err != nil {
		t.Fatal(err)
	}
	res, body := admin.request("POST", "/api/admin/uploads?"+url.Values{"filename": {"Manga.cbz"}}.Encode(),
		bytes.NewReader(cbz), "application/octet-stream")
	if res.StatusCode != 507 || !strings.Contains(string(body), "disk space") {
		t.Fatalf("upload on a full disk: %d %s", res.StatusCode, body)
	}

	var status statusResponse
	admin.json("GET", "/api/admin/status", nil, 200, &status)
	if len(status.Disks) == 0 || !status.Disks[0].Low || len(status.Warnings) == 0 ||
		!strings.Contains(status.Warnings[0], "Uploads are paused") {
		t.Fatalf("status on a full disk: %+v", status)
	}

	comic := firstComic(t, admin)
	if res, _ := admin.do("GET", "/api/books/"+comic+"/pages/0?w=160", nil); res.StatusCode != 200 {
		t.Fatalf("resized page on a full disk: %d", res.StatusCode)
	}
	if size, _ := cache.Size(); size != 0 {
		t.Fatalf("a page was cached on a full disk (%d bytes)", size)
	}
}

func TestResizedPagesAreCached(t *testing.T) {
	var cache *pagecache.Cache
	var warmer *pageWarmer
	app := newAppWithUploadDir(t, true, nil, "", func(o *Options) {
		cache = pagecache.New(filepath.Join(o.DataDir, "cache", "pages"), 1<<30)
		o.PageCache = cache
		warmer = o.warmer
	})
	admin := app.setupAdmin()
	comic := firstComic(t, admin)
	var book struct{ Pages []json.RawMessage }
	admin.json("GET", "/api/books/"+comic+"/pages", nil, 200, &book)
	res, first := admin.do("GET", "/api/books/"+comic+"/pages/0?w=160", nil)
	if res.StatusCode != 200 {
		t.Fatalf("resized page: %d", res.StatusCode)
	}
	if _, again := admin.do("GET", "/api/books/"+comic+"/pages/0?w=160", nil); !bytes.Equal(first, again) {
		t.Fatal("the cached page differs")
	}

	// The next three pages are made while the reader looks at this one (B8.4).
	warmer.wg.Wait()
	ahead := min(len(book.Pages)-1, readAheadPages)
	if ahead < 1 {
		t.Fatalf("the sample comic has %d pages", len(book.Pages))
	}
	for k := 0; k <= ahead+1 && k < len(book.Pages); k++ {
		matches, _ := filepath.Glob(cache.File(comic, fmt.Sprintf("*-%d-160.jpg", k)))
		if want := k <= ahead; (len(matches) == 1) != want {
			t.Errorf("page %d cached: %v, want %v", k, len(matches) == 1, want)
		}
	}
	files, _ := filepath.Glob(cache.File(comic, "*-1-160.jpg"))
	before, _ := os.ReadFile(files[0])
	res, next := admin.do("GET", "/api/books/"+comic+"/pages/1?w=160", nil)
	if res.StatusCode != 200 || !bytes.Equal(before, next) {
		t.Fatalf("page 1 is not the one made ahead: %d", res.StatusCode)
	}
}

func firstComic(t *testing.T, c *client) string {
	t.Helper()
	var list struct{ Items []summary }
	c.json("GET", "/api/books", nil, 200, &list)
	for _, b := range list.Items {
		if b.Format == "cbz" {
			return b.ID
		}
	}
	t.Fatal("no comic in the library")
	return ""
}
