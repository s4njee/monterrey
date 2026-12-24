package library

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/store"
)

func sampleDir(t *testing.T) string {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	dir := filepath.Join(filepath.Dir(file), "../../../tools/sample-library/books")
	if _, err := os.Stat(dir); err != nil {
		t.Skip("sample library not built; run `make sample-library`")
	}
	return dir
}

func copyFile(t *testing.T, src, dst string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		t.Fatal(err)
	}
	in, err := os.Open(src)
	if err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	out, err := os.Create(dst)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.Copy(out, in); err != nil {
		t.Fatal(err)
	}
	out.Close()
}

type fixture struct {
	st      *store.Store
	sc      *Scanner
	libID   int64
	libDir  string
	dataDir string
}

func newFixture(t *testing.T, files map[string]string) *fixture {
	t.Helper()
	samples := sampleDir(t)
	f := emptyFixture(t)
	for dst, src := range files {
		copyFile(t, filepath.Join(samples, src), filepath.Join(f.libDir, dst))
	}
	return f
}

// emptyFixture is a library without books, for tests that write their own.
func emptyFixture(t *testing.T) *fixture {
	t.Helper()
	ctx := context.Background()
	libDir, dataDir := t.TempDir(), t.TempDir()
	st, err := store.Open(ctx, ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	ids, err := st.SyncLibraries(ctx, []store.EnvLibrary{{Name: "Test", Root: libDir}})
	if err != nil {
		t.Fatal(err)
	}
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	sc := NewScanner(st, dataDir, []Root{{ID: ids["Test"], Name: "Test", Path: libDir}}, log, 24*time.Hour)
	return &fixture{st: st, sc: sc, libID: ids["Test"], libDir: libDir, dataDir: dataDir}
}

func (f *fixture) books(t *testing.T) map[string]store.BookWithState {
	t.Helper()
	u, err := f.st.UserByName(context.Background(), "tester")
	if err != nil {
		u, _ = f.st.CreateUser(context.Background(), "tester", "x", true)
	}
	res, err := f.st.ListBooks(context.Background(), store.ListOptions{UserID: u.ID, Limit: 500})
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]store.BookWithState{}
	for _, b := range res.Books {
		out[b.RelPath] = b
	}
	return out
}

func TestScanExtractsMetadata(t *testing.T) {
	f := newFixture(t, map[string]string{
		"Eliot/Middlemarch.epub":              "Books/george-eliot_middlemarch.epub",
		"The Age of Innocence.epub":           "Books/edith-wharton_the-age-of-innocence.epub",
		"Fixtures/epub2.epub":                 "Books/Fixtures/epub2-ncx-only.epub",
		"Fixtures/rtl.epub":                   "Books/Fixtures/rtl-arabic.epub",
		"Fixtures/no-cover.epub":              "Books/Fixtures/no-cover.epub",
		"Fixtures/corrupt.epub":               "Books/Fixtures/corrupt.epub",
		"Comics/Sample Series 001.cbz":        "Comics/Sample Series/Sample Series 001.cbz",
		"Comics/Sample Series/Sample 002.cbz": "Comics/Sample Series/Sample Series 002.cbz",
		"Comics/manga.cbz":                    "Comics/manga-rtl.cbz",
	})
	ctx := context.Background()
	stats, err := f.sc.Scan(ctx, f.libID)
	if err != nil {
		t.Fatal(err)
	}
	if stats.Seen != 9 || stats.Saved != 8 || stats.Failed != 1 {
		t.Fatalf("stats = %+v", stats)
	}
	books := f.books(t)

	mm := books["Eliot/Middlemarch.epub"]
	if mm.Title != "Middlemarch" || len(mm.Authors) != 1 || mm.Authors[0].Name != "George Eliot" || mm.SortAuthor != "Eliot, George" {
		t.Errorf("middlemarch metadata: %q %+v %q", mm.Title, mm.Authors, mm.SortAuthor)
	}
	if mm.PageCount < 800 || mm.WordCount < 300_000 || len(mm.Spine) < 90 || len(mm.TOC) == 0 || !mm.HasCover || mm.Description == "" {
		t.Errorf("middlemarch details: pages %d words %d spine %d toc %d cover %v", mm.PageCount, mm.WordCount, len(mm.Spine), len(mm.TOC), mm.HasCover)
	}
	if _, err := os.Stat(CoverPath(f.dataDir, mm.ID, "sm")); err != nil {
		t.Errorf("cover thumbnail missing: %v", err)
	}
	// Standard Ebooks supplies "Age of Innocence, The"; without one we drop the article.
	if aoi := books["The Age of Innocence.epub"]; !strings.HasPrefix(aoi.SortTitle, "Age of Innocence") {
		t.Errorf("sort title = %q", aoi.SortTitle)
	}
	if e2 := books["Fixtures/epub2.epub"]; e2.Series != "Fixtures" || e2.SeriesIndex == nil || *e2.SeriesIndex != 2 || len(e2.TOC) != 3 {
		t.Errorf("epub2: series %q %v toc %d", e2.Series, e2.SeriesIndex, len(e2.TOC))
	}
	if rtl := books["Fixtures/rtl.epub"]; rtl.ReadingDirection != "rtl" || rtl.Language != "ar" {
		t.Errorf("rtl: %q %q", rtl.ReadingDirection, rtl.Language)
	}
	if nc := books["Fixtures/no-cover.epub"]; nc.HasCover {
		t.Error("no-cover.epub has a cover")
	}

	c1 := books["Comics/Sample Series 001.cbz"]
	if c1.Format != "cbz" || c1.Title != "Sample Series #1: The First One" || c1.PageCount != 8 || !c1.Pages[4].Spread || !c1.HasCover {
		t.Errorf("cbz 001: %q pages %d cover %v", c1.Title, c1.PageCount, c1.HasCover)
	}
	if c2 := books["Comics/Sample Series/Sample 002.cbz"]; c2.Series != "Sample" || c2.PageCount != 5 {
		t.Errorf("cbz 002 (filename guess): series %q pages %d", c2.Series, c2.PageCount)
	}
	if m := books["Comics/manga.cbz"]; m.ReadingDirection != "rtl" {
		t.Errorf("manga direction %q", m.ReadingDirection)
	}

	errs, _ := f.st.ScanErrors(ctx)
	if len(errs) != 1 || errs[0].Path != "Fixtures/corrupt.epub" {
		t.Errorf("scan errors = %+v", errs)
	}

	// Second scan: everything unchanged, nothing re-parsed.
	again, _ := f.sc.Scan(ctx, f.libID)
	if again.Saved != 0 || again.Unchanged != 9 || again.Failed != 0 {
		t.Errorf("rescan = %+v", again)
	}
}

func TestMoveKeepsIdentityAndMissingIsNotDeleted(t *testing.T) {
	f := newFixture(t, map[string]string{"a/Persuasion.epub": "Books/jane-austen_persuasion.epub"})
	ctx := context.Background()
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	before := f.books(t)["a/Persuasion.epub"]

	// Move the file: same content, new folder.
	if err := os.MkdirAll(filepath.Join(f.libDir, "b"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(filepath.Join(f.libDir, "a/Persuasion.epub"), filepath.Join(f.libDir, "b/Persuasion.epub")); err != nil {
		t.Fatal(err)
	}
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	after := f.books(t)
	if len(after) != 1 || after["b/Persuasion.epub"].ID != before.ID {
		t.Fatalf("move: before %s, after %+v", before.ID, after)
	}

	// Unmounted root: scan errors out and nothing is marked missing.
	hidden := f.libDir + ".away"
	if err := os.Rename(f.libDir, hidden); err != nil {
		t.Fatal(err)
	}
	if _, err := f.sc.Scan(ctx, f.libID); err == nil {
		t.Fatal("expected an error for an unavailable root")
	}
	if len(f.books(t)) != 1 {
		t.Fatal("books disappeared while the root was unavailable")
	}
	_ = os.Rename(hidden, f.libDir)

	// Deleted file: marked missing (hidden from lists) but kept in the store.
	_ = os.Remove(filepath.Join(f.libDir, "b/Persuasion.epub"))
	st, _ := f.sc.Scan(ctx, f.libID)
	if st.Missing != 1 || len(f.books(t)) != 0 {
		t.Fatalf("missing: %+v", st)
	}
	if b, err := f.st.Book(ctx, before.ID); err != nil || b.MissingSince == nil {
		t.Fatalf("missing book should be kept: %v", err)
	}
}

func TestWatcherPicksUpNewBooks(t *testing.T) {
	f := newFixture(t, nil)
	Debounce = 200 * time.Millisecond
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go f.sc.Run(ctx, true, 0)
	time.Sleep(300 * time.Millisecond) // initial scan + watches

	copyFile(t, filepath.Join(sampleDir(t), "Books/willa-cather_my-antonia.epub"), filepath.Join(f.libDir, "new/My Antonia.epub"))
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		if _, ok := f.books(t)["new/My Antonia.epub"]; ok {
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	t.Fatal("new book not picked up within 10s")
}

func TestSortTitle(t *testing.T) {
	if got := SortTitle("The Age of Innocence"); got != "Age of Innocence" {
		t.Errorf("SortTitle = %q", got)
	}
}

func TestPlainTextAndWords(t *testing.T) {
	if got := plainText("<p>One &amp; two</p><p>Three<br/>four</p>"); got != "One & two\n\nThree\nfour" {
		t.Errorf("plainText = %q", got)
	}
	if n := countWords("<html><head><title>x y z</title></head><body><p>Hello, world. 你好</p></body></html>"); n != 4 {
		t.Errorf("countWords = %d", n)
	}
}

// Contents entries pointing at #sections inside one chapter file record where each
// section is, and books stored by an older extraction get it on the next scan.
func TestSectionsInsideOneFile(t *testing.T) {
	f := newFixture(t, map[string]string{"sections.epub": "Books/Fixtures/sections-one-file.epub"})
	ctx := context.Background()
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	check := func(when string) {
		t.Helper()
		b := f.books(t)["sections.epub"]
		if len(b.TOC) != 2 || len(b.TOC[0].Children) != 3 {
			t.Fatalf("%s: toc = %+v", when, b.TOC)
		}
		s := b.TOC[0].Children
		if !(s[0].Progression > 0 && s[0].Progression < s[1].Progression && s[1].Progression < s[2].Progression && s[2].Progression < 1) {
			t.Fatalf("%s: section progressions %v %v %v", when, s[0].Progression, s[1].Progression, s[2].Progression)
		}
		// Three equal sections: each starts about a third further into the file.
		if s[1].Progression < 0.25 || s[1].Progression > 0.45 || s[2].Progression < 0.6 || s[2].Progression > 0.8 {
			t.Fatalf("%s: sections at %v %v %v", when, s[0].Progression, s[1].Progression, s[2].Progression)
		}
		if b.TOC[0].Progression != 0 || b.TOC[1].Progression != 0 {
			t.Fatalf("%s: whole-file entries should start at 0: %+v", when, b.TOC)
		}
	}
	check("first scan")

	// A book saved by extraction version 1 (before fragments were placed) is
	// re-extracted even though the file hasn't changed, then left alone.
	if _, err := f.st.DB.ExecContext(ctx, `UPDATE books SET extract_version = 1,
		toc = '[{"title":"1 Introduction","href":"OEBPS/ch1.xhtml"}]'`); err != nil {
		t.Fatal(err)
	}
	stats, err := f.sc.Scan(ctx, f.libID)
	if err != nil || stats.Saved != 1 || stats.Unchanged != 0 {
		t.Fatalf("rescan of an old extraction: %+v %v", stats, err)
	}
	check("after re-extraction")
	stats, err = f.sc.Scan(ctx, f.libID)
	if err != nil || stats.Saved != 0 || stats.Unchanged != 1 {
		t.Fatalf("third scan should skip it: %+v %v", stats, err)
	}
}

func TestPDFs(t *testing.T) {
	f := newFixture(t, map[string]string{
		"Guides/field-guide.pdf": "Books/Fixtures/field-guide.pdf",
		"untitled.pdf":           "Books/Fixtures/untitled.pdf",
	})
	if _, err := f.sc.Scan(context.Background(), f.libID); err != nil {
		t.Fatal(err)
	}
	books := f.books(t)
	g := books["Guides/field-guide.pdf"]
	if g.Format != "pdf" || g.Title != "A Small Field Guide" || len(g.Authors) != 1 || g.Authors[0].Sort != "Fixture, Ada" ||
		g.Year == nil || *g.Year != 2019 || g.PageCount != 12 || !g.HasCover || g.Description == "" {
		t.Fatalf("field guide = %+v", g.Book)
	}
	if len(g.Pages) != 12 || g.Pages[0].Width != 432 || g.Pages[0].Height != 648 || g.Pages[0].Spread {
		t.Fatalf("pages = %+v", g.Pages[:1])
	}
	if u := books["untitled.pdf"]; len(u.Pages) != 3 || !u.Pages[1].Spread || u.Pages[1].Width != 792 {
		t.Fatalf("untitled pages = %+v", u.Pages)
	}
	if len(g.Spine) != 1 || g.Spine[0].Href != PDFHref || g.Spine[0].Positions != 12 {
		t.Fatalf("spine = %+v", g.Spine)
	}
	if len(g.TOC) != 4 || g.TOC[1].Href != "publication.pdf#page=2" || len(g.TOC[1].Children) != 2 ||
		g.TOC[1].Children[1].Href != "publication.pdf#page=5" {
		t.Fatalf("toc = %+v", g.TOC)
	}
	if _, err := os.Stat(CoverPath(f.sc.DataDir, g.ID, "sm")); err != nil {
		t.Fatalf("cover not written: %v", err)
	}
	// A word processor's title gives way to the file name.
	if u := books["untitled.pdf"]; u.Title != "untitled" || u.PageCount != 3 || len(u.TOC) != 0 || len(u.Authors) != 0 {
		t.Fatalf("untitled = %+v", u.Book)
	}
}

func TestFixedLayoutEPUBs(t *testing.T) {
	f := newFixture(t, map[string]string{
		"picture-book.epub": "Books/Fixtures/picture-book.epub",
		"manga.epub":        "Books/Fixtures/manga-fixed-layout.epub",
		"no-cover.epub":     "Books/Fixtures/no-cover.epub",
	})
	if _, err := f.sc.Scan(context.Background(), f.libID); err != nil {
		t.Fatal(err)
	}
	books := f.books(t)
	p := books["picture-book.epub"]
	// One position per page, and the cover image is the book's cover.
	if p.Format != "epub" || p.Layout != "fixed" || p.PageCount != 9 || len(p.Spine) != 9 || !p.HasCover ||
		p.Spine[3].Positions != 1 || len(p.TOC) != 3 {
		t.Fatalf("picture book = %+v", p.Book)
	}
	if m := books["manga.epub"]; m.Layout != "fixed" || m.ReadingDirection != "rtl" {
		t.Fatalf("manga = %+v", m.Book)
	}
	if r := books["no-cover.epub"]; r.Layout != "reflowable" {
		t.Fatalf("reflowable layout = %q", r.Layout)
	}
}

func TestPDFTitlesAndAuthors(t *testing.T) {
	for title, want := range map[string]string{
		"Microsoft Word - Thesis final.docx": "file", "Untitled": "file", "": "file",
		"Microsoft Word - The Real Title": "The Real Title", "On Moss": "On Moss",
	} {
		if got := pdfTitle(title, "/b/file.pdf"); got != want {
			t.Errorf("pdfTitle(%q) = %q, want %q", title, got, want)
		}
	}
	if got := pdfAuthors("Ada Fixture; Bo Example & Administrator"); len(got) != 2 || got[1] != "Bo Example" {
		t.Errorf("pdfAuthors = %q", got)
	}
}

// A comics library made of some of a folder's subfolders: the rest of the folder, files
// other than comics and empty placeholders aren't listed.
func TestComicLibraryFromFolders(t *testing.T) {
	f := newFixture(t, map[string]string{
		"Marvel/X/Sample Series 001.cbz":             "Comics/Sample Series/Sample Series 001.cbz",
		"Chronology 01 (1939)/Sample Series 002.cbz": "Comics/Sample Series/Sample Series 002.cbz",
		"Chronology 01 (1939)/extras/guide.pdf":      "Books/Fixtures/untitled.pdf",
		"Backup/Sample Series 001.cbz":               "Comics/Sample Series/Sample Series 001.cbz",
	})
	empty := filepath.Join(f.libDir, "Chronology 05 (1980)", "198007 Tales to Astonish v2 008.cbz")
	if err := os.MkdirAll(filepath.Dir(empty), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(empty, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	root := f.sc.roots[f.libID]
	root.Folders = []string{
		filepath.Join(f.libDir, "Marvel"), filepath.Join(f.libDir, "Chronology 01 (1939)"), filepath.Join(f.libDir, "Chronology 05 (1980)"),
	}
	root.ComicsOnly = true
	f.sc.roots[f.libID] = root

	stats, err := f.sc.Scan(context.Background(), f.libID)
	if err != nil {
		t.Fatal(err)
	}
	books := f.books(t)
	if len(books) != 2 || books["Marvel/X/Sample Series 001.cbz"].Format != "cbz" || books["Chronology 01 (1939)/Sample Series 002.cbz"].ID == "" {
		t.Fatalf("books = %v", keys(books))
	}
	if stats.Seen != 2 || stats.Failed != 0 {
		t.Fatalf("stats = %+v", stats)
	}

	// With one of its folders gone (an unmounted drive), nothing is marked missing.
	if err := os.RemoveAll(filepath.Join(f.libDir, "Chronology 05 (1980)")); err != nil {
		t.Fatal(err)
	}
	if _, err := f.sc.Scan(context.Background(), f.libID); !errors.Is(err, ErrRootUnavailable) {
		t.Fatalf("scan without a folder: %v", err)
	}
	if books := f.books(t); len(books) != 2 {
		t.Fatalf("books marked missing while a folder was unavailable: %v", keys(books))
	}
}

func keys[V any](m map[string]V) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	return out
}

func TestScanProgress(t *testing.T) {
	files := map[string]string{}
	for i := range 60 {
		files[fmt.Sprintf("%02d.cbz", i)] = "Comics/Sample Series/Sample Series 001.cbz"
	}
	f := newFixture(t, files)
	if _, ok := f.sc.Progress(f.libID); ok {
		t.Fatal("progress before a scan")
	}
	done := make(chan Stats)
	go func() {
		stats, _ := f.sc.Scan(context.Background(), f.libID)
		done <- stats
	}()
	var seen []Progress
	for {
		select {
		case stats := <-done:
			if stats.Saved != 60 {
				t.Fatalf("stats = %+v", stats)
			}
			if _, ok := f.sc.Progress(f.libID); ok {
				t.Fatal("progress after the scan finished")
			}
			for _, p := range seen {
				if p.Found > 60 || p.Read > p.Total || p.Phase == "reading" && (p.Total != 60 || p.Found != 60) {
					t.Fatalf("inconsistent progress %+v", p)
				}
			}
			t.Logf("%d snapshots, last %+v", len(seen), seen[max(0, len(seen)-1):])
			return
		default:
			if p, ok := f.sc.Progress(f.libID); ok {
				seen = append(seen, p)
			}
			time.Sleep(time.Millisecond)
		}
	}
}
