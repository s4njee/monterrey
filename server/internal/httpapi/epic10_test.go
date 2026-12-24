package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/store"
)

func nowMs() int64 { return time.Now().UnixMilli() }

// comicApp is a manga library of two series, and the ids of its books by title.
func comicApp(t *testing.T, uploads string, configure ...func(*Options)) (*testApp, *client, map[string]string) {
	t.Helper()
	app := newAppWithUploadDir(t, false, nil, uploads, configure...)
	admin := app.setupAdmin()
	dir := app.sc.Roots()[0].Path
	for _, r := range app.sc.Roots() {
		if r.Name == "Books" {
			dir = r.Path
		}
	}
	for _, name := range []string{"Naruto v1.cbz", "Naruto v2.cbz", "Naruto v3.cbz", "Bleach v1.cbz"} {
		catalogComic(t, filepath.Join(dir, name), "", "", "")
	}
	for _, r := range app.sc.Roots() {
		if r.Name != "Books" {
			continue
		}
		ctx := context.Background()
		if _, err := app.st.DB.ExecContext(ctx, `UPDATE libraries SET kind = 'manga' WHERE id = ?`, r.ID); err != nil {
			t.Fatal(err)
		}
		if err := app.sc.Update(r.WithKind(store.KindManga), func() error { return nil }); err != nil {
			t.Fatal(err)
		}
		if _, err := app.sc.Scan(ctx, r.ID); err != nil {
			t.Fatal(err)
		}
	}
	return app, admin, booksByTitle(admin)
}

func booksByTitle(c *client) map[string]string {
	c.app.t.Helper()
	var list struct{ Items []bookSummary }
	c.json("GET", "/api/books?limit=200", nil, 200, &list)
	out := map[string]string{}
	for _, b := range list.Items {
		out[b.Title] = b.ID
	}
	return out
}

func (a *testApp) rescan(t *testing.T) {
	t.Helper()
	for _, r := range a.sc.Roots() {
		if _, err := a.sc.Scan(context.Background(), r.ID); err != nil {
			t.Fatal(err)
		}
	}
}

type detailsAnswer struct {
	Details map[string]any
	Locked  []string
	Pages   int
}

func TestEditedDetailsSurviveScans(t *testing.T) {
	app, admin, ids := comicApp(t, "")
	id := ids["Naruto Vol. 1"]
	if id == "" {
		t.Fatalf("books = %v", ids)
	}
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{id}, "set": map[string]any{
		"title": "Naruto: The Beginning", "writers": []string{"Someone", "someone", " "}, "genres": []string{"Action"}, "year": 1999, "description": "A start.",
	}}, 200, nil)
	// Every file is read again, as after an update that reads files better.
	reread := func() {
		if _, err := app.st.DB.Exec(`UPDATE books SET extract_version = 0`); err != nil {
			t.Fatal(err)
		}
		app.rescan(t)
	}
	reread()
	var d bookDetail
	admin.json("GET", "/api/books/"+id, nil, 200, &d)
	if d.Title != "Naruto: The Beginning" || !slices.Equal(d.Authors, []string{"Someone"}) || d.Year == nil || *d.Year != 1999 ||
		d.Description != "A start." || d.Credits == nil || !slices.Equal(d.Credits.Genres, []string{"Action"}) || d.Series != "Naruto" {
		t.Fatalf("after a scan: %+v", d)
	}
	var a detailsAnswer
	admin.json("GET", "/api/admin/books/"+id, nil, 200, &a)
	if !slices.Equal(a.Locked, []string{"description", "genres", "title", "writers", "year"}) {
		t.Fatalf("locked = %v", a.Locked)
	}
	// A match online leaves what's locked.
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{id}, "keepLocked": true, "set": map[string]any{"title": "No", "publisher": "Shueisha"}}, 200, nil)
	admin.json("GET", "/api/books/"+id, nil, 200, &d)
	if d.Title != "Naruto: The Beginning" || d.Publisher != "Shueisha" {
		t.Fatalf("after a match: %q by %q", d.Title, d.Publisher)
	}
	// Unlocked fields say what the file does again, and so do later scans.
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{id}, "unlock": []string{"title", "writers", "genres", "year", "description", "publisher"}}, 200, nil)
	for range 2 {
		d = bookDetail{}
		admin.json("GET", "/api/books/"+id, nil, 200, &d)
		if d.Title != "Naruto Vol. 1" || len(d.Authors) != 0 || d.Year != nil || d.Description != "" || d.Credits != nil || d.Publisher != "" {
			t.Fatalf("unlocked: %+v", d)
		}
		reread()
	}
	// Adding to a selection keeps what each had.
	pair := []string{id, ids["Naruto Vol. 2"]}
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": pair[:1], "set": map[string]any{"tags": []string{"Ninja"}}}, 200, nil)
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": pair, "add": map[string]any{"tags": []string{"Shonen"}}}, 200, nil)
	d = bookDetail{}
	admin.json("GET", "/api/books/"+id, nil, 200, &d)
	if !slices.Equal(d.Credits.Tags, []string{"Ninja", "Shonen"}) {
		t.Fatalf("tags = %v", d.Credits.Tags)
	}
	// All or nothing, and only known fields.
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{id, "nope"}, "set": map[string]any{"title": "X"}}, 404, nil)
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{id}, "set": map[string]any{"title": ""}}, 400, nil)
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{id}, "set": map[string]any{"rel_path": "x"}}, 400, nil)
	admin.json("GET", "/api/books/"+id, nil, 200, &d)
	if d.Title != "Naruto Vol. 1" {
		t.Fatalf("a refused edit changed the title to %q", d.Title)
	}
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bob", "password": pw}, 201, nil)
	app.device("bob", pw).json("PATCH", "/api/admin/books", map[string]any{"books": []string{id}, "set": map[string]any{"title": "X"}}, 403, nil)
}

func TestEditSeries(t *testing.T) {
	app, admin, ids := comicApp(t, "")
	var list seriesPage
	admin.json("GET", "/api/series?sort=title", nil, 200, &list)
	bleach, naruto := list.Items[0], list.Items[1]
	admin.json("PATCH", "/api/admin/books", map[string]any{"series": naruto.ID, "set": map[string]any{"publisher": "Viz"}}, 200, nil)
	var s seriesDetail
	admin.json("PATCH", "/api/admin/series/"+naruto.ID, map[string]any{"name": "Naruto (Colour)", "description": "Ninjas.", "direction": "ltr", "cover": ids["Naruto Vol. 2"]}, 200, &s)
	app.rescan(t)
	admin.json("GET", "/api/series/"+naruto.ID, nil, 200, &s)
	if s.Name != "Naruto (Colour)" || s.Description != "Ninjas." || s.ReadingDirection != "ltr" || !strings.Contains(s.Cover.Small, ids["Naruto Vol. 2"]) || s.Books != 3 {
		t.Fatalf("series = %+v", s)
	}
	// A new volume under the old name joins the renamed series.
	catalogComic(t, filepath.Join(app.sc.Roots()[0].Path, "Naruto v4.cbz"), "", "", "")
	app.rescan(t)
	admin.json("GET", "/api/series/"+naruto.ID, nil, 200, &s)
	if s.Books != 4 {
		t.Fatalf("a new volume made another series: %+v", s)
	}
	// Taking another series' name puts the two together.
	admin.json("PATCH", "/api/admin/series/"+naruto.ID, map[string]any{"name": "Bleach"}, 200, &s)
	if s.Books != 5 {
		t.Fatalf("merged series = %+v", s)
	}
	admin.json("GET", "/api/series/"+bleach.ID, nil, 404, nil)
	app.rescan(t)
	admin.json("GET", "/api/series", nil, 200, &list)
	if list.Total != 1 || list.Items[0].Books != 5 {
		t.Fatalf("after a scan: %+v", list)
	}
	admin.json("PATCH", "/api/admin/series/"+naruto.ID, map[string]any{"cover": "elsewhere"}, 400, nil)
}

func TestCovers(t *testing.T) {
	app, admin, ids := comicApp(t, "")
	id := ids["Naruto Vol. 1"]
	get := func() []byte {
		_, data := admin.do("GET", "/api/books/"+id+"/cover", nil)
		return data
	}
	first := get()
	var a detailsAnswer
	admin.json("PUT", "/api/admin/books/"+id+"/cover?page=99", nil, 422, nil)
	admin.json("PUT", "/api/admin/books/"+id+"/cover?page=1", nil, 200, &a)
	if !slices.Equal(a.Locked, []string{"cover"}) {
		t.Fatalf("locked = %v", a.Locked)
	}
	var picture bytes.Buffer
	if err := png.Encode(&picture, image.NewRGBA(image.Rect(0, 0, 300, 450))); err != nil {
		t.Fatal(err)
	}
	if res, body := admin.request("PUT", "/api/admin/books/"+id+"/cover", &picture, "image/png"); res.StatusCode != 200 {
		t.Fatalf("cover: %d %s", res.StatusCode, body)
	}
	mine := get()
	if bytes.Equal(mine, first) {
		t.Fatal("the cover didn't change")
	}
	if _, err := app.st.DB.Exec(`UPDATE books SET extract_version = 0`); err != nil {
		t.Fatal(err)
	}
	app.rescan(t)
	if !bytes.Equal(get(), mine) {
		t.Fatal("a scan changed a chosen cover")
	}
	if res, _ := admin.request("PUT", "/api/admin/books/"+id+"/cover", strings.NewReader("not a picture"), "image/png"); res.StatusCode != 422 {
		t.Fatalf("a text file as a cover: %d", res.StatusCode)
	}
	a = detailsAnswer{}
	admin.json("DELETE", "/api/admin/books/"+id+"/cover", nil, 200, &a)
	if len(a.Locked) != 0 || !bytes.Equal(get(), first) {
		t.Fatalf("the file's cover didn't come back; locked = %v", a.Locked)
	}
}

func TestBrowseAndFilters(t *testing.T) {
	_, admin, ids := comicApp(t, "")
	set := func(book string, fields map[string]any) {
		admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{ids[book]}, "set": fields}, 200, nil)
	}
	set("Naruto Vol. 1", map[string]any{"writers": []string{"Kishimoto"}, "genres": []string{"Action", "Drama"}, "year": 1999, "language": "en-GB", "publisher": "Viz"})
	set("Naruto Vol. 2", map[string]any{"writers": []string{"Kishimoto"}, "genres": []string{"Action"}, "year": 2005, "language": "ja"})
	set("Bleach Vol. 1", map[string]any{"pencillers": []string{"Kubo"}, "genres": []string{"action"}, "year": 2005})
	var names struct {
		Items []store.TermCount
		Total int
	}
	admin.json("GET", "/api/browse/genre", nil, 200, &names)
	if names.Total != 2 || !strings.EqualFold(names.Items[0].Name, "Action") || names.Items[0].Books != 3 || names.Items[1].Books != 1 {
		t.Fatalf("genres = %+v", names)
	}
	admin.json("GET", "/api/browse/person?find=ku", nil, 200, &names)
	if names.Total != 1 || names.Items[0].Name != "Kubo" {
		t.Fatalf("people = %+v", names)
	}
	admin.json("GET", "/api/browse/author?yearTo=2000", nil, 200, &names)
	if names.Total != 1 || names.Items[0].Books != 1 {
		t.Fatalf("authors before 2000 = %+v", names)
	}
	admin.json("GET", "/api/browse/language", nil, 200, &names)
	if names.Total != 2 {
		t.Fatalf("languages = %+v", names)
	}
	admin.json("GET", "/api/browse/colour", nil, 404, nil)
	for query, want := range map[string][]string{
		"genre=Action":                      {"Bleach Vol. 1", "Naruto Vol. 1", "Naruto Vol. 2"},
		"genre=Action&genre=Drama":          {"Naruto Vol. 1"},
		"artist=Kubo":                       {"Bleach Vol. 1"},
		"person=kishimoto&yearFrom=2000":    {"Naruto Vol. 2"},
		"yearFrom=2005&yearTo=2005":         {"Bleach Vol. 1", "Naruto Vol. 2"},
		"language=en":                       {"Naruto Vol. 1"},
		"kind=manga&format=cbz&genre=drama": {"Naruto Vol. 1"},
		"kind=books":                        {},
		"format=epub":                       {},
		"format=comics&publisher=Viz":       {"Naruto Vol. 1"},
		"pagesMin=100000":                   {},
	} {
		var list struct{ Items []bookSummary }
		admin.json("GET", "/api/books?sort=title&"+query, nil, 200, &list)
		if got := titles(list.Items); !slices.Equal(got, want) {
			t.Errorf("%s = %v, want %v", query, got, want)
		}
	}
	var list seriesPage
	admin.json("GET", "/api/series?artist=Kubo", nil, 200, &list)
	if !slices.Equal(list.names(), []string{"Bleach"}) {
		t.Fatalf("series drawn by Kubo = %v", list.names())
	}
	for _, bad := range []string{"kind=x", "format=exe", "yearFrom=x", "rating=-1", "genre="} {
		admin.json("GET", "/api/books?"+bad, nil, 400, nil)
	}

	// A saved filter, pinned, has a shelf.
	put := func(kind, id string, value any, want int) {
		admin.json("PUT", "/api/me/items/"+kind+"/"+id, map[string]any{"value": value, "updatedAt": nowMs()}, want, nil)
	}
	put("filter", "f1", map[string]any{"name": "Dramas", "query": "genre=Drama&sort=title", "pinned": true}, 200)
	put("filter", "f2", map[string]any{"name": "Bad", "query": "format=exe"}, 400)
	put("filter", "f3", map[string]any{"name": "", "query": ""}, 400)
	put("other", "x", map[string]any{}, 400)
	put("colors", "names", map[string]any{"names": map[string]string{"rose": "Disagree"}}, 200)
	for _, names := range []map[string]string{{"pink": "x"}, {"rose": ""}, {"rose": strings.Repeat("é", 41)}} {
		put("colors", "names", map[string]any{"names": names}, 400)
	}
	// Reading settings of one book (B3.6), asked for by its id.
	put("reading", ids["Bleach Vol. 1"], map[string]any{"warmth": 0.4, "pageTheme": "sepia"}, 200)
	put("reading", ids["Naruto Vol. 1"], map[string]any{}, 200)
	put("reading", ids["Naruto Vol. 1"], map[string]any{"textSize": 99}, 400)
	put("reading", ids["Naruto Vol. 1"], map[string]any{"size": 1}, 400)
	look := map[string]any{"pageTheme": "paper", "warmth": 0}
	put("reading", ids["Naruto Vol. 1"], map[string]any{"themeSchedule": map[string]any{"mode": "times", "day": look, "night": look, "dayAt": "07:00", "nightAt": "20:00"}}, 400)
	var own []store.UserItem
	admin.json("GET", "/api/me/items?kind=reading&id="+ids["Bleach Vol. 1"], nil, 200, &own)
	if len(own) != 1 || string(own[0].Value) != `{"pageTheme":"sepia","warmth":0.4}` {
		t.Fatalf("a book's settings = %+v", own)
	}
	admin.json("PUT", "/api/me/items/reading/"+ids["Bleach Vol. 1"], map[string]any{"deleted": true, "updatedAt": nowMs() + 1}, 200, nil)
	if admin.json("GET", "/api/me/items?kind=reading", nil, 200, &own); len(own) != 1 || string(own[0].Value) != "{}" {
		t.Fatalf("settings of books = %+v", own)
	}
	put("shelves", "home", map[string]any{"order": []string{"filter:f1", "want"}, "hidden": []string{"updated"}}, 200)
	var home struct{ Shelves []homeShelf }
	admin.json("GET", "/api/home/shelves", nil, 200, &home)
	order := []string{}
	for _, s := range home.Shelves {
		order = append(order, s.ID)
	}
	// Shelves the reader never placed keep their usual places.
	if !slices.Equal(order, []string{"continue", "ondeck", "added", "updated", "filter:f1", "want"}) || !home.Shelves[3].Hidden || home.Shelves[3].Series != nil ||
		!slices.Equal(titles(home.Shelves[4].Books), []string{"Naruto Vol. 1"}) {
		t.Fatalf("shelves = %v %+v", order, home.Shelves)
	}
	// An older edit from another device doesn't win.
	admin.json("PUT", "/api/me/items/filter/f1", map[string]any{"deleted": true, "updatedAt": 5}, 200, nil)
	var items []store.UserItem
	admin.json("GET", "/api/me/items?kind=filter", nil, 200, &items)
	if len(items) != 1 {
		t.Fatalf("filters = %+v", items)
	}
	admin.json("PUT", "/api/me/items/filter/f1", map[string]any{"deleted": true, "updatedAt": nowMs()}, 200, nil)
	admin.json("GET", "/api/me/items?kind=filter", nil, 200, &items)
	if len(items) != 0 {
		t.Fatalf("filters after deleting = %+v", items)
	}
	admin.json("GET", "/api/me/items?deleted=1", nil, 200, &items)
	if !slices.ContainsFunc(items, func(i store.UserItem) bool { return i.ID == "f1" && strings.Contains(string(i.Value), "deleted") }) {
		t.Fatalf("a client with its own copy isn't told of the deletion: %+v", items)
	}
}

// A desktop that read a book before signing in sends its reading, then its place and shelf.
func TestDiaryFromAnotherDevice(t *testing.T) {
	_, admin, ids := comicApp(t, "")
	id, at := ids["Naruto Vol. 1"], nowMs()-3600_000
	admin.json("PUT", "/api/books/"+id+"/readings/desk", map[string]any{"startedAt": at - 9000, "finishedAt": at, "updatedAt": at}, 200, nil)
	admin.json("PUT", "/api/books/"+id+"/progress", map[string]any{"locator": map[string]any{"href": "1.png", "type": "image/png"}, "totalProgression": 1, "updatedAt": at - 5}, 200, nil)
	admin.json("PUT", "/api/books/"+id+"/state", map[string]any{"status": "finished", "updatedAt": at}, 200, nil)
	admin.json("PUT", "/api/books/"+id+"/sessions/s1", map[string]any{"day": "2026-01-02", "seconds": 90, "pages": 3}, 204, nil)
	var diary []store.SyncItem
	admin.json("GET", "/api/books/"+id+"/diary", nil, 200, &diary)
	if len(diary) != 1 || diary[0].ID != "desk" {
		t.Fatalf("one reading became %+v", diary)
	}
	var rows []struct {
		BookID         string
		Seconds, Pages int
	}
	admin.json("GET", "/api/me/sessions", nil, 200, &rows)
	if len(rows) != 1 || rows[0].BookID != id || rows[0].Seconds != 90 || rows[0].Pages != 3 {
		t.Fatalf("sessions = %+v", rows)
	}
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{id}, "set": map[string]any{"publisher": "Shueisha"}}, 200, nil)
	var list struct{ Items []bookSummary }
	admin.json("GET", "/api/books?terms=1", nil, 200, &list)
	if !slices.ContainsFunc(list.Items, func(b bookSummary) bool { return slices.Equal(b.Terms["publisher"], []string{"Shueisha"}) }) {
		t.Fatal("no book has its terms")
	}
}

func TestDiaryAndStopped(t *testing.T) {
	_, admin, ids := comicApp(t, "")
	id := ids["Naruto Vol. 1"]
	base := nowMs() - 100*24*3600_000
	day := int64(24 * 3600_000)
	progress := func(at int64, how float64) {
		admin.json("PUT", "/api/books/"+id+"/progress", map[string]any{"locator": map[string]any{"href": "1.png", "type": "image/png", "locations": map[string]any{"position": 1}},
			"totalProgression": how, "updatedAt": at}, 200, nil)
	}
	state := func(at int64, body map[string]any) {
		body["updatedAt"] = at
		admin.json("PUT", "/api/books/"+id+"/state", body, 200, nil)
	}
	readings := func() []store.Reading {
		var items []store.SyncItem
		admin.json("GET", "/api/books/"+id+"/diary", nil, 200, &items)
		out := []store.Reading{}
		for _, i := range items {
			if i.Kind == "reading" {
				var r store.Reading
				_ = json.Unmarshal(i.Value, &r)
				out = append(out, r)
			}
		}
		return out
	}
	expect := func(what string, want ...store.Reading) {
		t.Helper()
		if got := readings(); !slices.Equal(got, want) {
			t.Fatalf("%s: %+v, want %+v", what, got, want)
		}
	}
	state(base, map[string]any{"opened": true})
	expect("only opened")
	progress(base+1, 0.1)
	progress(base+day, 0.5)
	first := store.Reading{StartedAt: base + 1}
	expect("begun", first)
	state(base+2*day, map[string]any{"status": "finished"})
	first.FinishedAt = base + 2*day
	expect("finished", first)
	progress(base+3*day, 0.2)
	expect("a late position from another device", first)
	state(base+4*day, map[string]any{"opened": true, "status": "reading"})
	expect("only opened again", first)
	state(base+5*day, map[string]any{"status": "finished"})
	expect("finished again without a page being read", first)
	state(base+10*day, map[string]any{"status": "reading"})
	second := store.Reading{StartedAt: base + 10*day}
	expect("read again", first, second)
	state(base+11*day, map[string]any{"status": "stopped"})
	second.StoppedAt = base + 11*day
	expect("stopped", first, second)

	var home struct {
		ContinueReading *struct{ Book bookSummary }
		Counts          map[string]int
	}
	admin.json("GET", "/api/home", nil, 200, &home)
	if home.ContinueReading != nil || home.Counts["stopped"] != 1 || home.Counts["finished"] != 0 {
		t.Fatalf("a stopped book is still offered: %+v", home)
	}
	var list struct{ Items []bookSummary }
	admin.json("GET", "/api/books?status=stopped", nil, 200, &list)
	if len(list.Items) != 1 {
		t.Fatalf("stopped books = %v", titles(list.Items))
	}
	// Older apps don't know the status or the new kinds.
	var feed struct{ Changes []store.SyncItem }
	admin.json("GET", "/api/sync", nil, 200, &feed)
	if len(feed.Changes) != 1 || strings.Contains(string(feed.Changes[0].Value), "stopped") {
		t.Fatalf("the feed without diary = %+v", feed)
	}
	admin.json("GET", "/api/sync?diary=1", nil, 200, &feed)
	if len(feed.Changes) != 3 || !strings.Contains(string(feed.Changes[2].Value), "stopped") {
		t.Fatalf("the feed with diary = %+v", feed)
	}
	// A slip within the hour isn't another reading; opening it takes it up again.
	state(base+11*day+60_000, map[string]any{"opened": true})
	second.StoppedAt = 0
	expect("taken up again", first, second)
	admin.json("GET", "/api/home", nil, 200, &home)
	if home.ContinueReading == nil {
		t.Fatal("a book taken up again isn't offered")
	}

	// Dates can be put right, and a reading on paper added.
	admin.json("PUT", "/api/books/"+id+"/readings/paper", map[string]any{"startedAt": base - 9*day, "finishedAt": base - 8*day, "updatedAt": nowMs()}, 200, nil)
	expect("one on paper", store.Reading{StartedAt: base - 9*day, FinishedAt: base - 8*day}, first, second)
	for _, bad := range []map[string]any{{}, {"startedAt": 5, "finishedAt": 4}, {"startedAt": 1, "finishedAt": 2, "stoppedAt": 3}, {"finishedAt": nowMs() + 3*day}} {
		bad["updatedAt"] = nowMs()
		admin.json("PUT", "/api/books/"+id+"/readings/x", bad, 400, nil)
	}

	admin.json("PUT", "/api/books/"+id+"/review", map[string]any{"rating": 4, "text": " Good. ", "updatedAt": nowMs()}, 200, nil)
	admin.json("PUT", "/api/books/"+id+"/review", map[string]any{"rating": 6, "updatedAt": nowMs()}, 400, nil)
	admin.json("GET", "/api/books?rating=4", nil, 200, &list)
	if len(list.Items) != 1 {
		t.Fatal("a rated book isn't found by its rating")
	}
	admin.json("GET", "/api/books?rating=5", nil, 200, &list)
	if len(list.Items) != 0 {
		t.Fatal("a book rated 4 is found among those rated 5")
	}
	// Marked finished without being opened: nothing to date.
	other := ids["Bleach Vol. 1"]
	admin.json("PUT", "/api/books/"+other+"/state", map[string]any{"status": "finished"}, 200, nil)
	var items []store.SyncItem
	admin.json("GET", "/api/books/"+other+"/diary", nil, 200, &items)
	if len(items) != 0 {
		t.Fatalf("diary of a book never opened = %+v", items)
	}
}

func TestOnDeckAndNew(t *testing.T) {
	app, admin, ids := comicApp(t, "")
	shelf := func(id string) homeShelf {
		var home struct{ Shelves []homeShelf }
		admin.json("GET", "/api/home/shelves", nil, 200, &home)
		for _, s := range home.Shelves {
			if s.ID == id {
				return s
			}
		}
		t.Fatalf("no shelf %s", id)
		return homeShelf{}
	}
	first := "/api/books/" + ids["Naruto Vol. 1"] + "/state"
	admin.json("PUT", first, map[string]any{"opened": true, "status": "reading"}, 200, nil)
	if got := shelf("ondeck").Books; len(got) != 0 {
		t.Fatalf("on deck while a volume is open = %v", titles(got))
	}
	if got := titles(shelf("continue").Books); !slices.Equal(got, []string{"Naruto Vol. 1"}) {
		t.Fatalf("continue = %v", got)
	}
	admin.json("PUT", first, map[string]any{"status": "finished"}, 200, nil)
	if got := titles(shelf("ondeck").Books); !slices.Equal(got, []string{"Naruto Vol. 2"}) {
		t.Fatalf("on deck = %v", got)
	}
	// A volume that arrives after you read the series is new until you look.
	app.st.SetClock(func() time.Time { return time.Now().Add(time.Hour) })
	catalogComic(t, filepath.Join(app.sc.Roots()[0].Path, "Naruto v4.cbz"), "", "", "")
	catalogComic(t, filepath.Join(app.sc.Roots()[0].Path, "Bleach v2.cbz"), "", "", "")
	app.rescan(t)
	var list seriesPage
	admin.json("GET", "/api/series?sort=title", nil, 200, &list)
	if list.Items[0].New != 0 || list.Items[1].New != 1 {
		t.Fatalf("new: Bleach %d (never read), Naruto %d", list.Items[0].New, list.Items[1].New)
	}
	app.st.SetClock(func() time.Time { return time.Now().Add(2 * time.Hour) })
	admin.json("GET", "/api/series/"+list.Items[1].ID, nil, 200, nil)
	list = seriesPage{}
	admin.json("GET", "/api/series?sort=title", nil, 200, &list)
	if list.Items[1].New != 0 {
		t.Fatal("still new after looking at the series")
	}
}

func TestCollectionsManaged(t *testing.T) {
	_, admin, ids := comicApp(t, "")
	put := func(book, name string) {
		admin.json("PUT", "/api/books/"+ids[book]+"/collection", map[string]any{"name": name, "updatedAt": nowMs()}, 200, nil)
	}
	put("Naruto Vol. 1", "Ninja/one")
	put("Naruto Vol. 2", "Ninja/one")
	put("Bleach Vol. 1", "Swords")
	var all []store.CollectionSummary
	path := "/api/collections/" + url.PathEscape("Ninja/one")
	admin.json("PATCH", path, map[string]any{"name": "Swords"}, 200, &all)
	if len(all) != 1 || all[0].Name != "Swords" || all[0].Books != 3 {
		t.Fatalf("merged = %+v", all)
	}
	admin.json("PATCH", path, map[string]any{"name": "X"}, 404, nil)
	admin.json("PATCH", "/api/collections/Swords", map[string]any{"name": " "}, 400, nil)
	admin.json("PATCH", "/api/collections/Swords", map[string]any{"name": "Ninja/one"}, 200, &all)
	if len(all) != 1 || all[0].Name != "Ninja/one" || all[0].Books != 3 {
		t.Fatalf("renamed back = %+v", all)
	}
	admin.json("DELETE", path, nil, 200, &all)
	if len(all) != 0 {
		t.Fatalf("deleted = %+v", all)
	}
}

func TestStats(t *testing.T) {
	_, admin, ids := comicApp(t, "")
	id := ids["Naruto Vol. 1"]
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{id}, "set": map[string]any{"title": "=Naruto", "writers": []string{"Kishimoto"}}}, 200, nil)
	today := time.Now().UTC()
	session := func(sid string, daysAgo, seconds, pages, want int) {
		admin.json("PUT", "/api/books/"+id+"/sessions/"+sid, map[string]any{"day": today.AddDate(0, 0, -daysAgo).Format(time.DateOnly), "seconds": seconds, "pages": pages}, want, nil)
	}
	session("a", 1, 60, 2, 204)
	session("a", 1, 600, 20, 204) // it grew
	session("a", 1, 30, 1, 204)   // a late, older report
	session("b", 2, 60, 5, 204)
	session("c", 9, 60, 5, 204)
	session("d", 1, 0, 5, 400)
	session("e", -5, 60, 5, 400)
	admin.json("PUT", "/api/books/"+id+"/readings/r", map[string]any{"finishedAt": today.UnixMilli(), "updatedAt": nowMs()}, 200, nil)
	var s store.Stats
	admin.json("GET", "/api/me/stats", nil, 200, &s)
	year := today.AddDate(0, 0, -9).Year() == today.Year()
	if s.CurrentStreak != 2 || s.LongestStreak != 2 || s.Total.Finished != 1 || year && (s.Total.Seconds != 720 || s.Total.Pages != 30 || len(s.Days) != 3) ||
		len(s.Authors) != 1 || s.Authors[0].Name != "Kishimoto" || s.Authors[0].Books != 1 {
		t.Fatalf("stats = %+v", s)
	}
	res, body := admin.do("GET", "/api/me/stats/export?of=days", nil)
	if res.StatusCode != 200 || !strings.HasPrefix(string(body), "day,title,authors,minutes,pages\n") || strings.Count(string(body), "\n") != 4 ||
		!strings.Contains(string(body), "'=Naruto,Kishimoto,10.0,20") {
		t.Fatalf("days = %s", body)
	}
	if _, body = admin.do("GET", "/api/me/stats/export?of=finished", nil); !strings.Contains(string(body), today.Format(time.DateOnly)) {
		t.Fatalf("finished = %s", body)
	}
	admin.json("GET", "/api/me/stats/export?of=x", nil, 400, nil)
	// Nobody else's, and only totals for an admin.
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bob", "password": pw}, 201, nil)
	bob := admin.app.device("bob", pw)
	s = store.Stats{}
	bob.json("GET", "/api/me/stats", nil, 200, &s)
	if s.Total.Seconds != 0 || len(s.Finished) != 0 {
		t.Fatalf("another reader's stats = %+v", s)
	}
	bob.json("GET", "/api/admin/stats", nil, 403, nil)
	var total store.ServerStats
	admin.json("GET", "/api/admin/stats", nil, 200, &total)
	if total != (store.ServerStats{Readers: 1, Seconds: 720, Pages: 30, Finished: 1}) {
		t.Fatalf("server totals = %+v", total)
	}
}

func TestReadingLists(t *testing.T) {
	app, admin, ids := comicApp(t, "")
	var l listDetail
	admin.json("POST", "/api/lists", map[string]any{"name": "Best of", "entries": []map[string]any{
		{"bookId": ids["Bleach Vol. 1"]}, {"bookId": ids["Naruto Vol. 2"]}, {"bookId": ids["Bleach Vol. 1"]}}}, 201, &l)
	if l.Entries != 2 || l.Books != 2 || l.Continue == nil || l.Continue.Title != "Bleach Vol. 1" || !l.Mine {
		t.Fatalf("list = %+v", l)
	}
	next := func(book string) string {
		var n struct{ Next *bookSummary }
		admin.json("GET", "/api/books/"+ids[book]+"/next?list="+l.ID, nil, 200, &n)
		if n.Next == nil {
			return ""
		}
		return n.Next.Title
	}
	if got := []string{next("Bleach Vol. 1"), next("Naruto Vol. 2"), next("Naruto Vol. 1")}; !slices.Equal(got, []string{"Naruto Vol. 2", "", ""}) {
		t.Fatalf("next in the list = %q", got)
	}
	// Private until an admin shares it; then others read it but don't change it.
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bob", "password": pw}, 201, nil)
	bob := app.device("bob", pw)
	bob.json("GET", "/api/lists/"+l.ID, nil, 404, nil)
	var mine listDetail
	bob.json("POST", "/api/lists", map[string]any{"name": "Bob's", "shared": true}, 400, nil)
	bob.json("POST", "/api/lists", map[string]any{"name": "Bob's"}, 201, &mine)
	admin.json("PATCH", "/api/lists/"+l.ID, map[string]any{"shared": true}, 200, &l)
	bob.json("GET", "/api/lists/"+l.ID, nil, 200, &mine)
	if mine.Mine || mine.Books != 2 || mine.Owner != "ada" {
		t.Fatalf("a shared list to another reader = %+v", mine)
	}
	bob.json("PATCH", "/api/lists/"+l.ID, map[string]any{"name": "Mine now"}, 403, nil)
	bob.json("DELETE", "/api/lists/"+l.ID, nil, 404, nil)

	// A CBL file: one entry matches now, one after its issue arrives.
	r := app.sc.Roots()[0]
	if _, err := app.st.DB.Exec(`UPDATE libraries SET kind = 'comics' WHERE id = ?`, r.ID); err != nil {
		t.Fatal(err)
	}
	if err := app.sc.Update(r.WithKind(store.KindComics), func() error { return nil }); err != nil {
		t.Fatal(err)
	}
	catalogComic(t, filepath.Join(r.Path, "Thor (2014) 001 (2014).cbz"), "", "", "")
	catalogComic(t, filepath.Join(r.Path, "Thor (1966) 001 (1966).cbz"), "", "", "")
	app.rescan(t)
	const cblFile = `<?xml version="1.0"?><ReadingList><Name>Crossover</Name><Books>
		<Book Series="Thor" Number="1" Volume="2014" Year="2014"><Id>x</Id></Book>
		<Book Series="Nobody Has This" Number="7" Volume="1990" Year="1990" /></Books></ReadingList>`
	res, body := admin.request("POST", "/api/lists/import?filename=x.cbl", strings.NewReader(cblFile), "application/xml")
	l = listDetail{}
	if err := json.Unmarshal(body, &l); err != nil || res.StatusCode != 201 {
		t.Fatalf("import: %d %s", res.StatusCode, body)
	}
	if l.Name != "Crossover" || l.Entries != 2 || l.Books != 1 || l.Items[0].Book == nil || l.Items[0].Book.Year == nil || *l.Items[0].Book.Year != 2014 ||
		l.Items[1].Book != nil || l.Items[1].Series != "Nobody Has This" {
		t.Fatalf("imported = %s", body)
	}
	catalogComic(t, filepath.Join(r.Path, "Nobody Has This 007 (1990).cbz"), "", "", "")
	app.rescan(t)
	admin.json("GET", "/api/lists/"+l.ID, nil, 200, &l)
	if l.Books != 2 {
		t.Fatalf("the missing issue arrived but isn't in the list: %+v", l.Items)
	}
	if res, _ := admin.request("POST", "/api/lists/import", strings.NewReader("<html/>"), "application/xml"); res.StatusCode != 422 {
		t.Fatalf("a page of HTML as a list: %d", res.StatusCode)
	}
	admin.json("DELETE", "/api/lists/"+l.ID, nil, 204, nil)
	admin.json("GET", "/api/lists/"+l.ID, nil, 404, nil)
}

func TestDeleteReplaceAndHide(t *testing.T) {
	uploads := t.TempDir()
	app, admin, ids := comicApp(t, uploads)
	// Books in a read-only folder can be hidden, not deleted.
	bleach := ids["Bleach Vol. 1"]
	admin.json("DELETE", "/api/admin/books/"+bleach, nil, 409, nil)
	admin.json("POST", "/api/admin/books/hide", map[string]any{"books": []string{bleach}, "hidden": true}, 204, nil)
	app.rescan(t)
	if booksByTitle(admin)["Bleach Vol. 1"] != "" {
		t.Fatal("a hidden book is listed")
	}
	var hidden []store.HiddenBook
	admin.json("GET", "/api/admin/books/hidden", nil, 200, &hidden)
	if len(hidden) != 1 || hidden[0].ID != bleach {
		t.Fatalf("hidden = %+v", hidden)
	}
	admin.json("POST", "/api/admin/books/hide", map[string]any{"books": []string{bleach}, "hidden": false}, 204, nil)
	if booksByTitle(admin)["Bleach Vol. 1"] != bleach {
		t.Fatal("a book shown again isn't listed")
	}

	send := func(method, path, title string) (*http.Response, []byte) {
		file := filepath.Join(t.TempDir(), "x.cbz")
		catalogComic(t, file, title, "", "")
		data, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		return admin.request(method, path, bytes.NewReader(data), "application/octet-stream")
	}
	var up struct{ ID string }
	res, body := send("POST", "/api/admin/uploads?filename=Mine.cbz", "One")
	if res.StatusCode != 201 || json.Unmarshal(body, &up) != nil {
		t.Fatalf("upload: %d %s", res.StatusCode, body)
	}
	admin.json("PUT", "/api/books/"+up.ID+"/marks/m", map[string]any{"kind": "bookmark", "locator": map[string]any{"href": "1.png", "type": "image/png"}, "createdAt": 1, "updatedAt": nowMs()}, 200, nil)
	before, err := app.st.Book(context.Background(), up.ID)
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"Mine.cbz", "Mine better.cbz"} {
		if res, body = send("PUT", "/api/admin/books/"+up.ID+"/file?filename="+url.QueryEscape(name), "Two "+name); res.StatusCode != 200 {
			t.Fatalf("replace with %s: %d %s", name, res.StatusCode, body)
		}
		after, err := app.st.Book(context.Background(), up.ID)
		if err != nil || after.RelPath != name || after.Fingerprint == before.Fingerprint {
			t.Fatalf("replaced = %+v, %v", after, err)
		}
	}
	app.rescan(t)
	files, _ := os.ReadDir(uploads)
	if len(files) != 1 || files[0].Name() != "Mine better.cbz" {
		t.Fatalf("uploads = %v", files)
	}
	var feed struct{ Changes []store.SyncItem }
	admin.json("GET", "/api/sync?marks=1", nil, 200, &feed)
	if len(feed.Changes) != 1 || feed.Changes[0].BookID != up.ID {
		t.Fatalf("the bookmark didn't stay: %+v", feed)
	}
	epub, err := os.ReadFile("../../../testdata/library/Books/jane-austen_persuasion.epub")
	if err == nil { // the generated test library is there
		if res, _ := admin.request("PUT", "/api/admin/books/"+up.ID+"/file?filename=p.epub", bytes.NewReader(epub), ""); res.StatusCode != 422 {
			t.Fatalf("an EPUB in a comic's place: %d", res.StatusCode)
		}
	}
	admin.json("DELETE", "/api/admin/books/"+up.ID, nil, 204, nil)
	admin.json("GET", "/api/books/"+up.ID, nil, 404, nil)
	if files, _ = os.ReadDir(uploads); len(files) != 0 {
		t.Fatalf("uploads after deleting = %v", files)
	}
}

func TestDuplicates(t *testing.T) {
	app, admin, ids := comicApp(t, "")
	dir := app.sc.Roots()[0].Path
	if err := os.Mkdir(filepath.Join(dir, "Other"), 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := app.st.DB.Exec(`UPDATE books SET fingerprint = id`); err != nil { // the test's files are alike
		t.Fatal(err)
	}
	catalogComic(t, filepath.Join(dir, "Other", "Naruto v1 (better scan).cbz"), "Naruto", "Again", "")
	app.rescan(t)
	var d struct {
		Groups [][]store.Copy
		Total  int
	}
	admin.json("GET", "/api/admin/books/duplicates", nil, 200, &d)
	if d.Total != 1 || len(d.Groups[0]) != 2 {
		t.Fatalf("duplicates = %+v", d)
	}
	first := ids["Naruto Vol. 1"]
	second := d.Groups[0][0].ID
	if second == first {
		second = d.Groups[0][1].ID
	}
	both := []string{first, second}
	listed := func() []string {
		var list struct{ Items []bookSummary }
		admin.json("GET", "/api/books?limit=200", nil, 200, &list)
		out := []string{}
		for _, b := range list.Items {
			if slices.Contains(both, b.ID) {
				out = append(out, b.ID)
			}
		}
		slices.Sort(out)
		return out
	}
	admin.json("POST", "/api/admin/books/duplicates", map[string]any{"books": both, "shown": second}, 204, nil)
	app.rescan(t)
	if got := listed(); !slices.Equal(got, []string{second}) {
		t.Fatalf("listed after choosing the second = %v", got)
	}
	admin.json("GET", "/api/admin/books/duplicates", nil, 200, &d)
	if d.Total != 0 {
		t.Fatalf("a settled group is still asked about: %+v", d)
	}
	admin.json("GET", "/api/admin/books/duplicates?settled=1", nil, 200, &d)
	if d.Total != 1 {
		t.Fatal("a settled group can't be found again")
	}
	admin.json("POST", "/api/admin/books/duplicates", map[string]any{"books": both, "shown": ""}, 204, nil)
	app.rescan(t)
	if got := listed(); len(got) != 2 {
		t.Fatalf("listed after showing all = %v", got)
	}
	// Hiding the copy that shows brings the other back.
	admin.json("POST", "/api/admin/books/duplicates", map[string]any{"books": both, "shown": second}, 204, nil)
	admin.json("POST", "/api/admin/books/hide", map[string]any{"books": []string{second}, "hidden": true}, 204, nil)
	if got := listed(); !slices.Equal(got, []string{first}) {
		t.Fatalf("listed after hiding the copy shown = %v", got)
	}
	admin.json("POST", "/api/admin/books/duplicates", map[string]any{"books": both, "shown": "x"}, 400, nil)
}

// roundTrip answers requests in place of the internet, and keeps them.
type roundTrip struct {
	seen   []*http.Request
	bodies []string
	answer func(r *http.Request, body string) (int, string)
}

func (rt *roundTrip) RoundTrip(r *http.Request) (*http.Response, error) {
	var body []byte
	if r.Body != nil {
		body, _ = io.ReadAll(r.Body)
	}
	rt.seen = append(rt.seen, r)
	rt.bodies = append(rt.bodies, string(body))
	status, text := rt.answer(r, string(body))
	return &http.Response{StatusCode: status, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(text)), Request: r}, nil
}

func TestSources(t *testing.T) {
	var picture bytes.Buffer
	if err := png.Encode(&picture, image.NewRGBA(image.Rect(0, 0, 300, 450))); err != nil {
		t.Fatal(err)
	}
	net := &roundTrip{answer: func(r *http.Request, body string) (int, string) {
		switch {
		case r.URL.Host == "covers.openlibrary.org", r.URL.Host == "s4.anilist.co":
			return 200, picture.String()
		case r.URL.Path == "/search.json":
			return 200, `{"docs":[{"key":"/works/OL1W","title":"Middlemarch","author_name":["George Eliot"],"first_publish_year":1871,"publisher":["A","B"],"subject":["Fiction"],"cover_i":7},{"key":"/bad/1","title":"x"}]}`
		case r.URL.Path == "/works/OL1W.json":
			return 200, `{"description":{"type":"/type/text","value":"A study of <i>provincial</i> life."}}`
		case r.URL.Host == "graphql.anilist.co":
			return 200, `{"data":{"Page":{"media":[{"id":20,"siteUrl":"https://anilist.co/manga/20","title":{"romaji":"NARUTO"},"startDate":{"year":1999},"description":"Ninja.<br><br>More.","genres":["Action"],
				"tags":[{"name":"Ninja","rank":90},{"name":"Twist","rank":90,"isMediaSpoiler":true}],"coverImage":{"extraLarge":"https://s4.anilist.co/x.jpg"},
				"staff":{"edges":[{"role":"Story & Art","node":{"name":{"full":"Masashi Kishimoto"}}},{"role":"Assistant","node":{"name":{"full":"Nobody"}}}]}}]}}}`
		case r.URL.Host == "comicvine.gamespot.com" && r.URL.Query().Get("api_key") == "good":
			return 200, `{"status_code":1,"results":[{"id":5,"name":"","issue_number":"1","cover_date":"1966-03-01","deck":"d","volume":{"name":"Thor"},"image":{"super_url":""}}]}`
		case r.URL.Host == "comicvine.gamespot.com":
			return 200, `{"status_code":100,"results":[]}`
		}
		return 404, ""
	}}
	_, admin, ids := comicApp(t, "", func(o *Options) { o.Online = &http.Client{Transport: net} })
	// Nothing leaves until a source is turned on.
	admin.json("GET", "/api/admin/sources/openlibrary/search?q=middlemarch", nil, 403, nil)
	admin.json("GET", "/api/admin/sources/openlibrary/matches/OL1W", nil, 403, nil)
	if len(net.seen) != 0 {
		t.Fatalf("asked %v while off", net.seen[0].URL)
	}
	admin.json("PUT", "/api/admin/sources/openlibrary", map[string]any{"enabled": true}, 200, nil)
	var found []map[string]any
	admin.json("GET", "/api/admin/sources/openlibrary/search?q=middlemarch", nil, 200, &found)
	if len(found) != 1 || found[0]["title"] != "Middlemarch" || found[0]["publisher"] != nil || found[0]["hasCover"] != true {
		t.Fatalf("Open Library = %v", found)
	}
	var m map[string]any
	admin.json("GET", "/api/admin/sources/openlibrary/matches/OL1W", nil, 200, &m)
	if m["description"] != "A study of provincial life." {
		t.Fatalf("match = %v", m)
	}
	id := ids["Naruto Vol. 1"]
	var a detailsAnswer
	admin.json("PUT", "/api/admin/books/"+id+"/cover?source=openlibrary&match=OL1W", nil, 200, &a)
	if !slices.Equal(a.Locked, []string{"cover"}) {
		t.Fatalf("locked = %v", a.Locked)
	}
	admin.json("PUT", "/api/admin/sources/anilist", map[string]any{"enabled": true}, 200, nil)
	admin.json("GET", "/api/admin/sources/anilist/search?q=naruto", nil, 200, &found)
	if text := fmt.Sprint(found); len(found) != 1 || !strings.Contains(text, "Masashi Kishimoto") || strings.Contains(text, "Twist") || strings.Contains(text, "Nobody") ||
		found[0]["description"] != "Ninja.\n\nMore." || found[0]["title"] != "NARUTO" {
		t.Fatalf("AniList = %v", found)
	}
	// ComicVine needs the admin's key, which is never sent back.
	admin.json("PUT", "/api/admin/sources/comicvine", map[string]any{"enabled": true}, 400, nil)
	admin.json("PUT", "/api/admin/sources/comicvine", map[string]any{"enabled": true, "key": "bad-secret"}, 200, nil)
	admin.json("GET", "/api/admin/sources/comicvine/search?q=thor", nil, 502, nil)
	if _, body := admin.do("GET", "/api/admin/sources", nil); strings.Contains(string(body), "bad-secret") || !strings.Contains(string(body), `"hasKey":true`) {
		t.Fatalf("sources = %s", body)
	}
	admin.json("PUT", "/api/admin/sources/comicvine", map[string]any{"enabled": true, "key": "good"}, 200, nil)
	admin.json("GET", "/api/admin/sources/comicvine/search?q=thor", nil, 200, &found)
	if found[0]["title"] != "Thor #1" || found[0]["year"] != 1966.0 || found[0]["month"] != 3.0 {
		t.Fatalf("ComicVine = %v", found)
	}
	// Every request went over HTTPS and said nothing about this server's users.
	for i, r := range net.seen {
		if r.URL.Scheme != "https" || strings.Contains(r.URL.String()+net.bodies[i]+fmt.Sprint(r.Header), "ada") {
			t.Errorf("sent %s %v", r.URL, r.Header)
		}
	}
}

func TestNotices(t *testing.T) {
	net := &roundTrip{answer: func(*http.Request, string) (int, string) { return 200, "ok" }}
	app, admin, _ := comicApp(t, "", func(o *Options) { o.Online = &http.Client{Transport: net} })
	admin.json("POST", "/api/admin/notices/test", nil, 400, nil)
	admin.json("PUT", "/api/admin/notices", map[string]any{"ntfy": "https://ntfy.example"}, 400, nil)
	admin.json("PUT", "/api/admin/notices", map[string]any{"webhook": "javascript:x"}, 400, nil)
	admin.json("PUT", "/api/admin/notices", map[string]any{"webhook": "https://hook.example/x?key=1", "ntfy": "https://ntfy.example/sub/books"}, 200, nil)
	admin.json("POST", "/api/admin/notices/test", nil, 204, nil)
	if len(net.seen) != 2 || net.seen[1].URL.String() != "https://ntfy.example/sub" || !strings.Contains(net.bodies[1], `"topic":"books"`) ||
		!strings.Contains(net.bodies[0], `"event":"books.added"`) {
		t.Fatalf("sent %v %v", net.seen, net.bodies)
	}
	var got []store.AddedBook
	app.sc.OnAdded(func(b []store.AddedBook) { got = append(got, b...) })
	app.rescan(t)
	if len(got) != 0 {
		t.Fatalf("nothing arrived, but was told of %v", got)
	}
	catalogComic(t, filepath.Join(app.sc.Roots()[0].Path, "Naruto v9.cbz"), "", "", "")
	app.rescan(t)
	if len(got) != 1 || got[0].Title != "Naruto Vol. 9" || got[0].Series != "Naruto" {
		t.Fatalf("told of %+v", got)
	}
}

// A cursor from before a restore is ahead of the feed: the lower one that comes back
// tells the client to read everything again.
func TestSyncCursorAheadOfTheFeed(t *testing.T) {
	_, admin, ids := comicApp(t, "")
	admin.json("PUT", "/api/books/"+ids["Naruto Vol. 1"]+"/state", map[string]any{"opened": true, "updatedAt": nowMs()}, 200, nil)
	var all, ahead, level struct {
		Changes    []store.SyncItem
		NextCursor int64
		History    string
	}
	admin.json("GET", "/api/sync?since=0", nil, 200, &all)
	admin.json("GET", "/api/sync?since=999", nil, 200, &ahead)
	admin.json("GET", fmt.Sprintf("/api/sync?since=%d", all.NextCursor), nil, 200, &level)
	if len(all.Changes) != 1 || all.History == "" || ahead.History != all.History {
		t.Fatalf("the feed = %+v, then %+v", all, ahead)
	}
	if len(ahead.Changes) != 0 || ahead.NextCursor != all.NextCursor || level.NextCursor != all.NextCursor {
		t.Fatalf("since=999 gives %d and since=%d gives %d", ahead.NextCursor, all.NextCursor, level.NextCursor)
	}
}
