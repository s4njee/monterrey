package httpapi

import (
	"bytes"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// TestPDFBooks uploads a PDF and reads it back as a client would (backlog F1.1):
// details with contents on their pages, the file as application/pdf, and a page
// position that marks the current chapter.
func TestPDFBooks(t *testing.T) {
	app := newAppWithUploadDir(t, false, nil, t.TempDir())
	admin := app.setupAdmin()
	data, err := os.ReadFile(filepath.Join(sampleDir(t), "Books/Fixtures/field-guide.pdf"))
	if err != nil {
		t.Fatal(err)
	}
	var created struct{ ID string }
	res, body := admin.request("POST", "/api/admin/uploads?"+url.Values{"filename": {"Field Guide.pdf"}}.Encode(),
		bytes.NewReader(data), "application/octet-stream")
	if res.StatusCode != 201 {
		t.Fatalf("upload: %d %s", res.StatusCode, body)
	}
	if err := json.Unmarshal(body, &created); err != nil {
		t.Fatal(err)
	}

	var d struct {
		summary
		MinutesLeft int
		Contents    []contentsEntry
		Links       map[string]string
	}
	admin.json("GET", "/api/books/"+created.ID, nil, 200, &d)
	if d.Format != "pdf" || d.Title != "A Small Field Guide" || d.PageCount != 12 || d.Cover == nil {
		t.Fatalf("detail = %+v", d.summary)
	}
	starts := map[string]int{}
	for _, c := range d.Contents {
		starts[c.Title] = c.StartPosition
	}
	if starts["Cover"] != 1 || starts["Part One"] != 2 || starts["Chapter 2: Moss"] != 5 || starts["Notes"] != 12 {
		t.Fatalf("contents = %+v", d.Contents)
	}
	if d.Links["file"] == "" || d.Links["manifest"] != "" || d.Links["pages"] == "" {
		t.Fatalf("links = %v", d.Links)
	}
	var pages struct {
		Pages []map[string]any
	}
	admin.json("GET", d.Links["pages"], nil, 200, &pages)
	if len(pages.Pages) != 12 || pages.Pages[0]["width"] != 432.0 || pages.Pages[0]["height"] != 648.0 ||
		pages.Pages[0]["url"] != nil || pages.Pages[0]["spread"] != false {
		t.Fatalf("pages = %v", pages.Pages[:1])
	}
	admin.json("GET", "/api/books/"+created.ID+"/pages/0", nil, 404, nil)

	res, file := admin.do("GET", d.Links["file"], nil)
	if res.StatusCode != 200 || res.Header.Get("Content-Type") != "application/pdf" || !bytes.Equal(file, data) {
		t.Fatalf("file: %d %s, %d bytes", res.StatusCode, res.Header.Get("Content-Type"), len(file))
	}

	// Page 6 is inside Chapter 2 (pages 5–7).
	locator := map[string]any{"href": "publication.pdf", "type": "application/pdf",
		"locations": map[string]any{"position": 6, "fragments": []string{"page=6"}, "totalProgression": 0.5}}
	admin.json("PUT", "/api/books/"+created.ID+"/progress",
		map[string]any{"locator": locator, "totalProgression": 0.5, "updatedAt": time.Now().UnixMilli()}, 200, nil)
	admin.json("GET", "/api/books/"+created.ID, nil, 200, &d)
	for _, c := range d.Contents {
		want := map[string]string{"Cover": "read", "Chapter 1: Hedgerows": "read", "Chapter 2: Moss": "current", "Notes": "unread"}[c.Title]
		if want != "" && c.State != want {
			t.Errorf("%s is %s, want %s", c.Title, c.State, want)
		}
	}
	if d.State.TotalProgression != 0.5 || d.MinutesLeft != 0 {
		t.Fatalf("state = %+v, minutes left %d", d.State, d.MinutesLeft)
	}

	// The web publication routes are for EPUBs only.
	admin.json("GET", "/api/books/"+created.ID+"/pub/manifest.json", nil, 400, nil)
}
