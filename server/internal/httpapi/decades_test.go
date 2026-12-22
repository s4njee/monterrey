package httpapi

import (
	"archive/zip"
	"bytes"
	"context"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

// Comics can be listed by decade, in published order or by series, and a listing's
// decades come with their counts (backlog-comics C3.1).
func TestComicDecades(t *testing.T) {
	app := newApp(t, true, nil)
	app.setupAdmin()
	dev := app.device("ada", pw)
	root := app.sc.Roots()[0]
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}
	type counts struct {
		Decades []struct{ Decade, Count int }
		Undated int
	}
	var before counts
	dev.json("GET", "/api/books/decades", nil, 200, &before)
	in := func(c counts, decade int) int {
		for _, d := range c.Decades {
			if d.Decade == decade {
				return d.Count
			}
		}
		return 0
	}
	for _, name := range []string{
		"196403 Fantastic Four v1 024.cbz", "196311 Amazing Spider-Man v1 006.cbz", "196401 Amazing Spider-Man v1 008.cbz",
		"197406 Amazing Spider-Man v1 133.cbz", "Watchmen 001.cbz",
	} {
		var buf bytes.Buffer
		zw := zip.NewWriter(&buf)
		w, err := zw.Create(name + ".png") // the name makes each file's content its own
		if err != nil {
			t.Fatal(err)
		}
		if err := png.Encode(w, image.NewGray(image.Rect(0, 0, 20, 30))); err != nil {
			t.Fatal(err)
		}
		if err := zw.Close(); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(root.Path, "Comics", name), buf.Bytes(), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}

	var after counts
	dev.json("GET", "/api/books/decades", nil, 200, &after)
	if in(after, 1960)-in(before, 1960) != 3 || in(after, 1970)-in(before, 1970) != 1 || after.Undated-before.Undated != 1 ||
		after.Decades[0].Decade > 1960 {
		t.Fatalf("decades went from %+v to %+v", before, after)
	}
	if in(before, 1960) != 0 || in(before, 1970) != 0 {
		t.Fatalf("the sample library already has comics from the 1960s or 1970s: %+v", before)
	}

	titles := func(query string) []string {
		var list struct{ Items []summary }
		dev.json("GET", "/api/books?"+query, nil, 200, &list)
		var out []string
		for _, b := range list.Items {
			out = append(out, b.Title)
		}
		return out
	}
	same := func(got []string, want ...string) {
		t.Helper()
		if len(got) != len(want) {
			t.Fatalf("got %q, want %q", got, want)
		}
		for i := range got {
			if got[i] != want[i] {
				t.Fatalf("got %q, want %q", got, want)
			}
		}
	}
	same(titles("decade=1960&sort=published"),
		"Amazing Spider-Man v1 #6", "Amazing Spider-Man v1 #8", "Fantastic Four v1 #24")
	same(titles("decade=1960&sort=grouped"),
		"Amazing Spider-Man v1 #6", "Amazing Spider-Man v1 #8", "Fantastic Four v1 #24")
	same(titles("decade=1960&year=1964&sort=published"), "Amazing Spider-Man v1 #8", "Fantastic Four v1 #24")
	if undated := titles("decade=undated&q=Watchmen"); len(undated) != 1 || undated[0] != "Watchmen #1" {
		t.Fatalf("undated = %q", undated)
	}
	dev.json("GET", "/api/books?decade=1965", nil, 400, nil)

	// A search has its own counts, and a decade narrows what it finds (B9.3).
	var found counts
	dev.json("GET", "/api/books/decades?q=amazing&text=1", nil, 200, &found)
	if len(found.Decades) != 2 || in(found, 1960) != 2 || in(found, 1970) != 1 || found.Undated != 0 {
		t.Fatalf("decades of a search = %+v", found)
	}
	same(titles("q=amazing&text=1&decade=1970&sort=published"), "Amazing Spider-Man v1 #133")
	dev.json("GET", "/api/books?sort=sideways", nil, 400, nil)
}
