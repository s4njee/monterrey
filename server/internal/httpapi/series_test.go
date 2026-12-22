package httpapi

import (
	"archive/zip"
	"bytes"
	"context"
	"io"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"monterrey/server/internal/store"
)

type seriesPage struct {
	Items      []seriesSummary
	Total      int
	Others     int
	NextCursor string
}

func (p seriesPage) names() []string {
	out := []string{}
	for _, s := range p.Items {
		out = append(out, s.Name)
	}
	return out
}

func titles(items []bookSummary) []string {
	out := []string{}
	for _, b := range items {
		out = append(out, b.Title)
	}
	return out
}

// setKind changes a library's kind and scans it.
func (a *testApp) setKind(t *testing.T, kind string) {
	t.Helper()
	root := a.sc.Roots()[0]
	ctx := context.Background()
	if _, err := a.st.DB.ExecContext(ctx, `UPDATE libraries SET kind = ? WHERE id = ?`, kind, root.ID); err != nil {
		t.Fatal(err)
	}
	if err := a.sc.Update(root.WithKind(kind), func() error { return nil }); err != nil {
		t.Fatal(err)
	}
	if _, err := a.sc.Scan(ctx, root.ID); err != nil {
		t.Fatal(err)
	}
}

func TestSeries(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	dir := app.sc.Roots()[0].Path
	for _, name := range []string{"Naruto v1.cbz", "Naruto v2.cbz", "Naruto c020.cbz", "Naruto SP1.cbz", "Bleach v10.cbz", "One-off.cbz"} {
		catalogComic(t, filepath.Join(dir, name), "", "", "")
	}
	app.setKind(t, store.KindManga)

	var list seriesPage
	admin.json("GET", "/api/series?sort=title", nil, 200, &list)
	if !slices.Equal(list.names(), []string{"Bleach", "Naruto"}) || list.Total != 2 {
		t.Fatalf("series = %v of %d", list.names(), list.Total)
	}
	var alone struct{ Items []bookSummary }
	admin.json("GET", "/api/books?series=none", nil, 200, &alone)
	if list.Others != 1 || len(alone.Items) != 1 || alone.Items[0].Title != "One-off" {
		t.Fatalf("%d in no series: %+v", list.Others, alone.Items)
	}
	naruto := list.Items[1]
	if naruto.Books != 4 || naruto.Kind != "manga" || naruto.Cover == nil || naruto.ReadingDirection != "rtl" || naruto.Finished != 0 {
		t.Fatalf("Naruto = %+v", naruto)
	}
	admin.json("GET", "/api/series?sort=title&limit=1", nil, 200, &list)
	if len(list.Items) != 1 || list.NextCursor == "" {
		t.Fatalf("first page = %+v", list)
	}
	admin.json("GET", "/api/series?sort=title&limit=1&cursor="+list.NextCursor, nil, 200, &list)
	if !slices.Equal(list.names(), []string{"Naruto"}) || list.NextCursor != "" {
		t.Fatalf("second page = %+v", list)
	}
	admin.json("GET", "/api/series?q=ble", nil, 200, &list)
	if !slices.Equal(list.names(), []string{"Bleach"}) {
		t.Fatalf("search = %v", list.names())
	}

	// Volumes, then the loose chapter, then the special.
	var d seriesDetail
	path := "/api/series/" + naruto.ID
	admin.json("GET", path, nil, 200, &d)
	want := []string{"Naruto Vol. 1", "Naruto Vol. 2", "Naruto Ch. 20", "Naruto SP1"}
	if !slices.Equal(titles(d.Items), want) || d.Continue == nil || d.Continue.Title != want[0] || !d.Items[3].Special {
		t.Fatalf("items = %v, continue %+v", titles(d.Items), d.Continue)
	}
	next := func(id, query string) string {
		var out struct{ Next *bookSummary }
		admin.json("GET", "/api/books/"+id+"/next"+query, nil, 200, &out)
		if out.Next == nil {
			return ""
		}
		return out.Next.Title
	}
	for i, title := range []string{want[1], want[2], "", ""} { // the special doesn't follow the chapter
		if got := next(d.Items[i].ID, ""); got != title {
			t.Errorf("after %s = %q, want %q", want[i], got, title)
		}
	}

	// Finishing the first moves Continue on, and the series is being read.
	admin.json("PUT", "/api/books/"+d.Items[0].ID+"/state", map[string]any{"status": "finished", "opened": true}, 200, nil)
	admin.json("GET", path, nil, 200, &d)
	if d.Continue.Title != want[1] || d.Finished != 1 || d.Progression != 0.25 {
		t.Fatalf("after one: %+v", d.seriesSummary)
	}
	for status, n := range map[string]int{"reading": 1, "finished": 0, "want": 0} {
		admin.json("GET", "/api/series?status="+status, nil, 200, &list)
		if list.Total != n {
			t.Errorf("%s series = %d, want %d", status, list.Total, n)
		}
	}
	admin.json("PUT", path+"/state", map[string]any{"status": "finished"}, 200, &d)
	if d.Finished != 4 || d.Continue != nil {
		t.Fatalf("all read: %+v", d.seriesSummary)
	}
	var changes struct{ Changes []store.SyncItem }
	admin.json("GET", "/api/sync", nil, 200, &changes)
	if len(changes.Changes) != 4 {
		t.Fatalf("other devices hear of %d books, want 4", len(changes.Changes))
	}
	admin.json("PUT", path+"/state", map[string]any{"status": ""}, 200, &d)
	if d.Finished != 0 {
		t.Fatalf("unread: %+v", d.seriesSummary)
	}
	admin.json("PUT", path+"/state", map[string]any{"status": "lost"}, 400, nil)

	res, body := admin.do("GET", path+"/file", nil)
	files, err := zip.NewReader(bytes.NewReader(body), int64(len(body)))
	if err != nil || len(files.File) != 4 || files.File[0].Name != "Naruto v1.cbz" || res.Header.Get("Content-Disposition") != `attachment; filename=Naruto.zip` {
		t.Fatalf("series file: %v, %v, %q", err, files, res.Header.Get("Content-Disposition"))
	}
	original, _ := os.ReadFile(filepath.Join(dir, "Naruto v1.cbz"))
	if rc, err := files.File[0].Open(); err != nil {
		t.Fatal(err)
	} else if got, _ := io.ReadAll(rc); !bytes.Equal(got, original) {
		t.Fatal("a file changed on the way")
	}
	admin.json("GET", "/api/series/nope", nil, 404, nil)

	// The library's kind picks the rules: as comics, "v2" is a relaunch.
	app.setKind(t, store.KindComics)
	admin.json("GET", "/api/series?sort=title", nil, 200, &list)
	if !slices.Equal(list.names(), []string{"Bleach", "Naruto"}) || list.Items[1].Books != 1 {
		t.Fatalf("as comics: %+v", list.Items)
	}

	// A series whose files go is gone once they are purged; one still there stays.
	if err := os.Remove(filepath.Join(dir, "Bleach v10.cbz")); err != nil {
		t.Fatal(err)
	}
	app.setKind(t, store.KindManga)
	admin.json("GET", "/api/series", nil, 200, &list)
	if !slices.Equal(list.names(), []string{"Naruto"}) {
		t.Fatalf("after a removal: %v", list.names())
	}
	if again := list.Items[0]; again.ID != naruto.ID || again.Books != 4 {
		t.Fatalf("Naruto changed: %+v", again)
	}
}

func TestSeriesIsPrivateToItsLibrary(t *testing.T) {
	uploads := t.TempDir()
	app := newAppWithUploadDir(t, false, nil, uploads)
	admin := app.setupAdmin()
	roots := app.sc.Roots() // in no set order
	open, closed := roots[0], roots[1]
	if open.Writable {
		open, closed = closed, open
	}
	catalogComic(t, filepath.Join(open.Path, "a.cbz"), "Open", "", "1")
	catalogComic(t, filepath.Join(closed.Path, "b.cbz"), "Closed", "", "1")
	for _, r := range app.sc.Roots() {
		if _, err := app.sc.Scan(context.Background(), r.ID); err != nil {
			t.Fatal(err)
		}
	}
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bea", "password": pw, "libraryIds": []int64{open.ID}}, 201, nil)
	bea := app.device("bea", pw)
	var all, hers seriesPage
	admin.json("GET", "/api/series?sort=title", nil, 200, &all)
	bea.json("GET", "/api/series?sort=title", nil, 200, &hers)
	if len(all.Items) != 2 || !slices.Equal(hers.names(), []string{"Open"}) {
		t.Fatalf("all %v, hers %v", all.names(), hers.names())
	}
	bea.json("GET", "/api/series/"+all.Items[0].ID, nil, 404, nil)
	bea.json("PUT", "/api/series/"+all.Items[0].ID+"/state", map[string]any{"status": "finished"}, 404, nil)
}

// An order the reader was opened from decides what comes next.
func TestNextInADecade(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	dir := app.sc.Roots()[0].Path
	for _, name := range []string{"196401 Thor v1 100.cbz", "196402 Hulk v1 005.cbz", "196403 Thor v1 102.cbz", "197001 Thor v1 172.cbz"} {
		catalogComic(t, filepath.Join(dir, name), "", "", "")
	}
	app.setKind(t, store.KindComics)
	var list struct{ Items []bookSummary }
	admin.json("GET", "/api/books?sort=published", nil, 200, &list)
	first := "/api/books/" + list.Items[0].ID + "/next"
	for query, want := range map[string]string{
		"":                          "Thor v1 #102",
		"?decade=1960":              "Hulk v1 #5",
		"?decade=1960&sort=grouped": "Thor v1 #102",
	} {
		var out struct{ Next *bookSummary }
		admin.json("GET", first+query, nil, 200, &out)
		if out.Next == nil || out.Next.Title != want {
			t.Errorf("next%s = %+v, want %s", query, out.Next, want)
		}
	}
	var out struct{ Next *bookSummary }
	admin.json("GET", "/api/books/"+list.Items[2].ID+"/next?decade=1960", nil, 200, &out)
	if out.Next != nil {
		t.Errorf("the decade ends at %s", out.Next.Title)
	}
	admin.json("GET", first+"?decade=1965", nil, 400, nil)
}
