package httpapi

import (
	"bytes"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"testing"
)

// TestFixedLayoutBooks uploads a pre-paginated EPUB (backlog F1.2): clients are
// told its layout, and its time left is in pages, not minutes of prose.
func TestFixedLayoutBooks(t *testing.T) {
	app := newAppWithUploadDir(t, false, nil, t.TempDir())
	admin := app.setupAdmin()
	data, err := os.ReadFile(filepath.Join(sampleDir(t), "Books/Fixtures/picture-book.epub"))
	if err != nil {
		t.Fatal(err)
	}
	var created struct{ ID string }
	res, body := admin.request("POST", "/api/admin/uploads?"+url.Values{"filename": {"picture-book.epub"}}.Encode(),
		bytes.NewReader(data), "application/octet-stream")
	if res.StatusCode != 201 {
		t.Fatalf("upload: %d %s", res.StatusCode, body)
	}
	if err := json.Unmarshal(body, &created); err != nil {
		t.Fatal(err)
	}
	var d struct {
		Layout      string
		PageCount   int
		MinutesLeft int
		Contents    []contentsEntry
		Links       map[string]string
	}
	admin.json("GET", "/api/books/"+created.ID, nil, 200, &d)
	if d.Layout != "fixed" || d.PageCount != 9 || d.MinutesLeft != 0 || len(d.Contents) != 3 ||
		d.Contents[2].StartPosition != 6 || d.Links["manifest"] == "" {
		t.Fatalf("detail = %+v", d)
	}
	var list struct{ Items []struct{ Layout string } }
	admin.json("GET", "/api/books", nil, 200, &list)
	if len(list.Items) != 1 || list.Items[0].Layout != "fixed" {
		t.Fatalf("list = %+v", list)
	}
}
