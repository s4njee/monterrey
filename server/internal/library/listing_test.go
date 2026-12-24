package library

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"monterrey/server/internal/store"
)

// TestManyNewFilesAreListedFirst checks that a big scan lists its books before it reads them
// whole (B16.11), that one cut short is finished by the next, and that nothing is lost on the way.
func TestManyNewFilesAreListedFirst(t *testing.T) {
	ctx := context.Background()
	f := emptyFixture(t)
	for i := range quickFrom {
		writeCBZ(t, filepath.Join(f.libDir, fmt.Sprintf("Saga/Saga %03d.cbz", i+1)), fmt.Sprintf("%03d-1.png", i), fmt.Sprintf("%03d-2.png", i))
	}
	broken := filepath.Join(f.libDir, "Broken.cbz")
	if err := os.WriteFile(broken, []byte("not an archive"), 0o644); err != nil {
		t.Fatal(err)
	}

	// Stopped as soon as the books are listed, as by the server's shutdown.
	stopped, stop := context.WithCancel(ctx)
	root, _ := f.sc.Root(f.libID)
	var jobs []job
	for i := range quickFrom {
		rel := fmt.Sprintf("Saga/Saga %03d.cbz", i+1)
		st, err := os.Stat(filepath.Join(f.libDir, rel))
		if err != nil {
			t.Fatal(err)
		}
		jobs = append(jobs, job{rel: rel, abs: filepath.Join(f.libDir, rel), size: st.Size(), mtime: st.ModTime().UnixNano(), format: "cbz", kind: root.Kind})
	}
	if listed, err := f.sc.list(stopped, root, jobs, nil, &progress{}); err != nil || !listed {
		t.Fatalf("listed %v, %v", listed, err)
	}
	stop()
	quick := f.books(t)
	if len(quick) != quickFrom {
		t.Fatalf("%d books listed, want %d", len(quick), quickFrom)
	}
	b := quick["Saga/Saga 007.cbz"]
	if b.Series != "Saga" || b.PageCount != 2 || len(b.Pages) != 2 || b.HasCover || b.Pages[0].Width != 0 {
		t.Errorf("listed book: %+v", b.Book)
	}

	stats, err := f.sc.Scan(ctx, f.libID)
	if err != nil || stats.Saved != quickFrom || stats.Failed != 1 || stats.Listed != 0 {
		t.Fatalf("the next scan: %+v, %v", stats, err)
	}
	whole := f.books(t)
	for rel, was := range quick {
		now := whole[rel]
		if now.ID != was.ID || !now.HasCover || now.Pages[0].Width == 0 || now.AddedAt != was.AddedAt {
			t.Fatalf("%s: %+v", rel, now.Book)
		}
		if _, err := os.Stat(CoverPath(f.dataDir, now.ID, "sm")); err != nil {
			t.Fatal(err)
		}
	}
	if again, err := f.sc.Scan(ctx, f.libID); err != nil || again.Saved != 0 || again.Unchanged != quickFrom+1 {
		t.Fatalf("an unchanged scan: %+v, %v", again, err)
	}

	// A folder that moves keeps its books, whole, and none is listed twice.
	if err := os.Rename(filepath.Join(f.libDir, "Saga"), filepath.Join(f.libDir, "Moved")); err != nil {
		t.Fatal(err)
	}
	if stats, err = f.sc.Scan(ctx, f.libID); err != nil || stats.Saved != quickFrom || stats.Missing != 0 {
		t.Fatalf("moved: %+v, %v", stats, err)
	}
	moved := f.books(t)
	if len(moved) != quickFrom || moved["Moved/Saga 007.cbz"].ID != b.ID {
		t.Errorf("%d books after the move", len(moved))
	}
}

// TestTitlesStaySearchable checks that a book is found by what it's called now, though its
// entry in the search index is only replaced when that changes.
func TestTitlesStaySearchable(t *testing.T) {
	ctx := context.Background()
	f := emptyFixture(t)
	f.books(t) // makes the reader
	u, err := f.st.UserByName(ctx, "tester")
	if err != nil {
		t.Fatal(err)
	}
	found := func(q string) int {
		res, err := f.st.ListBooks(ctx, store.ListOptions{UserID: u.ID, Query: q})
		if err != nil {
			t.Fatal(err)
		}
		return res.Total
	}
	b := store.Book{LibraryID: f.libID, RelPath: "a.epub", Format: "epub", Title: "Middlemarch", SortTitle: "Middlemarch",
		Fingerprint: "1", Authors: []store.Author{{Name: "George Eliot", Sort: "Eliot, George"}}}
	for _, step := range []struct {
		title, finds, not string
	}{{"Middlemarch", "middlemarch eliot", "bede"}, {"Middlemarch", "middlemarch", "bede"}, {"Adam Bede", "bede", "middlemarch"}} {
		b.Title = step.title
		if _, err := f.st.SaveBook(ctx, &b); err != nil {
			t.Fatal(err)
		}
		if found(step.finds) != 1 || found(step.not) != 0 {
			t.Errorf("%s: %q finds %d, %q finds %d", step.title, step.finds, found(step.finds), step.not, found(step.not))
		}
	}
}
