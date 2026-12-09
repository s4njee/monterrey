package httpapi

import (
	"archive/zip"
	"context"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/store"
)

func searchEPUB(t *testing.T, path, text string) {
	t.Helper()
	source, err := zip.OpenReader(filepath.Join("testdata", "opds", "epub3.epub"))
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	dest, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	archive := zip.NewWriter(dest)
	for _, f := range source.File {
		if f.Name != "OEBPS/ch2.xhtml" {
			if err := archive.Copy(f); err != nil {
				t.Fatal(err)
			}
			continue
		}
		page, err := archive.CreateHeader(&zip.FileHeader{Name: f.Name, Method: f.Method})
		if err != nil {
			t.Fatal(err)
		}
		_, err = io.WriteString(page, `<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Notindexedhead</title></head><body>
			<p>Hello. `+text+` Here is some context.</p><script>Notindexedscript</script></body></html>`)
		if err != nil {
			t.Fatal(err)
		}
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	if err := dest.Close(); err != nil {
		t.Fatal(err)
	}
}

func TestLibrarySearchIndexesAndJumpsToPublicationText(t *testing.T) {
	app := newAppWithUploadDir(t, false, nil, t.TempDir())
	admin := app.setupAdmin()
	ctx := context.Background()
	roots := app.sc.Roots()
	open, private := roots[0], roots[1]
	file := filepath.Join(open.Path, "Example.epub")
	searchEPUB(t, file, "The caf<em>é</em> houses a <em>weather</em>station. A bronze telescope rests nearby.")
	searchEPUB(t, filepath.Join(private.Path, "Another.epub"), "A distinctly private observatory also has a weatherstation.")
	pdf, err := os.ReadFile(filepath.Join("testdata", "opds", "field-guide.pdf"))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(open.Path, "Guide.pdf"), pdf, 0o644); err != nil {
		t.Fatal(err)
	}
	scan, err := os.ReadFile(filepath.Join("testdata", "opds", "scanned.pdf"))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(open.Path, "Scanned.pdf"), scan, 0o644); err != nil {
		t.Fatal(err)
	}
	labelled, err := os.ReadFile(filepath.Join("..", "pdfdoc", "testdata", "labels.pdf"))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(open.Path, "Labelled.pdf"), labelled, 0o644); err != nil {
		t.Fatal(err)
	}
	catalogComic(t, filepath.Join(open.Path, "Picture.cbz"), "Image catalogue", "Titleonly", "1")
	for _, root := range roots {
		if _, err := app.sc.Scan(ctx, root.ID); err != nil {
			t.Fatal(err)
		}
	}
	admin.json("POST", "/api/admin/users", map[string]any{"username": "reader", "password": pw, "libraryIds": []int64{open.ID}}, 201, nil)
	reader := app.device("reader", pw)
	all := app.device("ada", pw)
	var account struct {
		User struct{ LibraryIDs []int64 }
	}
	reader.json("GET", "/api/me", nil, 200, &account)
	if len(account.User.LibraryIDs) != 1 || account.User.LibraryIDs[0] != open.ID {
		t.Fatalf("reader's allowed libraries: %v, want %d", account.User.LibraryIDs, open.ID)
	}

	query := func(c *client, term string, params string, total int) []bookSummary {
		t.Helper()
		var result struct {
			Items []bookSummary
			Total int
		}
		c.json("GET", "/api/books?sort=title&q="+url.QueryEscape(term)+params, nil, 200, &result)
		if result.Total != total || len(result.Items) != total {
			t.Fatalf("search %q yielded %d/%d books, want %d. Allowed library %d, private library %d. Results: %+v",
				term, len(result.Items), result.Total, total, open.ID, private.ID, result.Items)
		}
		return result.Items
	}
	query(reader, "weatherstation", "", 0) // metadata-only callers keep their behavior
	query(all, "weatherstation", "&text=1", 2)
	results := query(reader, "cafe weatherstation", "&text=1", 1)
	book := results[0]
	if len(book.TextMatches) != 1 {
		t.Fatalf("expected one EPUB passage: %+v", book)
	}
	hit := book.TextMatches[0]
	if !strings.HasSuffix(hit.Locator.Href, "ch2.xhtml") || hit.Locator.Type != "application/xhtml+xml" ||
		hit.Locator.Locations.Position < 2 || hit.Locator.Text == nil || hit.Locator.Text.Highlight != "café" ||
		!strings.Contains(hit.Snippet.After, "weatherstation") || !strings.Contains(hit.Locator.Text.Before, "The ") {
		t.Fatalf("EPUB passage or anchor wrong: %+v", hit)
	}
	query(reader, "Notindexedhead", "&text=1", 0)
	query(reader, "Notindexedscript", "&text=1", 0)
	query(reader, "distinctly private", "&text=1", 0)
	query(reader, "weatherstation", fmt.Sprintf("&text=1&library=%d", private.ID), 0)

	paged := query(reader, "wrens", "&text=1", 1)[0]
	if paged.Format != "pdf" || len(paged.TextMatches) != 3 {
		t.Fatalf("PDF was not grouped or result limit missing: %+v", paged)
	}
	for _, p := range paged.TextMatches {
		if p.Locator.Href != "publication.pdf" || p.Locator.Type != "application/pdf" ||
			p.Locator.Locations.Position < 2 || len(p.Locator.Locations.Fragments) != 1 ||
			!strings.EqualFold(p.Snippet.Highlight, "wrens") {
			t.Fatalf("PDF page anchor wrong: %+v", p)
		}
	}
	// Search in one PDF: every page with the word, in page order (PR-4).
	var inBook struct {
		Results []struct {
			Locator store.PassageLocator
			Chapter string
		}
		Total      int
		Searchable bool
	}
	reader.json("GET", "/api/books/"+paged.ID+"/search?q=wrens", nil, 200, &inBook)
	if !inBook.Searchable || inBook.Total < len(paged.TextMatches) || len(inBook.Results) != inBook.Total {
		t.Fatalf("PDF search in the book: %+v", inBook)
	}
	last := 0
	for _, hit := range inBook.Results {
		loc := hit.Locator
		if loc.Type != "application/pdf" || loc.Locations.Position < last || loc.Text == nil ||
			!strings.EqualFold(loc.Text.Highlight, "wrens") ||
			len(loc.Locations.Fragments) != 1 || loc.Locations.Fragments[0] != fmt.Sprintf("page=%d", loc.Locations.Position) {
			t.Fatalf("PDF search result out of order or without its page: %+v", inBook.Results)
		}
		last = loc.Locations.Position
	}
	reader.json("GET", "/api/books/"+paged.ID+"/search?q=zzzznothing", nil, 200, &inBook)
	if !inBook.Searchable || inBook.Total != 0 || len(inBook.Results) != 0 {
		t.Fatalf("no match should be an empty, searchable result: %+v", inBook)
	}
	var scanned []bookSummary
	{
		var result struct{ Items []bookSummary }
		reader.json("GET", "/api/books?q=Scanned", nil, 200, &result)
		scanned = result.Items
	}
	if len(scanned) != 1 || scanned[0].Format != "pdf" {
		t.Fatalf("scanned PDF not listed: %+v", scanned)
	}
	reader.json("GET", "/api/books/"+scanned[0].ID+"/search?q=wrens", nil, 200, &inBook)
	if inBook.Searchable || len(inBook.Results) != 0 {
		t.Fatalf("a PDF without text should say it can't be searched: %+v", inBook)
	}

	// A PDF's printed page numbers come with its details (PR-5).
	var detail struct{ PageLabels []string }
	reader.json("GET", "/api/books/"+paged.ID, nil, 200, &detail)
	if detail.PageLabels != nil {
		t.Fatalf("plain page numbers needn't be sent: %q", detail.PageLabels)
	}
	var labelledBooks struct{ Items []bookSummary }
	reader.json("GET", "/api/books?q=Labelled", nil, 200, &labelledBooks)
	if len(labelledBooks.Items) != 1 {
		t.Fatalf("labelled PDF not listed: %+v", labelledBooks)
	}
	reader.json("GET", "/api/books/"+labelledBooks.Items[0].ID, nil, 200, &detail)
	if strings.Join(detail.PageLabels, ",") != "i,ii,1,2,A-1" {
		t.Fatalf("page labels = %q", detail.PageLabels)
	}

	comic := query(reader, "Titleonly", "&text=1", 1)[0]
	if comic.Format != "cbz" || len(comic.TextMatches) != 0 {
		t.Fatalf("image-only matching is metadata only: %+v", comic)
	}

	// Existing installed catalogs reindex once, even with unchanged size and mtime.
	if _, err := app.st.DB.Exec("UPDATE books SET extract_version = 5 WHERE id = ?", book.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := app.st.DB.Exec("DELETE FROM book_passages WHERE book_id = ?", book.ID); err != nil {
		t.Fatal(err)
	}
	query(reader, "weatherstation", "&text=1", 0)
	stats, err := app.sc.Scan(ctx, open.ID)
	if err != nil || stats.Saved != 1 {
		t.Fatalf("upgrade scan: %+v, %v", stats, err)
	}
	if got := query(reader, "weatherstation", "&text=1", 1)[0].ID; got != book.ID {
		t.Fatalf("reindex changed the book identity: %s -> %s", book.ID, got)
	}
	stats, err = app.sc.Scan(ctx, open.ID)
	if err != nil || stats.Saved != 0 || stats.Unchanged != 5 {
		t.Fatalf("unchanged rescan: %+v, %v", stats, err)
	}

	searchEPUB(t, file, "A replacement introduces a green seismograph to the catalogue.")
	query(reader, "seismograph", "&text=1", 0)
	if _, err := app.sc.Scan(ctx, open.ID); err != nil {
		t.Fatal(err)
	}
	query(reader, "weatherstation", "&text=1", 0)
	query(reader, "seismograph", "&text=1", 1)
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	if _, err := app.sc.Scan(ctx, open.ID); err != nil {
		t.Fatal(err)
	}
	query(reader, "seismograph", "&text=1", 0)
	if _, err := app.st.PurgeMissing(ctx, time.Now().Add(time.Hour).Unix()); err != nil {
		t.Fatal(err)
	}
	var remaining int
	if err := app.st.DB.QueryRow("SELECT count(*) FROM book_text_fts WHERE book_text_fts MATCH 'seismograph'").Scan(&remaining); err != nil || remaining != 0 {
		t.Fatalf("removed book left stale searchable passages: %d, %v", remaining, err)
	}
}
