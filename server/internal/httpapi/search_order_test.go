package httpapi

import (
	"context"
	"path/filepath"
	"slices"
	"testing"

	"monterrey/server/internal/store"
)

// A book named by the search comes before books that only have the words in their text,
// whatever the sort, on every page and for the book that follows.
func TestSearchPutsMatchingTitlesFirst(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	root := app.sc.Roots()[0]
	searchEPUB(t, filepath.Join(root.Path, "One.epub"), "They speak of many voyages.")
	searchEPUB(t, filepath.Join(root.Path, "Two.epub"), "More voyages, and voyages again.")
	catalogComic(t, filepath.Join(root.Path, "Zed.cbz"), "Zed", "Zebra Voyages", "1")
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}
	// Opened last, so the default order would put it first.
	if _, err := app.st.DB.Exec(`INSERT INTO user_books (user_id, book_id, last_opened_at)
		SELECT 1, id, 4000000000000 FROM books WHERE rel_path = 'Two.epub'`); err != nil {
		t.Fatal(err)
	}

	type page struct {
		Items      []bookSummary
		Total      int
		NextCursor string
	}
	for _, sort := range []string{"", "&sort=title", "&sort=added", "&sort=author"} {
		var ids []string
		var formats []string
		cursor := ""
		for {
			var got page
			admin.json("GET", "/api/books?q=voyages&text=1&limit=1"+sort+cursor, nil, 200, &got)
			if got.Total != 3 {
				t.Fatalf("%q found %d books, want 3", sort, got.Total)
			}
			for _, b := range got.Items {
				ids, formats = append(ids, b.ID), append(formats, b.Format)
			}
			if got.NextCursor == "" {
				break
			}
			cursor = "&cursor=" + got.NextCursor
		}
		if !slices.Equal(formats, []string{"cbz", "epub", "epub"}) {
			t.Errorf("%q listed %v, want the book with the matching title first", sort, formats)
		}
		if sort == "" {
			var two string
			if err := app.st.DB.QueryRow(`SELECT id FROM books WHERE rel_path = 'Two.epub'`).Scan(&two); err != nil {
				t.Fatal(err)
			}
			if ids[1] != two {
				t.Error("books that match only in their text should keep the order asked for")
			}
			next, err := app.st.BookAfter(context.Background(),
				store.ListOptions{UserID: 1, Query: "voyages", SearchText: true}, ids[0])
			if err != nil || next.ID != ids[1] {
				t.Errorf("the book after the first = %+v, %v; want the second listed", next, err)
			}
		}
	}
}
