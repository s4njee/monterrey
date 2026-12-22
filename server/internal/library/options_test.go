package library

import (
	"context"
	"path/filepath"
	"testing"
)

func TestExcluded(t *testing.T) {
	for _, c := range []struct {
		patterns []string
		rel      string
		want     bool
	}{
		{[]string{"Extras"}, "Marvel/Extras/guide.cbz", true},
		{[]string{"extras/"}, "Marvel/EXTRAS", true},
		{[]string{"*.tmp.cbz"}, "a/b/c.tmp.cbz", true},
		{[]string{"Extras"}, "Marvel/Extras Vol 1/x.cbz", false},
		{[]string{"Marvel/Previews/*"}, "Marvel/Previews/x.cbz", true},
		{[]string{"Marvel/Previews/*"}, "DC/Marvel/Previews/x.cbz", false},
		{[]string{"**/Previews/*"}, "DC/Marvel/Previews/x.cbz", true},
		{[]string{"/Backup/"}, "Backup", true},
		{[]string{"Backup"}, ".", false},
		{nil, "anything.cbz", false},
	} {
		if got := Excluded(c.patterns, c.rel); got != c.want {
			t.Errorf("Excluded(%q, %q) = %v", c.patterns, c.rel, got)
		}
	}
	for p, want := range map[string]bool{"Extras": true, "**/x/*": true, "[": false, " ": false} {
		if ValidExclude(p) != want {
			t.Errorf("ValidExclude(%q) != %v", p, want)
		}
	}
}

// A library's settings from Admin: only some formats, and folders and files left out.
func TestFormatsAndExcludePatterns(t *testing.T) {
	f := newFixture(t, map[string]string{
		"Novels/Persuasion.epub":           "Books/jane-austen_persuasion.epub",
		"Comics/Sample Series 001.cbz":     "Comics/Sample Series/Sample Series 001.cbz",
		"Comics/Extras/Sample 002.cbz":     "Comics/Sample Series/Sample Series 002.cbz",
		"Comics/Sample Series 002.tmp.cbz": "Comics/Sample Series/Sample Series 002.cbz",
	})
	root := f.sc.roots[f.libID]
	root.Formats = []string{"cbz"}
	root.Exclude = []string{"extras", "*.tmp.cbz"}
	f.sc.roots[f.libID] = root
	if _, err := f.sc.Scan(context.Background(), f.libID); err != nil {
		t.Fatal(err)
	}
	if books := f.books(t); len(books) != 1 || books["Comics/Sample Series 001.cbz"].ID == "" {
		t.Fatalf("books = %v", keys(books))
	}
	if !root.excluded(filepath.Join(f.libDir, "Comics", "Extras")) || root.excluded(f.libDir) {
		t.Fatal("excluded doesn't see the library's folder")
	}
}
