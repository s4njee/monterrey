package httpapi

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

type partsUpload struct {
	ID       string
	Received int64
	PartSize int64
	Error    string
}

func (c *client) part(id string, offset int, data []byte, want int) partsUpload {
	c.app.t.Helper()
	req, _ := http.NewRequest("PATCH", c.app.srv.URL+"/api/admin/uploads/"+id, bytes.NewReader(data))
	req.Header.Set("Upload-Offset", strconv.Itoa(offset))
	req.Header.Set("Authorization", "Bearer "+c.token)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		c.app.t.Fatal(err)
	}
	defer res.Body.Close()
	body, _ := io.ReadAll(res.Body)
	if res.StatusCode != want {
		c.app.t.Fatalf("part at %d: status %d, want %d: %s", offset, res.StatusCode, want, body)
	}
	var u partsUpload
	_ = json.Unmarshal(body, &u)
	return u
}

// B11.1: a file sent in parts goes on where it stopped, and is published like any other.
func TestUploadInParts(t *testing.T) {
	sample := sampleDir(t)
	epub, err := os.ReadFile(filepath.Join(sample, "Books/edith-wharton_the-age-of-innocence.epub"))
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	app := newAppWithUploadDir(t, true, nil, dir)
	web := app.setupAdmin()
	admin := app.device("ada", pw)
	web.json("POST", "/api/admin/users", map[string]any{"username": "second", "password": pw, "isAdmin": true}, 201, nil)
	other := app.device("second", pw)
	start := func(c *client, name string, size, want int) partsUpload {
		t.Helper()
		var u partsUpload
		c.json("POST", "/api/admin/uploads/parts", map[string]any{"filename": name, "size": size, "key": "k1"}, want, &u)
		return u
	}

	start(admin, "../x.epub", 10, 400)
	start(admin, "x.exe", 10, 400)
	start(admin, "x.epub", 0, 413)
	u := start(admin, "Book.epub", len(epub), 200)
	if u.Received != 0 || u.PartSize == 0 {
		t.Fatalf("new upload: %+v", u)
	}
	third := len(epub) / 3
	if got := admin.part(u.ID, 0, epub[:third], 200); got.Received != int64(third) {
		t.Fatalf("after the first part: %+v", got)
	}
	// The same part again, as when its answer was lost, is refused with the place to go on from.
	if got := admin.part(u.ID, 0, epub[:third], 409); got.Received != int64(third) {
		t.Fatalf("repeated part: %+v", got)
	}
	// Someone else can't see it or add to it.
	other.part(u.ID, third, epub[third:], 404)
	other.json("GET", "/api/admin/uploads/"+u.ID, nil, 404, nil)
	admin.json("POST", "/api/admin/uploads/"+u.ID+"/finish", nil, 409, nil)

	// A connection that drops part way: what arrived is kept, and a new part takes over
	// even while the server still waits on the old connection.
	conn, err := net.Dial("tcp", strings.TrimPrefix(app.srv.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	fmt.Fprintf(conn, "PATCH /api/admin/uploads/%s HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer %s\r\nUpload-Offset: %d\r\nContent-Length: %d\r\n\r\n",
		u.ID, admin.token, third, len(epub)-third)
	_, _ = conn.Write(epub[third : 2*third])
	deadline := time.Now().Add(5 * time.Second)
	var state partsUpload
	for state.Received != int64(2*third) {
		if time.Now().After(deadline) {
			t.Fatalf("the dropped part's bytes didn't arrive: %+v", state)
		}
		time.Sleep(10 * time.Millisecond)
		var list struct{ Items []partsUpload }
		admin.json("GET", "/api/admin/uploads", nil, 200, &list) // looking doesn't end the part
		state = list.Items[0]
	}
	began := time.Now()
	admin.json("GET", "/api/admin/uploads/"+u.ID, nil, 200, &state)
	if state.Received != int64(2*third) {
		t.Fatalf("asked before going on: %+v", state)
	}
	admin.part(u.ID, 2*third, epub[2*third:], 200)
	if d := time.Since(began); d > 3*time.Second {
		t.Fatalf("taking over a stalled upload took %v", d)
	}

	// After a reload the same file finds its upload, and it is listed.
	if again := start(admin, "Book.epub", len(epub), 200); again.ID != u.ID || again.Received != int64(len(epub)) {
		t.Fatalf("started again: %+v", again)
	}
	var list struct{ Items []partsUpload }
	admin.json("GET", "/api/admin/uploads", nil, 200, &list)
	if len(list.Items) != 1 {
		t.Fatalf("unfinished uploads: %+v", list)
	}
	var book, twice struct{ ID string }
	admin.json("POST", "/api/admin/uploads/"+u.ID+"/finish", nil, 201, &book)
	admin.json("POST", "/api/admin/uploads/"+u.ID+"/finish", nil, 201, &twice)
	if book.ID == "" || book != twice {
		t.Fatalf("finished as %q, then %q", book.ID, twice.ID)
	}
	// The same file under another name is that book, and the answer says which: the app
	// carries notes made before signing in to it (B11.3).
	same := start(admin, "Renamed.epub", len(epub), 200)
	admin.part(same.ID, 0, epub, 200)
	var known struct{ Error, Book string }
	admin.json("POST", "/api/admin/uploads/"+same.ID+"/finish", nil, 409, &known)
	if known.Book != book.ID || known.Error == "" {
		t.Fatalf("the same file again: %+v, want %s", known, book.ID)
	}
	saved, err := os.ReadFile(filepath.Join(dir, "Book.epub"))
	if err != nil || !bytes.Equal(saved, epub) {
		t.Fatalf("the published file differs (%v)", err)
	}
	root, _ := app.sc.UploadRoot()
	if stats, err := app.sc.Scan(t.Context(), root.ID); err != nil || stats.Unchanged != 1 || stats.Seen != 1 {
		t.Fatalf("rescan: %+v (%v)", stats, err)
	}

	// More than was announced is refused; a file that isn't a book is, once whole, and
	// both answers of a repeated finish say so.
	u = start(admin, "Bad.epub", 10, 200)
	admin.part(u.ID, 0, []byte("0123456789ABC"), 413)
	admin.json("POST", "/api/admin/uploads/"+u.ID+"/finish", nil, 422, nil)
	admin.json("POST", "/api/admin/uploads/"+u.ID+"/finish", nil, 422, nil)
	admin.json("GET", "/api/admin/uploads/"+u.ID, nil, 404, nil)

	// Replacing an uploaded book's file, and cancelling.
	jane, err := os.ReadFile(filepath.Join(sample, "Books/charlotte-bronte_jane-eyre.epub"))
	if err != nil {
		t.Fatal(err)
	}
	admin.json("POST", "/api/admin/uploads/parts", map[string]any{"filename": "Jane.epub", "size": len(jane), "replaces": book.ID}, 200, &u)
	admin.part(u.ID, 0, jane, 200)
	admin.json("POST", "/api/admin/uploads/"+u.ID+"/finish", nil, 201, &twice)
	if twice.ID != book.ID {
		t.Fatalf("replaced book %q became %q", book.ID, twice.ID)
	}
	u = start(admin, "Gone.epub", 10, 200)
	admin.json("DELETE", "/api/admin/uploads/"+u.ID, nil, 204, nil)
	admin.json("GET", "/api/admin/uploads", nil, 200, &list)
	if left, _ := os.ReadDir(dir); len(list.Items) != 0 || len(left) != 2 {
		t.Fatalf("left behind: %+v %v", list, left)
	}
}
