package httpapi

import (
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"
)

// B11.6: a Calibre library brings its series, tags, ratings and covers.
func TestCalibreLibrary(t *testing.T) {
	app := newApp(t, false, nil)
	raw, err := os.ReadFile("../../../design/calibre-metadata.json")
	if err != nil {
		t.Fatal(err)
	}
	var shared struct{ Cases []struct{ OPF string } }
	if err := json.Unmarshal(raw, &shared); err != nil {
		t.Fatal(err)
	}
	root := app.sc.Roots()[0]
	folder := filepath.Join(root.Path, "Ada Marsh", "The Second Paper Garden (12)")
	if err := os.MkdirAll(folder, 0o755); err != nil {
		t.Fatal(err)
	}
	put := func(name string, data []byte) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(folder, name), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	epub, err := os.ReadFile(filepath.Join(sampleDir(t), "Books/jane-austen_persuasion.epub"))
	if err != nil {
		t.Fatal(err)
	}
	red := image.NewRGBA(image.Rect(0, 0, 60, 90))
	for i := range 60 * 90 {
		red.Set(i%60, i/60, color.RGBA{200, 0, 0, 255})
	}
	var cover bytes.Buffer
	if err := jpeg.Encode(&cover, red, nil); err != nil {
		t.Fatal(err)
	}
	put("The Second Paper Garden - Ada Marsh.epub", epub)
	put("The Second Paper Garden - Ada Marsh.mobi", kindleFile(0, "the same book"))
	put("cover.jpg", cover.Bytes())
	put("metadata.opf", []byte(shared.Cases[0].OPF))
	scan := func() (int, int) {
		t.Helper()
		st, err := app.sc.Scan(t.Context(), root.ID)
		if err != nil {
			t.Fatal(err)
		}
		return st.Saved, st.Failed
	}
	// The first scan is often done before anyone has an account.
	if saved, failed := scan(); saved != 1 || failed != 0 {
		t.Fatalf("%d saved, %d failed", saved, failed)
	}
	admin := app.setupAdmin()
	var books struct {
		Items []struct{ ID, Title, Series string }
	}
	admin.json("GET", "/api/books", nil, 200, &books)
	if len(books.Items) != 1 || books.Items[0].Title != "The Second Paper Garden" || books.Items[0].Series != "The Paper Garden" {
		t.Fatalf("books: %+v", books.Items)
	}
	id := books.Items[0].ID
	b, err := app.st.Book(t.Context(), id)
	if err != nil {
		t.Fatal(err)
	}
	if *b.SeriesIndex != 2 || len(b.Credits.Genres) != 2 || len(b.Authors) != 2 || b.SortTitle != "Second Paper Garden, The" {
		t.Fatalf("details: %+v", b)
	}
	res, body := admin.request("GET", "/api/books/"+id+"/cover", nil, "")
	img, err := jpeg.Decode(bytes.NewReader(body))
	if err != nil {
		t.Fatal(res.StatusCode, err)
	}
	if r, g, _, _ := img.At(20, 20).RGBA(); r>>8 < 150 || g>>8 > 60 {
		t.Fatal("the cover isn't Calibre's")
	}
	rating := func() int {
		t.Helper()
		var diary []struct {
			Kind  string
			Value struct{ Rating int }
		}
		admin.json("GET", "/api/books/"+id+"/diary", nil, 200, &diary)
		for _, d := range diary {
			if d.Kind == "review" {
				return d.Value.Rating
			}
		}
		return 0
	}
	if rating() != 4 {
		t.Fatalf("rating %d, want 4", rating())
	}

	// What the reading history file is made from (B11.8).
	var history []struct {
		ID, Title string
		ISBNs     []string
		Rating    int
	}
	admin.json("GET", "/api/me/history", nil, 200, &history)
	if len(history) != 1 || history[0].Rating != 4 || !slices.Contains(history[0].ISBNs, "9780000000019") {
		t.Fatalf("history: %+v", history)
	}

	// Nothing changed, then Calibre changed its details: only the second is read again,
	// and a rating the reader cleared stays cleared.
	admin.json("PUT", "/api/books/"+id+"/review", map[string]any{"rating": 0, "text": "", "updatedAt": time.Now().UnixMilli() + 1000}, 200, nil)
	if saved, _ := scan(); saved != 0 {
		t.Fatal("an unchanged Calibre book was read again")
	}
	put("metadata.opf", bytes.ReplaceAll([]byte(shared.Cases[0].OPF), []byte("Small Press"), []byte("Large Press")))
	later := time.Now().Add(5 * time.Second)
	if err := os.Chtimes(filepath.Join(folder, "metadata.opf"), later, later); err != nil {
		t.Fatal(err)
	}
	if saved, _ := scan(); saved != 1 {
		t.Fatal("details changed in Calibre weren't read")
	}
	if b, err = app.st.Book(t.Context(), id); err != nil || b.Publisher != "Large Press" {
		t.Fatalf("publisher %q, %v", b.Publisher, err)
	}
	if rating() != 0 {
		t.Fatal("a cleared rating came back")
	}
	admin.json("GET", "/api/me/history", nil, 200, &history)
	if len(history) != 0 {
		t.Fatalf("history without a rating: %+v", history)
	}
	if admin.json("GET", "/api/me/history?of=all", nil, 200, &history); len(history) != 1 {
		t.Fatalf("every book: %+v", history)
	}
}
