package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/store"
)

func TestSyncAcrossSessions(t *testing.T) {
	app := newApp(t, true, nil)
	web := app.setupAdmin()
	mobile := app.device("ada", pw)
	var list struct{ Items []summary }
	mobile.json("GET", "/api/books?q=middlemarch", nil, 200, &list)
	if len(list.Items) != 1 {
		t.Fatal("middlemarch fixture missing")
	}
	path := "/api/books/" + list.Items[0].ID
	base := time.Now().Add(-time.Minute).UnixMilli()
	early := json.RawMessage(`{"href":"epub/text/chapter-2.xhtml","type":"application/xhtml+xml","locations":{"position":15,"totalProgression":0.02}}`)
	late := json.RawMessage(`{"href":"epub/text/chapter-40.xhtml","type":"application/xhtml+xml","locations":{"position":341,"totalProgression":0.4}}`)
	position := func(locator json.RawMessage, progression float64, time int64) map[string]any {
		return map[string]any{"locator": locator, "updatedAt": time, "totalProgression": progression}
	}
	type feed struct {
		Changes    []store.SyncItem
		NextCursor int64
		HasMore    bool
	}
	var state store.Progress
	mobile.json("PUT", path+"/progress", position(early, 0.02, base), 200, nil)
	web.json("GET", path+"/progress", nil, 200, &state)
	if state.ProgressUpdated != base || state.ReceivedAt < base || state.DeviceName != "Pixel Tablet" || state.DeviceID <= 0 {
		t.Fatalf("progress attribution: %+v", state)
	}
	web.json("PUT", path+"/progress", position(late, 0.4, base+20), 200, nil)
	web.json("PUT", path+"/state", map[string]any{"status": "finished", "updatedAt": base + 30}, 200, nil)
	mobile.json("PUT", path+"/state", map[string]any{"status": "reading", "opened": true, "updatedAt": base + 10}, 200, nil)
	mobile.json("PUT", path+"/progress", position(early, 0.02, base+20), 200, &state)
	if string(state.Locator) != string(late) || state.TotalProgression != 0.4 {
		t.Fatalf("a tie changed the winning position: %+v", state)
	}
	bad := position(early, 0.02, base+40)
	bad["deviceId"] = state.DeviceID
	mobile.json("PUT", path+"/progress", bad, 400, nil)
	mobile.json("PUT", path+"/progress", position(early, 1.2, base), 400, nil)

	var initial feed
	mobile.json("GET", "/api/sync", nil, 200, &initial)
	if len(initial.Changes) != 1 || initial.HasMore || initial.NextCursor == 0 {
		t.Fatalf("initial feed = %+v", initial)
	}
	var book store.SyncBook
	if err := json.Unmarshal(initial.Changes[0].Value, &book); err != nil {
		t.Fatal(err)
	}
	if book.Status != "finished" || book.OpenedUpdated != base+10 || book.LastOpenedAt == nil ||
		*book.LastOpenedAt != (base+10)/1000 || book.ProgressUpdated != base+20 {
		t.Fatalf("independent field clocks = %+v", book)
	}

	annotation := path + "/highlights/portable-quote"
	anchor := json.RawMessage(`{"href":"epub/text/chapter-2.xhtml","type":"application/xhtml+xml","locations":{"cssSelector":"p:nth-of-type(1)"},"text":{"before":"The ","highlight":"selected passage","after":" continues."}}`)
	mobile.json("PUT", annotation, map[string]any{"locator": anchor, "note": "Tablet note", "updatedAt": base + 40}, 200, nil)
	var annotations []store.SyncItem
	web.json("GET", path+"/highlights", nil, 200, &annotations)
	if len(annotations) != 1 || annotations[0].UpdatedAt != base+40 {
		t.Fatalf("web highlights = %+v", annotations)
	}
	web.json("PUT", annotation, map[string]any{"locator": anchor, "note": "Browser note", "color": "sage", "updatedAt": base + 50}, 200, nil)
	var updates feed
	cursor := "/api/sync?since=" + strconv.FormatInt(initial.NextCursor, 10)
	mobile.json("GET", cursor, nil, 200, &updates)
	if len(updates.Changes) != 1 || updates.Changes[0].Kind != "highlight" {
		t.Fatalf("delta = %+v", updates)
	}
	var value struct {
		Note    string
		Color   string
		Locator json.RawMessage
	}
	if err := json.Unmarshal(updates.Changes[0].Value, &value); err != nil {
		t.Fatal(err)
	}
	if value.Note != "Browser note" || value.Color != "sage" || string(value.Locator) != string(anchor) {
		t.Fatalf("highlight = %+v", value)
	}

	// A style and tags (B7.3), which a client from before them doesn't take away.
	styled := func(want string, at int64, fields map[string]any) {
		t.Helper()
		var item store.SyncItem
		fields["locator"], fields["updatedAt"] = anchor, at
		mobile.json("PUT", annotation, fields, 200, &item)
		var got struct {
			Style string
			Tags  []string
		}
		if err := json.Unmarshal(item.Value, &got); err != nil {
			t.Fatal(err)
		}
		if s := got.Style + " " + strings.Join(got.Tags, ","); s != want {
			t.Fatalf("style and tags = %q, want %q", s, want)
		}
	}
	styled("underline Éire,to read", base+51, map[string]any{"style": "underline", "tags": []string{"Éire", "to read"}})
	styled("underline Éire,to read", base+52, map[string]any{"note": "from an older app"})
	styled(" ", base+53, map[string]any{"style": "highlight", "tags": []string{}})
	for _, tags := range [][]string{{""}, {" a"}, {"a,b"}, {"a", "A"}, {strings.Repeat("é", 41)}} {
		web.json("PUT", annotation, map[string]any{"locator": anchor, "tags": tags, "updatedAt": base + 54}, 400, nil)
	}
	web.json("PUT", annotation, map[string]any{"locator": anchor, "style": "bold", "updatedAt": base + 54}, 400, nil)

	web.json("PUT", annotation, map[string]any{"deleted": true, "updatedAt": base + 60}, 200, nil)
	var deletion store.SyncItem
	mobile.json("PUT", annotation, map[string]any{"locator": anchor, "updatedAt": base + 59}, 200, &deletion)
	if deletion.UpdatedAt != base+60 || string(deletion.Value) != `{"deleted":true}` {
		t.Fatalf("stale edit resurrected a highlight: %+v", deletion)
	}
	mobile.json("PUT", path+"/collection", map[string]any{"name": "Book club", "updatedAt": base + 70}, 200, nil)
	web.json("GET", "/api/sync?since="+strconv.FormatInt(updates.NextCursor, 10), nil, 200, &updates)
	if len(updates.Changes) != 2 || updates.Changes[1].ID != "Book club" {
		t.Fatalf("deletion and membership delta = %+v", updates)
	}
	cursor = "/api/sync?since=" + strconv.FormatInt(updates.NextCursor, 10)
	web.json("GET", cursor, nil, 200, &updates)
	if len(updates.Changes) != 0 {
		t.Fatalf("cursor repeated changes: %+v", updates)
	}

	web.json("POST", "/api/admin/users", map[string]any{"username": "other", "password": pw}, 201, nil)
	other := app.device("other", pw)
	other.json("GET", "/api/sync", nil, 200, &updates)
	if len(updates.Changes) != 0 {
		t.Fatal("sync exposed another reader's records")
	}
	var collections []store.CollectionSummary
	web.json("GET", "/api/collections", nil, 200, &collections)
	if len(collections) != 1 || collections[0] != (store.CollectionSummary{Name: "Book club", Books: 1}) {
		t.Fatalf("web collections = %+v", collections)
	}
	const shelf = "/api/books?collection=Book+club"
	web.json("GET", shelf, nil, 200, &list)
	if len(list.Items) != 1 || "/api/books/"+list.Items[0].ID != path {
		t.Fatalf("collection shelf = %+v", list.Items)
	}
	other.json("GET", "/api/collections", nil, 200, &collections)
	other.json("GET", shelf, nil, 200, &list)
	if len(collections) != 0 || len(list.Items) != 0 {
		t.Fatal("collection shelves exposed another reader's memberships")
	}
	mobile.json("PUT", path+"/collection", map[string]any{"name": "Book club", "deleted": true, "updatedAt": base + 75}, 200, nil)
	web.json("GET", "/api/collections", nil, 200, &collections)
	web.json("GET", shelf, nil, 200, &list)
	if len(collections) != 0 || len(list.Items) != 0 {
		t.Fatal("a deleted membership stayed on the shelf")
	}
	(&client{app: app}).json("GET", "/api/sync", nil, http.StatusUnauthorized, nil)
	web.csrf = false
	web.json("PUT", annotation, map[string]any{"deleted": true, "updatedAt": base + 80}, 403, nil)
}

// Bookmarks and page notes sync as marks (PR-8), only to clients that ask: older
// apps stop at a kind of change they don't know.
func TestMarksSyncToClientsThatAsk(t *testing.T) {
	app := newApp(t, true, nil)
	app.setupAdmin()
	tablet := app.device("ada", pw)
	var list struct{ Items []summary }
	tablet.json("GET", "/api/books?q=middlemarch", nil, 200, &list)
	if len(list.Items) != 1 {
		t.Fatal("middlemarch fixture missing")
	}
	path := "/api/books/" + list.Items[0].ID + "/marks/"
	now := time.Now().Add(-time.Minute).UnixMilli()
	place := json.RawMessage(`{"href":"epub/text/chapter-2.xhtml","type":"application/xhtml+xml","locations":{"position":15,"progression":0.25}}`)
	note := map[string]any{"kind": "pageNote", "locator": place, "note": " Compare with chapter 40 ", "createdAt": now, "updatedAt": now}
	tablet.json("PUT", path+"n1", note, 200, nil)
	tablet.json("PUT", path+"b1", map[string]any{"kind": "bookmark", "locator": place, "createdAt": now, "updatedAt": now}, 200, nil)

	type feed struct{ Changes []store.SyncItem }
	var old, marks feed
	tablet.json("GET", "/api/sync", nil, 200, &old)
	for _, c := range old.Changes {
		if c.Kind == "mark" {
			t.Fatalf("a client that didn't ask was sent a mark: %+v", c)
		}
	}
	tablet.json("GET", "/api/sync?marks=1", nil, 200, &marks)
	got := map[string]map[string]any{}
	for _, c := range marks.Changes {
		if c.Kind == "mark" {
			var v map[string]any
			if err := json.Unmarshal(c.Value, &v); err != nil {
				t.Fatal(err)
			}
			got[c.ID] = v
		}
	}
	if len(got) != 2 || got["n1"]["kind"] != "pageNote" || got["n1"]["note"] != "Compare with chapter 40" ||
		got["b1"]["kind"] != "bookmark" || got["b1"]["deleted"] != false {
		t.Fatalf("marks in the feed: %+v", got)
	}

	// Validation: kind, id, a place, and text for a page note.
	tablet.json("PUT", path+"n2", map[string]any{"kind": "highlight", "locator": place, "updatedAt": now}, 400, nil)
	tablet.json("PUT", path+"bad%20id", note, 400, nil)
	tablet.json("PUT", path+"n2", map[string]any{"kind": "pageNote", "locator": place, "note": "  ", "updatedAt": now}, 400, nil)
	tablet.json("PUT", path+"n2", map[string]any{"kind": "bookmark", "updatedAt": now}, 400, nil)

	// An older change loses; a deletion wins and keeps no text.
	stale := map[string]any{"kind": "pageNote", "locator": place, "note": "older", "createdAt": now, "updatedAt": now - 5}
	tablet.json("PUT", path+"n1", stale, 200, nil)
	tablet.json("PUT", path+"n1", map[string]any{"kind": "pageNote", "deleted": true, "updatedAt": now + 5}, 200, nil)
	marks = feed{}
	tablet.json("GET", "/api/sync?marks=1", nil, 200, &marks)
	for _, c := range marks.Changes {
		if c.Kind == "mark" && c.ID == "n1" && (!json.Valid(c.Value) || string(c.Value) != `{"deleted":true,"kind":"pageNote"}`) {
			t.Fatalf("deleted note = %s", c.Value)
		}
	}
}

// Renaming a device renames the positions it saved, for "Continue from" prompts (PR-3).
func TestRenameDevice(t *testing.T) {
	app := newApp(t, true, nil)
	web := app.setupAdmin()
	tablet := app.device("ada", pw)
	var list struct{ Items []summary }
	tablet.json("GET", "/api/books?q=middlemarch", nil, 200, &list)
	path := "/api/books/" + list.Items[0].ID
	locator := json.RawMessage(`{"href":"epub/text/chapter-2.xhtml","type":"application/xhtml+xml","locations":{"position":15,"totalProgression":0.02}}`)
	var state store.Progress
	tablet.json("PUT", path+"/progress", map[string]any{"locator": locator, "updatedAt": time.Now().UnixMilli(), "totalProgression": 0.02}, 200, &state)

	device := fmt.Sprintf("/api/me/devices/%d", state.DeviceID)
	tablet.json("PATCH", device, map[string]any{"name": "  "}, 400, nil)
	tablet.json("PATCH", device, map[string]any{"name": strings.Repeat("x", 65)}, 400, nil)
	tablet.json("PATCH", "/api/me/devices/999999", map[string]any{"name": "Galaxy Tab S9"}, 404, nil)
	tablet.json("PATCH", device, map[string]any{"name": " Galaxy Tab S9 "}, 204, nil)

	var devices []struct {
		ID   int64
		Name string
	}
	web.json("GET", "/api/me/devices", nil, 200, &devices)
	named := false
	for _, d := range devices {
		named = named || (d.ID == state.DeviceID && d.Name == "Galaxy Tab S9")
	}
	web.json("GET", path+"/progress", nil, 200, &state)
	if !named || state.DeviceName != "Galaxy Tab S9" {
		t.Fatalf("devices %+v, progress %+v", devices, state)
	}

	// Another user can't rename it.
	web.json("POST", "/api/admin/users", map[string]any{"username": "reader", "password": pw}, 201, nil)
	other := app.device("reader", pw)
	other.json("PATCH", device, map[string]any{"name": "Mine"}, 404, nil)
}

// The web reader lists a book's own bookmarks and page notes, in any format (B4.2).
func TestMarksOfABook(t *testing.T) {
	app := newApp(t, false, nil)
	web := app.setupAdmin()
	root := app.sc.Roots()[0].Path
	catalogComic(t, filepath.Join(root, "One.cbz"), "", "", "")
	catalogComic(t, filepath.Join(root, "Two.cbz"), "", "", "")
	app.rescan(t)
	books := booksByTitle(web)
	path := "/api/books/" + books["One"] + "/marks"
	place := json.RawMessage(`{"href":"2.png","type":"image/png","locations":{"position":1}}`)
	at := nowMs() - 1000
	mark := map[string]any{"kind": "bookmark", "locator": place, "note": "The fight", "createdAt": at, "updatedAt": at}
	web.json("PUT", path+"/b1", mark, 200, nil)
	web.json("PUT", "/api/books/"+books["Two"]+"/marks/b2", mark, 200, nil)
	web.json("PUT", path+"/n1", map[string]any{"kind": "pageNote", "locator": place, "note": "x", "createdAt": at, "updatedAt": at}, 200, nil)
	web.json("PUT", path+"/n1", map[string]any{"kind": "pageNote", "deleted": true, "updatedAt": at + 1}, 200, nil)

	list := func(c *client) string {
		var items []store.SyncItem
		c.json("GET", path, nil, 200, &items)
		out := ""
		for _, item := range items {
			var v struct {
				Kind, Note string
				Deleted    bool
			}
			if err := json.Unmarshal(item.Value, &v); err != nil {
				t.Fatal(err)
			}
			out += fmt.Sprintf("%s %s %q %v;", item.ID, v.Kind, v.Note, v.Deleted)
		}
		return out
	}
	if got := list(web); got != `b1 bookmark "The fight" false;n1 pageNote "" true;` {
		t.Fatalf("marks = %s", got)
	}
	web.json("POST", "/api/admin/users", map[string]any{"username": "bob", "password": pw}, 201, nil)
	if got := list(app.device("bob", pw)); got != "" {
		t.Fatalf("another reader sees %s", got)
	}
	web.json("GET", "/api/books/none/marks", nil, 404, nil)
}

// Every book's highlights and page notes on one page (B7.1).
func TestNotesFromEveryBook(t *testing.T) {
	app := newApp(t, false, nil)
	web := app.setupAdmin()
	root := app.sc.Roots()[0].Path
	for _, name := range []string{"The Second", "First", "Unmarked"} {
		catalogComic(t, filepath.Join(root, name+".cbz"), "", "", "")
	}
	app.rescan(t)
	books := booksByTitle(web)
	place := json.RawMessage(`{"href":"2.png","type":"image/png","locations":{"position":1}}`)
	at := nowMs() - 1000
	put := func(book, id, kind string) {
		web.json("PUT", "/api/books/"+books[book]+"/marks/"+id,
			map[string]any{"kind": kind, "locator": place, "note": id, "createdAt": at, "updatedAt": at}, 200, nil)
	}
	put("The Second", "s1", "pageNote")
	put("The Second", "s2", "pageNote")
	put("The Second", "saved", "bookmark")
	put("First", "f1", "pageNote")
	put("First", "gone", "pageNote")
	web.json("PUT", "/api/books/"+books["First"]+"/marks/gone", map[string]any{"kind": "pageNote", "deleted": true, "updatedAt": at + 1}, 200, nil)
	// A highlight, as an EPUB or PDF would have.
	if _, err := app.st.PutSyncItem(context.Background(), 1, store.SyncItem{BookID: books["First"], Kind: "highlight", ID: "h1", UpdatedAt: at,
		Value: json.RawMessage(`{"deleted":false,"color":"sage","note":""}`)}); err != nil {
		t.Fatal(err)
	}

	list := func(c *client) string {
		var got struct{ Books []bookNotes }
		c.json("GET", "/api/notes", nil, 200, &got)
		out := ""
		for _, b := range got.Books {
			out += b.Title + ":"
			for _, item := range append(b.Highlights, b.Marks...) {
				out += " " + item.ID
			}
			out += ";"
		}
		return out
	}
	if got := list(web); got != "First: h1 f1;The Second: s1 s2;" {
		t.Fatalf("notes = %s", got)
	}
	web.json("POST", "/api/admin/users", map[string]any{"username": "bob", "password": pw}, 201, nil)
	if got := list(app.device("bob", pw)); got != "" {
		t.Fatalf("someone else's notes = %s", got)
	}
	// A book past the reader's age limit now, though it was marked before.
	for _, set := range []string{"UPDATE books SET min_age = 18 WHERE title = 'First'", "UPDATE users SET max_age = 12, hide_unrated = 0 WHERE id = 1"} {
		if _, err := app.st.DB.Exec(set); err != nil {
			t.Fatal(err)
		}
	}
	if got := list(web); got != "The Second: s1 s2;" {
		t.Fatalf("notes within the age limit = %s", got)
	}
}
