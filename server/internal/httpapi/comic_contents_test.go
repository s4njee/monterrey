package httpapi

import (
	"reflect"
	"testing"

	"monterrey/server/internal/store"
)

// A comic's chapters name the page each starts on (B8.12): pages are positions.
func TestComicContents(t *testing.T) {
	b := &store.BookWithState{Book: &store.Book{Format: "cbz"}}
	for _, name := range []string{"a/1.png", "a/2.png", "b/1.png", "b/2.png", "b/3.png", "c/1.png"} {
		b.Pages = append(b.Pages, store.Page{Name: name})
	}
	b.TOC = []store.TOCEntry{{Title: "A", Href: "a/1.png"}, {Title: "B", Href: "b/1.png"}, {Title: "Gone", Href: "x.png"}, {Title: "C", Href: "c/1.png"}}
	b.State.Locator = `{"href":"b/2.png","locations":{"position":4}}`
	got := contents(b)
	want := []contentsEntry{
		{Title: "A", Href: "a/1.png", StartPosition: 1, Pages: 2, State: "read"},
		{Title: "B", Href: "b/1.png", StartPosition: 3, Pages: 3, State: "current"},
		{Title: "C", Href: "c/1.png", StartPosition: 6, Pages: 1, State: "unread"},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("contents:\n got %+v\nwant %+v", got, want)
	}
	b.TOC = nil
	if got := contents(b); got == nil || len(got) != 0 {
		t.Fatalf("no chapters: %#v, want an empty list", got)
	}
}
