package httpapi

import (
	"encoding/json"
	"net/http"
	"net/url"
	"slices"
	"strings"

	"monterrey/server/internal/store"
)

// The home page's shelves (B10.3), in the order each reader chose.

type homeShelf struct {
	ID     string          `json:"id"`
	Name   string          `json:"name"`
	Hidden bool            `json:"hidden,omitempty"`
	Query  string          `json:"query"` // the listing it opens, "" when it has none
	Books  []bookSummary   `json:"books,omitempty"`
	Series []seriesSummary `json:"series,omitempty"`
}

const shelfLength = 20

func (a *api) homeShelves(w http.ResponseWriter, r *http.Request) {
	ctx, user := r.Context(), currentUser(r).ID
	shelves := []homeShelf{
		{ID: "continue", Name: "Continue reading", Query: "status=reading"},
		{ID: "ondeck", Name: "On deck"},
		{ID: "added", Name: "Recently added", Query: "sort=added"},
		{ID: "updated", Name: "Recently updated series", Query: "sort=added&view=series"},
		{ID: "want", Name: "Want to read", Query: "status=want"},
	}
	filters, err := a.Store.UserItems(ctx, user, "filter", "", false)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	pinned := map[string]savedFilter{}
	for _, item := range filters {
		var f savedFilter
		if json.Unmarshal(item.Value, &f) == nil && f.Pinned {
			pinned["filter:"+item.ID] = f
			q := f.Query
			if f.Series {
				q = strings.TrimPrefix(q+"&view=series", "&")
			}
			shelves = append(shelves, homeShelf{ID: "filter:" + item.ID, Name: f.Name, Query: q})
		}
	}
	saved, err := a.Store.UserItems(ctx, user, "shelves", "", false)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	var layout shelfLayout
	if len(saved) > 0 {
		_ = json.Unmarshal(saved[0].Value, &layout)
	}
	shelves = arrangeShelves(shelves, layout)
	for i := range shelves {
		if s := &shelves[i]; !s.Hidden {
			if err := a.fillShelf(r, s, pinned[s.ID]); err != nil {
				a.internal(w, r, err)
				return
			}
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"shelves": shelves})
}

// arrangeShelves puts shelves in the reader's order. One they haven't placed comes after
// the shelf it follows by default.
func arrangeShelves(shelves []homeShelf, layout shelfLayout) []homeShelf {
	order := slices.Clone(layout.Order)
	for i, s := range shelves {
		if slices.Contains(order, s.ID) {
			continue
		}
		at := 0
		if i > 0 {
			at = slices.Index(order, shelves[i-1].ID) + 1
		}
		order = slices.Insert(order, at, s.ID)
	}
	out := make([]homeShelf, 0, len(shelves))
	for _, id := range order {
		if i := slices.IndexFunc(shelves, func(s homeShelf) bool { return s.ID == id }); i >= 0 &&
			!slices.ContainsFunc(out, func(s homeShelf) bool { return s.ID == id }) {
			s := shelves[i]
			s.Hidden = slices.Contains(layout.Hidden, id)
			out = append(out, s)
		}
	}
	return out
}

func (a *api) fillShelf(r *http.Request, s *homeShelf, filter savedFilter) error {
	ctx, user := r.Context(), currentUser(r).ID
	books := func(o store.ListOptions) error {
		o.UserID, o.Limit = user, shelfLength
		res, err := a.Store.ListBooks(ctx, o)
		for i := range res.Books {
			s.Books = append(s.Books, summarize(&res.Books[i]))
		}
		return err
	}
	series := func(o store.ListOptions) error {
		o.UserID, o.Limit = user, shelfLength
		res, err := a.Store.ListSeries(ctx, store.SeriesOptions{ListOptions: o})
		for i := range res.Series {
			s.Series = append(s.Series, summarizeSeries(&res.Series[i]))
		}
		return err
	}
	switch s.ID {
	case "continue":
		return books(store.ListOptions{Status: "reading", Sort: "recent"})
	case "ondeck":
		next, err := a.Store.OnDeck(ctx, user, shelfLength)
		for i := range next {
			s.Books = append(s.Books, summarize(&next[i]))
		}
		return err
	case "added":
		return books(store.ListOptions{Sort: "added", Home: true})
	case "updated":
		return series(store.ListOptions{Sort: "added", Home: true})
	case "want":
		return books(store.ListOptions{Status: "want", Sort: "recent"})
	}
	q, err := url.ParseQuery(filter.Query)
	if err != nil {
		return nil
	}
	o := store.ListOptions{Sort: q.Get("sort")}
	if readFilters(q, &o) != "" || readDates(q, &o) != "" {
		return nil // saved by a newer version
	}
	if filter.Series {
		return series(o)
	}
	return books(o)
}
