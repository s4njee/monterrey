package httpapi

import (
	"encoding/json"
	"net/http"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/store"
)

// Private books and libraries stay out of whatever lists books until the PIN is given (B14.10).
func TestPrivateShelves(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	dir := app.sc.Roots()[0].Path
	for _, name := range []string{"Hush v1.cbz", "Hush v2.cbz", "Loud v1.cbz"} {
		catalogComic(t, filepath.Join(dir, name), "", "", "")
	}
	app.setKind(t, store.KindManga)
	var all struct{ Items []bookSummary }
	admin.json("GET", "/api/books?sort=title", nil, 200, &all)
	if len(all.Items) != 3 {
		t.Fatalf("books: %v", titles(all.Items))
	}
	hush, hush2, loud := all.Items[0].ID, all.Items[1].ID, all.Items[2].ID

	// Read, finish, collect and list a book, so that every list has a reason to hold it.
	now := time.Now().UnixMilli()
	admin.json("PUT", "/api/books/"+hush+"/state", map[string]any{"status": "finished", "updatedAt": now}, 200, nil)
	admin.json("PUT", "/api/books/"+hush+"/collection", map[string]any{"name": "Kept", "updatedAt": now}, 200, nil)
	admin.json("PUT", "/api/books/"+hush+"/sessions/one-session", map[string]any{"day": time.Now().UTC().Format(time.DateOnly), "seconds": 600, "pages": 4}, 204, nil)
	admin.json("PUT", "/api/books/"+hush+"/marks/a-note", map[string]any{"kind": "pageNote", "note": "Hush", "createdAt": now, "updatedAt": now,
		"locator": map[string]any{"href": "2.png", "type": "image/png", "locations": map[string]any{"position": 1}}}, 200, nil)
	var list listDetail
	admin.json("POST", "/api/lists", map[string]any{"name": "Both", "entries": []map[string]any{
		{"bookId": loud}, {"bookId": hush, "series": "Hush", "number": "1"}, {"bookId": hush2}}}, 201, &list)

	// Nothing is private, or can be, before there's a PIN.
	var state privateState
	admin.json("GET", "/api/me/private", nil, 200, &state)
	if state.On || state.Unlocked {
		t.Fatalf("to begin with: %+v", state)
	}
	admin.json("PATCH", "/api/me/private", map[string]any{"private": true, "books": []string{hush}}, 409, nil)
	admin.json("POST", "/api/me/private/unlock", map[string]any{"pin": "1234"}, 409, nil)
	admin.json("PUT", "/api/me/private", map[string]any{"new": "123"}, 400, nil)
	admin.json("PUT", "/api/me/private", map[string]any{"new": "2468"}, 200, &state)
	admin.json("PATCH", "/api/me/private", map[string]any{"private": true, "books": []string{hush, hush2, "no-such-book"}}, 200, &state)
	if !state.On || !state.Unlocked || len(state.Books) != 2 {
		t.Fatalf("after marking: %+v", state)
	}
	// A browser hides the copies it keeps by asking about them, locked or not.
	for _, path := range []string{"unlock", "lock"} {
		admin.json("POST", "/api/me/private/"+path, map[string]any{"pin": "2468"}, 200, nil)
		var kept privateState
		admin.json("GET", "/api/me/private?of="+hush+","+loud+",no-such-book", nil, 200, &kept)
		if !slices.Equal(kept.Private, []string{hush}) || path == "lock" && kept.Books != nil {
			t.Fatalf("asked about, after %s: %+v", path, kept)
		}
	}
	admin.json("POST", "/api/me/private/unlock", map[string]any{"pin": "2468"}, 200, nil)

	// The routes that list books, with what each needs.
	query := map[string]string{"/api/me/items": "?kind=filter", "/api/dictionaries/lookup": "?word=x", "/api/me/stats/export": "?of=finished"}
	paths := []string{"/api/series/" + all.Items[0].Series + "x", "/api/lists/" + list.ID, "/api/me/stats/export?of=days",
		"/api/me/history?of=all", "/api/books?q=Hush", "/api/books?collection=Kept", "/api/series?q=Hush", "/api/books/zip?book=" + hush}
	for _, rt := range routes {
		if rt.method == "GET" && rt.access == user && !strings.Contains(rt.pattern, "{") && rt.pattern != "/api/sync" && !strings.HasPrefix(rt.pattern, "/api/me/private") {
			paths = append(paths, rt.pattern+query[rt.pattern])
		}
	}
	for _, role := range []string{"author", "genre", "series", "publisher"} {
		paths = append(paths, "/api/browse/"+role)
	}
	leaks := func(c *client) []string {
		var out []string
		for _, p := range paths {
			if _, data := c.do("GET", p, nil); strings.Contains(string(data), hush) && !strings.HasPrefix(p, "/api/lists/") || strings.Contains(string(data), "Hush") {
				out = append(out, p)
			}
		}
		return out
	}
	if got := leaks(admin); len(got) < 9 || !slices.Contains(got, "/api/notes") {
		t.Fatalf("while unlocked only these show the book: %v", got)
	}
	// Reading apps can't ask for the PIN, so the catalog leaves it out even now.
	reader := app.device("ada", pw)
	for _, shelf := range []string{"finished", "all", "series", "lists", "lists?id=" + list.ID} {
		for _, version := range []string{"v1", "v2"} {
			res, data := reader.do("GET", "/opds/"+version+"/"+shelf, nil)
			if res.StatusCode != 200 || strings.Contains(string(data), "Hush") || strings.Contains(string(data), hush) {
				t.Errorf("OPDS %s %s shows it: %d %s", version, shelf, res.StatusCode, data)
			}
			if strings.HasPrefix(shelf, "lists?") && !strings.Contains(string(data), "Loud") {
				t.Errorf("OPDS %s leaves out the rest of the list: %s", version, data)
			}
		}
	}
	admin.json("POST", "/api/me/private/lock", nil, 200, &state)
	if got := leaks(admin); len(got) > 0 {
		t.Errorf("while locked these still show it: %v", got)
	}
	state = privateState{}
	admin.json("GET", "/api/me/private", nil, 200, &state)
	if !state.On || state.Unlocked || state.Books != nil {
		t.Errorf("locked: %+v", state)
	}
	admin.json("PATCH", "/api/me/private", map[string]any{"private": false, "books": []string{hush}}, 403, nil)

	// By its address, and to devices that sync, it's still there.
	admin.json("GET", "/api/books/"+hush, nil, 200, nil)
	if _, data := admin.do("GET", "/api/sync", nil); !strings.Contains(string(data), hush) {
		t.Error("sync lost the private book's changes")
	}
	// A list keeps the entry when it's saved as shown, and reading on passes over it.
	admin.json("GET", "/api/lists/"+list.ID, nil, 200, &list)
	if list.Books != 1 || list.Items[1].Series != privateEntry || list.Items[1].Number != "" {
		t.Errorf("the list: %+v", list)
	}
	var entries []store.ListEntry
	for _, e := range list.Items {
		entries = append(entries, e.ListEntry)
	}
	admin.json("PATCH", "/api/lists/"+list.ID, map[string]any{"entries": entries}, 200, nil)
	var next map[string]any
	admin.json("GET", "/api/books/"+loud+"/next?list="+list.ID, nil, 200, &next)
	if data, _ := json.Marshal(next); strings.Contains(string(data), hush) {
		t.Errorf("next in the list: %s", data)
	}

	// Another browser and a script's token are locked apart from this one. The app is
	// told what to hide, and may ask for everything.
	other := app.web()
	other.json("POST", "/api/auth/login", map[string]any{"username": "ada", "password": pw, "client": "web"}, 200, nil)
	admin.json("POST", "/api/me/private/unlock", map[string]any{"pin": "0000"}, 403, nil)
	admin.json("POST", "/api/me/private/unlock", map[string]any{"pin": "2468"}, 200, &state)
	if got := leaks(other); len(got) > 0 {
		t.Errorf("another browser shows it: %v", got)
	}
	app2 := app.device("ada", pw)
	state = privateState{}
	app2.json("GET", "/api/me/private", nil, 200, &state)
	if state.Unlocked || len(state.Books) != 2 {
		t.Errorf("the app is told %+v", state)
	}
	count := func(c *client, include bool) int {
		req, _ := http.NewRequest("GET", app.srv.URL+"/api/books", nil)
		if c.token != "" {
			req.Header.Set("Authorization", "Bearer "+c.token)
		}
		if include {
			req.Header.Set(privateHeader, "include")
		}
		h := c.http
		if h == nil {
			h = http.DefaultClient
		}
		res, err := h.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		var got struct{ Total int }
		_ = json.NewDecoder(res.Body).Decode(&got)
		return got.Total
	}
	if a, b, c := count(app2, false), count(app2, true), count(other, true); a != 1 || b != 3 || c != 1 {
		t.Errorf("the app %d, asking for everything %d, a browser asking %d", a, b, c)
	}

	// A library, a changed PIN, a forgotten one, and turning it off.
	admin.json("PATCH", "/api/me/private", map[string]any{"private": true, "libraries": []int64{app.sc.Roots()[0].ID}}, 200, &state)
	var libs []map[string]any
	other.json("GET", "/api/libraries", nil, 200, &libs)
	if len(libs) != 0 || count(other, false) != 0 {
		t.Errorf("the private library shows: %v", libs)
	}
	admin.json("PUT", "/api/me/private", map[string]any{"new": "13579"}, 403, nil)
	admin.json("PUT", "/api/me/private", map[string]any{"new": "13579", "pin": "2468"}, 200, nil)
	other.json("POST", "/api/me/private/unlock", map[string]any{"password": "not this one"}, 403, nil)
	other.json("POST", "/api/me/private/off", map[string]any{"password": pw}, 200, &state)
	if state.On || count(app2, false) != 3 {
		t.Errorf("turned off: %+v", state)
	}
}

func TestPrivatePINLimitAndTime(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	admin.json("PUT", "/api/me/private", map[string]any{"new": "2468"}, 200, nil)
	statuses := []int{}
	for range 11 {
		res, _ := admin.do("POST", "/api/me/private/unlock", map[string]any{"pin": "0000"})
		statuses = append(statuses, res.StatusCode)
	}
	if statuses[9] != 403 || statuses[10] != 429 || slices.Contains(statuses[:10], 429) {
		t.Errorf("wrong PINs: %v", statuses)
	}

	var u unlockedShelves
	at := time.Now()
	u.set(1, true, at)
	if !u.open(1, at.Add(29*time.Minute)) || !u.open(1, at.Add(58*time.Minute)) || u.open(1, at.Add(89*time.Minute)) || u.open(2, at) {
		t.Error("shelves stay open for 30 minutes after they were last used")
	}
}
