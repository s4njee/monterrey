package pagecache

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestTrimRemovesLeastRecentlyReadBooks(t *testing.T) {
	c := New(t.TempDir(), 1000)
	now := time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
	c.now = func() time.Time { return now }
	page := bytes.Repeat([]byte("x"), 300)

	for i, book := range []string{"old", "middle", "recent"} {
		if err := c.Put(book, "p1.jpg", page); err != nil {
			t.Fatal(err)
		}
		at := now.Add(time.Duration(i-3) * time.Hour)
		if err := os.Chtimes(filepath.Join(c.Dir, book), at, at); err != nil {
			t.Fatal(err)
		}
	}
	// Reading "old" again makes it the most recent.
	c.Touch("old")

	if removed, size, err := c.Trim(); err != nil || removed != 0 || size != 900 {
		t.Fatalf("under the limit: removed %d, size %d, %v", removed, size, err)
	}
	if err := c.Put("recent", "p2.jpg", page); err != nil { // 1,200 bytes now
		t.Fatal(err)
	}
	removed, size, err := c.Trim()
	if err != nil || removed != 1 || size != 900 {
		t.Fatalf("over the limit: removed %d, size %d, %v", removed, size, err)
	}
	if _, err := os.Stat(filepath.Join(c.Dir, "middle")); !os.IsNotExist(err) {
		t.Fatal("the least recently read book was kept")
	}
	for _, kept := range []string{"old", "recent"} {
		if _, err := os.Stat(c.File(kept, "p1.jpg")); err != nil {
			t.Fatalf("%s was removed", kept)
		}
	}
	if got, _ := c.Size(); got != 900 {
		t.Fatalf("Size = %d", got)
	}
}

func TestZeroLimitKeepsNothing(t *testing.T) {
	c := New(t.TempDir(), 0)
	if err := c.Put("book", "p.jpg", []byte("x")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(c.File("book", "p.jpg")); !os.IsNotExist(err) {
		t.Fatal("a page was cached with a limit of 0")
	}
	// Pages cached under an earlier limit are cleared.
	if err := os.MkdirAll(filepath.Join(c.Dir, "older"), 0o755); err != nil {
		t.Fatal(err)
	}
	_ = os.WriteFile(filepath.Join(c.Dir, "older", "p.jpg"), []byte("x"), 0o644)
	if removed, size, err := c.Trim(); err != nil || removed != 1 || size != 0 {
		t.Fatalf("Trim with limit 0: removed %d, size %d, %v", removed, size, err)
	}
}

func TestTouchIsThrottled(t *testing.T) {
	c := New(t.TempDir(), 1000)
	now := time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
	c.now = func() time.Time { return now }
	_ = c.Put("book", "p.jpg", []byte("x"))
	c.Touch("book")
	dir := filepath.Join(c.Dir, "book")
	later := now.Add(30 * time.Second)
	now = later
	c.Touch("book") // within the minute: no change
	if fi, _ := os.Stat(dir); !fi.ModTime().Equal(now.Add(-30 * time.Second)) {
		t.Fatalf("folder time = %v", fi.ModTime())
	}
	now = now.Add(time.Minute)
	c.Touch("book")
	if fi, _ := os.Stat(dir); !fi.ModTime().Equal(now) {
		t.Fatalf("folder time after a minute = %v", fi.ModTime())
	}
}
