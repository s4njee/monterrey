package library

import (
	"archive/zip"
	"bytes"
	"context"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"monterrey/server/internal/store"
)

// writeCBZ writes a CBZ of small PNG pages with these names.
func writeCBZ(t *testing.T, file string, pages ...string) {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for i, name := range pages {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if err := png.Encode(w, image.NewGray(image.Rect(0, 0, 20+i, 30))); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(file, buf.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

// present lists the library's books that aren't missing, by title.
func (f *fixture) present(t *testing.T) map[string]store.BookWithState {
	t.Helper()
	out := map[string]store.BookWithState{}
	f.books(t) // creates the user; it's keyed by path, which issues share
	u, err := f.st.UserByName(context.Background(), "tester")
	if err != nil {
		t.Fatal(err)
	}
	res, err := f.st.ListBooks(context.Background(), store.ListOptions{UserID: u.ID, Limit: 500})
	if err != nil {
		t.Fatal(err)
	}
	for _, b := range res.Books {
		out[b.Title] = b
	}
	return out
}

func TestArchiveOfIssues(t *testing.T) {
	ctx := context.Background()
	f := newFixture(t, nil)
	file := filepath.Join(f.libDir, "X-Factor", "X-Factor.cbz")

	// One issue folder: one book, named by the folder.
	writeCBZ(t, file, "X-Factor v1/198602 X-Factor v1 001/01.png", "X-Factor v1/198602 X-Factor v1 001/02.png")
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	books := f.present(t)
	first := books["X-Factor v1 #1"]
	if len(books) != 1 || first.Part != "" || first.PageCount != 2 || *first.Year != 1986 || *first.Month != 2 || *first.SeriesIndex != 1 {
		t.Fatalf("one issue: %v %+v", keys(books), first.Book)
	}

	// Several: a book per issue, each with its own pages, cover and date. The
	// whole-file book is replaced.
	writeCBZ(t, file,
		"X-Factor v1/198602 X-Factor v1 001/01.png", "X-Factor v1/198602 X-Factor v1 001/02.png",
		"X-Factor v1/198603 X-Factor v1 002/01.png",
		"X-Factor v1/199912 X-Factor v1 149 (Annual)/01.png", "X-Factor v1/199912 X-Factor v1 149 (Annual)/02.png", "X-Factor v1/199912 X-Factor v1 149 (Annual)/03.png",
	)
	later := time.Now().Add(time.Minute)
	if err := os.Chtimes(file, later, later); err != nil {
		t.Fatal(err)
	}
	stats, err := f.sc.Scan(ctx, f.libID)
	if err != nil {
		t.Fatal(err)
	}
	books = f.present(t)
	want := []string{"X-Factor v1 #1", "X-Factor v1 #149 (Annual)", "X-Factor v1 #2"}
	if got := keys(books); !slices.Equal(sorted(got), want) || stats.Missing != 1 {
		t.Fatalf("issues = %v, stats %+v", got, stats)
	}
	annual := books["X-Factor v1 #149 (Annual)"]
	if annual.Part != "X-Factor v1/199912 X-Factor v1 149 (Annual)" || annual.PageCount != 3 || *annual.Year != 1999 || *annual.Month != 12 ||
		annual.Pages[0].Name != "X-Factor v1/199912 X-Factor v1 149 (Annual)/01.png" || annual.Pages[0].Size == 0 || !annual.HasCover {
		t.Fatalf("annual = %+v", annual.Book)
	}
	if books["X-Factor v1 #1"].ID == first.ID || books["X-Factor v1 #1"].Fingerprint == annual.Fingerprint {
		t.Fatal("issues should be new books with fingerprints of their own")
	}

	// Unchanged: nothing is read again.
	stats, err = f.sc.Scan(ctx, f.libID)
	if err != nil {
		t.Fatal(err)
	}
	if stats.Unchanged != 1 || stats.Saved != 0 || stats.Missing != 1 {
		t.Fatalf("rescan: %+v", stats)
	}

	// Moved: each issue keeps its book.
	moved := filepath.Join(f.libDir, "Moved", "X-Factor v1.cbz")
	if err := os.MkdirAll(filepath.Dir(moved), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(file, moved); err != nil {
		t.Fatal(err)
	}
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	after := f.present(t)
	for title, b := range books {
		if after[title].ID != b.ID || after[title].RelPath != "Moved/X-Factor v1.cbz" {
			t.Fatalf("%s after the move: %+v", title, after[title].Book)
		}
	}

	// An issue taken out of the archive goes missing.
	writeCBZ(t, moved,
		"X-Factor v1/198602 X-Factor v1 001/01.png",
		"X-Factor v1/198603 X-Factor v1 002/01.png",
	)
	if err := os.Chtimes(moved, later.Add(time.Minute), later.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	if got := sorted(keys(f.present(t))); !slices.Equal(got, []string{"X-Factor v1 #1", "X-Factor v1 #2"}) {
		t.Fatalf("after removing an issue: %v", got)
	}
}

func sorted(s []string) []string {
	slices.Sort(s)
	return s
}
