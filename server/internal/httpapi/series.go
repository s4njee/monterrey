package httpapi

import (
	"archive/zip"
	"errors"
	"fmt"
	"io"
	"mime"
	"net/http"
	"os"
	"path"
	"strconv"
	"strings"
	"time"

	"monterrey/server/internal/store"
)

type seriesSummary struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	LibraryID int64  `json:"libraryId"`
	Library   string `json:"library"`
	Kind      string `json:"kind"` // its library's: books, comics or manga
	Books     int    `json:"books"`
	Finished  int    `json:"finished"`
	Started   int    `json:"started"`       // opened but not finished
	New       int    `json:"new,omitempty"` // arrived since you last read or looked at it
	// Progression is how much of the series is read, 0-1.
	Progression      float64   `json:"progression"`
	FirstYear        *int64    `json:"firstYear,omitempty"`
	LastYear         *int64    `json:"lastYear,omitempty"`
	UpdatedAt        int64     `json:"updatedAt"` // when a book was last added
	LastOpenedAt     *int64    `json:"lastOpenedAt,omitempty"`
	ReadingDirection string    `json:"readingDirection"`
	Cover            *coverURL `json:"cover"`
}

func summarizeSeries(s *store.Series) seriesSummary {
	out := seriesSummary{ID: s.ID, Name: s.Name, LibraryID: s.LibraryID, Library: s.LibraryName, Kind: s.Kind, Books: s.Books,
		Finished: s.Finished, Started: s.Started, New: s.New, Progression: s.Progression, FirstYear: s.FirstYear, LastYear: s.LastYear,
		UpdatedAt: s.UpdatedAt, LastOpenedAt: s.LastOpenedAt, ReadingDirection: s.Direction}
	if s.Cover != "" {
		out.Cover = coverOf(s.Cover, s.CoverUpdatedAt)
	}
	return out
}

func coverOf(bookID string, updatedAt int64) *coverURL {
	v := strconv.FormatInt(updatedAt, 36)
	return &coverURL{Small: "/api/books/" + bookID + "/cover?size=sm&v=" + v, Medium: "/api/books/" + bookID + "/cover?size=md&v=" + v}
}

type seriesDetail struct {
	seriesSummary
	Description string `json:"description,omitempty"`
	// Continue is the book to go on with, null when all are finished.
	Continue *bookSummary `json:"continue"`
	// Items are its books in reading order: volumes, then chapters or issues, then specials.
	Items []bookSummary `json:"items"`
}

var validSeriesSort = map[string]bool{"": true, "recent": true, "title": true, "added": true, "author": true, "progress": true, "started": true}

func (a *api) listSeries(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	opts := store.SeriesOptions{ListOptions: store.ListOptions{Sort: q.Get("sort"), Cursor: q.Get("cursor")}, Unread: q.Get("unread") == "1"}
	if !listFilters(w, r, &opts.ListOptions) || !dateFilters(w, r, &opts.ListOptions) {
		return
	}
	if !validSeriesSort[opts.Sort] {
		writeError(w, http.StatusBadRequest, "sort must be recent, title, added, author, progress or started")
		return
	}
	if v := q.Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 {
			writeError(w, http.StatusBadRequest, "limit must be a positive integer")
			return
		}
		opts.Limit = n
	}
	res, err := a.Store.ListSeries(r.Context(), opts)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	// One-off comics are in no series, so a shelf of series says how many it leaves out.
	alone := opts.ListOptions
	alone.SeriesID, alone.Sort, alone.Cursor, alone.Limit = store.NoSeries, "", "", 1
	others, err := a.Store.ListBooks(r.Context(), alone)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	items := make([]seriesSummary, len(res.Series))
	for i := range res.Series {
		items[i] = summarizeSeries(&res.Series[i])
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"items": items, "total": res.Total, "others": others.Total, "nextCursor": res.NextCursor,
	})
}

func (a *api) loadSeries(w http.ResponseWriter, r *http.Request) (*store.Series, []store.BookWithState, bool) {
	s, books, err := a.Store.SeriesForUser(r.Context(), currentUser(r).ID, r.PathValue("id"))
	if err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return nil, nil, false
	}
	return s, books, true
}

func (a *api) writeSeries(w http.ResponseWriter, s *store.Series, books []store.BookWithState) {
	d := seriesDetail{seriesSummary: summarizeSeries(s), Description: s.Description, Items: make([]bookSummary, len(books))}
	for i := range books {
		d.Items[i] = summarize(&books[i])
	}
	if i := store.ContinueSeries(books); i >= 0 {
		d.Continue = &d.Items[i]
	}
	writeJSON(w, http.StatusOK, d)
}

func (a *api) seriesDetail(w http.ResponseWriter, r *http.Request) {
	if s, books, ok := a.loadSeries(w, r); ok {
		if err := a.Store.SeeSeries(r.Context(), currentUser(r).ID, s.ID); err != nil {
			a.log.Warn("series not marked as seen", "series", s.ID, "err", err)
		}
		a.writeSeries(w, s, books)
	}
}

// setSeriesState marks all of a series read, or none of it.
func (a *api) setSeriesState(w http.ResponseWriter, r *http.Request) {
	_, books, ok := a.loadSeries(w, r)
	if !ok {
		return
	}
	var req struct {
		Status string `json:"status"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if req.Status != "" && req.Status != "finished" && req.Status != "want" {
		writeError(w, http.StatusBadRequest, "status must be finished, want or empty")
		return
	}
	var status *string
	if req.Status != "" {
		status = &req.Status
	}
	for _, b := range books {
		// Wanting a series leaves what's read or being read as it is.
		if b.State.Status == req.Status || req.Status == "want" && b.State.Status != "" {
			continue
		}
		if _, err := a.Store.SetSyncedBookState(r.Context(), currentUser(r).ID, b.ID, status, false, true, 0); err != nil {
			a.internal(w, r, err)
			return
		}
	}
	s, books, ok := a.loadSeries(w, r)
	if ok {
		a.writeSeries(w, s, books)
	}
}

// seriesFile sends a series' files as one ZIP, for keeping them from the browser. The
// files go in as they are; an issue of a larger archive, or a folder of images, as a CBZ.
func (a *api) seriesFile(w http.ResponseWriter, r *http.Request) {
	s, books, ok := a.loadSeries(w, r)
	if !ok {
		return
	}
	a.zipBooks(w, r, s.Name, books)
}

// booksFile sends several chosen books as one ZIP (B10.7).
func (a *api) booksFile(w http.ResponseWriter, r *http.Request) {
	ids := r.URL.Query()["book"]
	if len(ids) == 0 || len(ids) > 300 {
		writeError(w, http.StatusBadRequest, "name 1 to 300 books")
		return
	}
	found, err := a.Store.BooksForUser(r.Context(), currentUser(r).ID, ids)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	var books []store.BookWithState
	for _, id := range ids {
		if b := found[id]; b != nil {
			books = append(books, *b)
			delete(found, id)
		}
	}
	if len(books) == 0 {
		writeError(w, http.StatusNotFound, "not found")
		return
	}
	a.zipBooks(w, r, "Books", books)
}

func (a *api) zipBooks(w http.ResponseWriter, r *http.Request, name string, books []store.BookWithState) {
	if !a.mayDownload(w, r) {
		return
	}
	type entry struct {
		name, path string
		book       *store.Book
	}
	var entries []entry
	used := map[string]bool{}
	for i := range books {
		b := books[i].Book
		p, _, err := a.bookPath(r, &books[i])
		if err != nil {
			a.internal(w, r, err)
			return
		}
		if _, err := os.Stat(p); err != nil {
			writeError(w, http.StatusNotFound, b.Title+" is not available right now")
			return
		}
		// Files of one name from different folders are told apart by a number.
		name := fileName(b)
		for n := 2; used[strings.ToLower(name)]; n++ {
			ext := path.Ext(fileName(b))
			name = fmt.Sprintf("%s (%d)%s", strings.TrimSuffix(fileName(b), ext), n, ext)
		}
		used[strings.ToLower(name)] = true
		entries = append(entries, entry{name, p, b})
	}
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", mime.FormatMediaType("attachment", map[string]string{"filename": safeFileName(name) + ".zip"}))
	zw := zip.NewWriter(w)
	write := func(e entry) error {
		if err := r.Context().Err(); err != nil {
			return err
		}
		f, err := zw.CreateHeader(&zip.FileHeader{Name: e.name, Method: zip.Store, Modified: time.Unix(0, e.book.MTime)})
		if err != nil {
			return err
		}
		if e.book.Part != "" || e.book.Format == "images" {
			return writeCBZ(r.Context(), f, e.book, e.path)
		}
		src, err := os.Open(e.path)
		if err != nil {
			return err
		}
		defer src.Close()
		_, err = io.Copy(f, src)
		return err
	}
	var err error
	for _, e := range entries {
		if err = write(e); err != nil {
			break
		}
	}
	if err == nil {
		err = zw.Close()
	}
	if err != nil {
		a.log.Warn("books not sent", "name", name, "err", err)
		panic(http.ErrAbortHandler) // a broken ZIP fails the download
	}
}

// safeFileName is a name without the characters file systems refuse.
func safeFileName(name string) string {
	name = strings.Trim(strings.Map(func(r rune) rune {
		if r < ' ' || strings.ContainsRune(`/\:*?"<>|`, r) {
			return '-'
		}
		return r
	}, name), ". ")
	if name == "" {
		return "Series"
	}
	return name
}

// nextBook is what to read after a book, in the order it was opened from (B10.2): the
// reading list, decade or year named in the query, else its series.
func (a *api) nextBook(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	var opts store.ListOptions
	if !listFilters(w, r, &opts) || !dateFilters(w, r, &opts) {
		return
	}
	opts.Status = "" // finishing a book takes it off its shelf
	var next *store.BookWithState
	var err error
	if list := r.URL.Query().Get("list"); list != "" {
		next, err = a.Store.NextInList(r.Context(), currentUser(r).ID, list, b.ID)
	} else if opts.Decade != 0 || opts.Undated || opts.Year != 0 {
		if opts.Sort = "published"; r.URL.Query().Get("sort") == "grouped" {
			opts.Sort = "grouped"
		}
		next, err = a.Store.BookAfter(r.Context(), opts, b.ID)
	} else {
		next, err = a.Store.NextInSeries(r.Context(), currentUser(r).ID, b)
	}
	if errors.Is(err, store.ErrNotFound) {
		writeJSON(w, http.StatusOK, map[string]any{"next": nil})
		return
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"next": summarize(next)})
}
