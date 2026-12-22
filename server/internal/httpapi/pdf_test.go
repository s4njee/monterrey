package httpapi

import (
	"bytes"
	"encoding/json"
	"image/jpeg"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/store"
)

// TestPDFBooks uploads a PDF and reads it back as a client would (backlog F1.1):
// details with contents on their pages, the file as application/pdf, and a page
// position that marks the current chapter.
func TestPDFBooks(t *testing.T) {
	uploads := t.TempDir()
	app := newAppWithUploadDir(t, false, nil, uploads)
	admin := app.setupAdmin()
	device := app.device("ada", pw)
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

	var d bookDetail
	admin.json("GET", "/api/books/"+created.ID, nil, 200, &d)
	if d.Format != "pdf" || d.Title != "A Small Field Guide" || d.PageCount != 12 || d.Cover == nil {
		t.Fatalf("detail = %+v", d.bookSummary)
	}
	starts := map[string]int{}
	for _, c := range d.Contents {
		starts[c.Title] = c.StartPosition
	}
	if starts["Cover"] != 1 || starts["Part One"] != 2 || starts["Chapter 2: Moss"] != 5 || starts["Notes"] != 12 {
		t.Fatalf("contents = %+v", d.Contents)
	}
	// A highlight in a PDF syncs with its page and its lines' boxes (B6.5).
	anchor := json.RawMessage(`{"href":"publication.pdf","type":"application/pdf","locations":{"position":5,"rects":[[0.1,0.2,0.5,0.22]]},"text":{"highlight":"moss"}}`)
	mark := "/api/books/" + created.ID + "/highlights/pdf-quote"
	admin.json("PUT", mark, map[string]any{"locator": anchor, "note": "Soft", "color": "sage", "updatedAt": time.Now().UnixMilli()}, 200, nil)
	var feed struct {
		Changes []store.SyncItem
	}
	admin.json("GET", "/api/sync", nil, 200, &feed)
	found := false
	for _, change := range feed.Changes {
		found = found || (change.Kind == "highlight" && change.ID == "pdf-quote" && strings.Contains(string(change.Value), `"rects":[[0.1,0.2,0.5,0.22]]`))
	}
	if !found {
		t.Fatalf("the PDF highlight isn't in the feed: %+v", feed.Changes)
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
	// PDF pages have no url: readers draw them. /pages/{n} draws one for the
	// app's thumbnails (checked below).

	res, file := admin.do("GET", d.Links["file"], nil)
	if res.StatusCode != 200 || res.Header.Get("Content-Type") != "application/pdf" || !bytes.Equal(file, data) {
		t.Fatalf("file: %d %s, %d bytes", res.StatusCode, res.Header.Get("Content-Type"), len(file))
	}
	if d.FileSize != int64(len(data)) || len(d.Fingerprint) != 32 {
		t.Fatalf("PDF summary lacks byte size or revision: %+v", d.bookSummary)
	}
	for _, tc := range []struct {
		token string
		match string
		want  int
	}{
		{"", res.Header.Get("ETag"), http.StatusUnauthorized},
		{device.token, `"out-of-date"`, http.StatusPreconditionFailed},
		{device.token, res.Header.Get("ETag"), http.StatusPartialContent},
	} {
		req, err := http.NewRequest("GET", app.srv.URL+d.Links["file"], nil)
		if err != nil {
			t.Fatal(err)
		}
		if tc.token != "" {
			req.Header.Set("Authorization", "Bearer "+tc.token)
		}
		req.Header.Set("Range", "bytes=0-7")
		req.Header.Set("If-Match", tc.match)
		response, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		part, err := io.ReadAll(response.Body)
		response.Body.Close()
		if err != nil || response.StatusCode != tc.want || tc.want == http.StatusPartialContent && !bytes.Equal(part, data[:8]) {
			t.Fatalf("conditional range: got %d, want %d, body length %d, error %v", response.StatusCode, tc.want, len(part), err)
		}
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

	// A page drawn for the app's thumbnails (B8.3): a JPEG at the width asked for,
	// the second time from the page cache.
	for range 2 {
		res, img := admin.do("GET", "/api/books/"+created.ID+"/pages/4?w=160", nil)
		if res.StatusCode != 200 || res.Header.Get("Content-Type") != "image/jpeg" {
			t.Fatalf("PDF page: %d %s", res.StatusCode, res.Header.Get("Content-Type"))
		}
		if cfg, err := jpeg.DecodeConfig(bytes.NewReader(img)); err != nil || cfg.Width != 160 {
			t.Fatalf("PDF page drawn %+v, %v", cfg, err)
		}
	}
	if res, _ := admin.do("GET", "/api/books/"+created.ID+"/pages/12?w=160", nil); res.StatusCode != 404 {
		t.Fatalf("a page past the end: %d", res.StatusCode)
	}
	filePath := filepath.Join(uploads, "Field Guide.pdf")
	changedTime := time.Now().Add(time.Hour)
	if err := os.Chtimes(filePath, changedTime, changedTime); err != nil {
		t.Fatal(err)
	}
	req, err := http.NewRequest("GET", app.srv.URL+d.Links["file"], nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+device.token)
	req.Header.Set("Range", "bytes=0-7")
	req.Header.Set("If-Match", `"`+d.Fingerprint+`"`)
	response, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	response.Body.Close()
	if response.StatusCode != http.StatusPreconditionFailed {
		t.Fatalf("range before reindex after a file change: %d", response.StatusCode)
	}
}
