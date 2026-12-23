package library

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The broken set from tools/sample-library/make_fixtures.py (backlog-v1.md
// L7.2): the scan reads every file, lists each it can't read with a reason a
// person can act on, and still lists the readable comic with a huge page.
func TestScanListsBrokenFiles(t *testing.T) {
	f := newFixture(t, map[string]string{
		"Broken/empty.epub":           "Books/Fixtures/Broken/empty.epub",
		"Broken/cut-short.pdf":        "Books/Fixtures/Broken/cut-short.pdf",
		"Broken/wrong-extension.epub": "Books/Fixtures/Broken/wrong-extension.epub",
		"Broken/drm-protected.epub":   "Books/Fixtures/Broken/drm-protected.epub",
		"Broken/password.pdf":         "Books/Fixtures/Broken/password.pdf",
		"Broken/no-images.cbz":        "Comics/Broken/no-images.cbz",
		"Broken/wide-page.cbz":        "Comics/Broken/wide-page.cbz",
		"Fixtures/no-cover.epub":      "Books/Fixtures/no-cover.epub",
	})
	ctx := context.Background()
	stats, err := f.sc.Scan(ctx, f.libID)
	if err != nil {
		t.Fatal(err)
	}
	if stats.Seen != 8 || stats.Saved != 2 || stats.Failed != 6 {
		t.Errorf("stats = %+v", stats)
	}
	want := map[string]string{
		"Broken/empty.epub":           "The file is empty.",
		"Broken/cut-short.pdf":        "The file isn't a readable PDF.",
		"Broken/wrong-extension.epub": "The file isn't a readable EPUB.",
		"Broken/drm-protected.epub":   "The book is protected by DRM, and Cafe doesn't open protected books.",
		"Broken/password.pdf":         "The PDF needs a password.",
		"Broken/no-images.cbz":        "The archive has no page images.",
	}
	errs, _ := f.st.ScanErrors(ctx)
	got := map[string]string{}
	for _, e := range errs {
		got[e.Path] = e.Error
	}
	for path, prefix := range want {
		if !strings.HasPrefix(got[path], prefix) {
			t.Errorf("%s: reason %q, want it to start %q", path, got[path], prefix)
		}
	}
	if len(got) != len(want) {
		t.Errorf("scan errors = %v", got)
	}
	books := f.books(t)
	if w := books["Broken/wide-page.cbz"]; w.PageCount != 3 || w.Pages[1].Width != 20000 {
		t.Errorf("wide page comic: pages %d %+v", w.PageCount, w.Pages)
	}
	if _, ok := books["Broken/drm-protected.epub"]; ok {
		t.Error("the DRM-protected book was listed")
	}
}

// EPUBs refused before Cafe read older encodings are tried again, though the files haven't
// changed. Other broken files still wait until they do.
func TestScanRetriesOlderEncodings(t *testing.T) {
	f := newFixture(t, map[string]string{
		"older.epub": "Books/Fixtures/epub2-ncx-only.epub",
		"other.epub": "Books/Fixtures/no-cover.epub",
	})
	ctx := context.Background()
	refused := func(name, detail string) {
		t.Helper()
		st, err := os.Stat(filepath.Join(f.libDir, name))
		if err != nil {
			t.Fatal(err)
		}
		if err := f.st.RecordScanError(ctx, f.libID, name, st.Size(), st.ModTime().UnixNano(), scanReason("epub", errors.New(detail))); err != nil {
			t.Fatal(err)
		}
	}
	refused("older.epub", `failed parsing asset: resource: error 500: xml: encoding "iso-8859-1" declared but Decoder.CharsetReader is nil`)
	refused("other.epub", "failed parsing asset")
	stats, err := f.sc.Scan(ctx, f.libID)
	if err != nil {
		t.Fatal(err)
	}
	if stats.Saved != 1 || stats.Unchanged != 1 {
		t.Errorf("stats = %+v", stats)
	}
	errs, _ := f.st.ScanErrors(ctx)
	if len(errs) != 1 || errs[0].Path != "other.epub" {
		t.Errorf("scan errors = %v", errs)
	}
}
