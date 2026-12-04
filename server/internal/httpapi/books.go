package httpapi

import (
	"bytes"
	"encoding/json"
	"fmt"
	"image"
	"image/jpeg"
	"io"
	"math"
	"mime"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/readium/go-toolkit/pkg/pub"

	"monterrey/server/internal/comics"
	"monterrey/server/internal/library"
	"monterrey/server/internal/rwpm"
	"monterrey/server/internal/store"
)

// WordsPerMinute is the reading speed used until a user's own speed is measured
// (see reading.go and store.ReadingSpeed).
const WordsPerMinute = 250

// --- response shapes -------------------------------------------------------------

type bookState struct {
	Status           string          `json:"status,omitempty"`
	TotalProgression float64         `json:"totalProgression"`
	LastOpenedAt     *int64          `json:"lastOpenedAt,omitempty"`
	Locator          json.RawMessage `json:"locator,omitempty"`
}

type bookSummary struct {
	ID               string    `json:"id"`
	Format           string    `json:"format"`
	Title            string    `json:"title"`
	Subtitle         string    `json:"subtitle,omitempty"`
	Authors          []string  `json:"authors"`
	Series           string    `json:"series,omitempty"`
	SeriesIndex      *float64  `json:"seriesIndex,omitempty"`
	Year             *int64    `json:"year,omitempty"`
	PageCount        int       `json:"pageCount"`
	ReadingDirection string    `json:"readingDirection"`
	Layout           string    `json:"layout,omitempty"` // "fixed" for a pre-paginated EPUB
	LibraryID        int64     `json:"libraryId"`
	Cover            *coverURL `json:"cover"` // null: draw a typographic placeholder
	State            bookState `json:"state"`
}

type coverURL struct {
	Small  string `json:"small"`
	Medium string `json:"medium"`
}

type contentsEntry struct {
	Title         string `json:"title"`
	Href          string `json:"href"`
	Level         int    `json:"level"`
	StartPosition int    `json:"startPosition"` // 1-based Readium position where it starts
	Pages         int    `json:"pages"`         // positions until the next top-level entry
	State         string `json:"state"`         // read | current | unread
}

type bookDetail struct {
	bookSummary
	Description    string            `json:"description,omitempty"`
	Language       string            `json:"language,omitempty"`
	Publisher      string            `json:"publisher,omitempty"`
	Identifiers    []string          `json:"identifiers"`
	WordCount      int               `json:"wordCount"`
	PrintPageCount *int64            `json:"printPageCount,omitempty"`
	Contents       []contentsEntry   `json:"contents"`
	MinutesLeft    int               `json:"minutesLeft"`
	Highlights     int               `json:"highlights"`
	File           fileInfo          `json:"file"`
	Links          map[string]string `json:"links"`
}

type fileInfo struct {
	Name    string `json:"name"`
	Size    int64  `json:"size"`
	Library string `json:"library"`
}

func summarize(b *store.BookWithState) bookSummary {
	s := bookSummary{
		ID: b.ID, Format: b.Format, Title: b.Title, Subtitle: b.Subtitle, Series: b.Series, SeriesIndex: b.SeriesIndex,
		Year: b.Year, PageCount: b.PageCount, ReadingDirection: b.ReadingDirection, LibraryID: b.LibraryID,
		Authors: make([]string, len(b.Authors)),
		State:   bookState{Status: b.State.Status, TotalProgression: b.State.TotalProgression, LastOpenedAt: b.State.LastOpenedAt},
	}
	for i, a := range b.Authors {
		s.Authors[i] = a.Name
	}
	if b.Layout == "fixed" {
		s.Layout = "fixed"
	}
	if b.HasCover {
		v := strconv.FormatInt(b.UpdatedAt, 36)
		s.Cover = &coverURL{
			Small:  "/api/books/" + b.ID + "/cover?size=sm&v=" + v,
			Medium: "/api/books/" + b.ID + "/cover?size=md&v=" + v,
		}
	}
	if b.State.Locator != "" {
		s.State.Locator = json.RawMessage(b.State.Locator)
	}
	return s
}

// locatorPosition extracts locations.position and href from a stored Locator.
func locatorPosition(raw string) (pos int, href string, progression float64) {
	if raw == "" {
		return 0, "", 0
	}
	var l struct {
		Href      string `json:"href"`
		Locations struct {
			Position    int     `json:"position"`
			Progression float64 `json:"progression"`
		} `json:"locations"`
	}
	if json.Unmarshal([]byte(raw), &l) != nil {
		return 0, "", 0
	}
	return l.Locations.Position, l.Href, l.Locations.Progression
}

func stripFragment(href string) string {
	h, _, _ := strings.Cut(href, "#")
	return strings.TrimPrefix(h, "/")
}

// contents maps the TOC onto reading positions: where each entry starts, how
// many positions it spans, and whether the reader has passed it.
func contents(b *store.BookWithState) []contentsEntry {
	if (b.Format != "epub" && b.Format != "pdf") || len(b.Spine) == 0 {
		return []contentsEntry{}
	}
	start := map[string]int{} // href -> first position (1-based)
	count := map[string]int{} // href -> positions in the file
	pos := 1
	for _, s := range b.Spine {
		start[stripFragment(s.Href)] = pos
		count[stripFragment(s.Href)] = s.Positions
		pos += s.Positions
	}
	end := pos // one past the last position
	// An entry's first position: its file's start, plus how far into the file its
	// #fragment is (sections within one chapter file each start at their own place).
	startOf := func(e store.TOCEntry) (int, bool) {
		file := stripFragment(e.Href)
		p, ok := start[file]
		if !ok {
			return 0, false
		}
		if n := count[file]; n > 0 && e.Progression > 0 {
			p += min(int(e.Progression*float64(n)), n-1)
		}
		return p, true
	}

	// Some TOCs wrap the whole text in one entry ("Middlemarch" > Book I > chapters).
	// Unwrap an entry that holds several children and most of the book, so the
	// parts become the top level (as in the design's Contents list).
	toc := b.TOC
	for i, e := range toc {
		p, ok := startOf(e)
		if !ok || len(e.Children) < 2 {
			continue
		}
		next := end
		for _, f := range toc[i+1:] {
			if q, ok := startOf(f); ok && q > p {
				next = q
				break
			}
		}
		if float64(next-p) > 0.5*float64(end-1) {
			unwrapped := append(append(append([]store.TOCEntry{}, toc[:i]...), e.Children...), toc[i+1:]...)
			toc = unwrapped
			break
		}
	}

	var flat []contentsEntry
	var walk func([]store.TOCEntry, int)
	walk = func(entries []store.TOCEntry, level int) {
		for _, e := range entries {
			p, ok := startOf(e)
			if !ok {
				continue
			}
			flat = append(flat, contentsEntry{Title: e.Title, Href: e.Href, Level: level, StartPosition: p})
			if level < 1 {
				walk(e.Children, level+1)
			}
		}
	}
	walk(toc, 0)

	// Positions, not progressions: a section's place in its file is measured in
	// bytes, a reader's progression in rendered layout, and the two disagree near
	// boundaries. Sections shorter than a position can share one (a known limit).
	current := 0
	if p, _, _ := locatorPosition(b.State.Locator); p > 0 {
		current = p
	} else if b.State.TotalProgression > 0 {
		current = int(math.Ceil(b.State.TotalProgression * float64(b.PageCount)))
	}
	for i := range flat {
		next := end
		for j := i + 1; j < len(flat); j++ {
			if flat[j].Level <= flat[i].Level && flat[j].StartPosition > flat[i].StartPosition {
				next = flat[j].StartPosition
				break
			}
		}
		flat[i].Pages = max(next-flat[i].StartPosition, 0)
		switch {
		case current == 0 || current < flat[i].StartPosition:
			flat[i].State = "unread"
		case current >= next:
			flat[i].State = "read"
		default:
			flat[i].State = "current"
		}
	}
	return flat
}

func minutesLeft(b *store.BookWithState, wpm float64) int {
	if b.Format != "epub" || b.Layout == "fixed" { // no word count to go on, or pages, not prose
		return 0
	}
	left := float64(b.WordCount) * (1 - b.State.TotalProgression)
	return int(math.Ceil(left / wpm))
}

// chapterProgress returns the current chapter's title and minutes left in it.
func chapterProgress(b *store.BookWithState, wpm float64) (title string, minutes int) {
	_, href, prog := locatorPosition(b.State.Locator)
	if href == "" {
		return "", 0
	}
	for _, s := range b.Spine {
		if b.Layout != "fixed" && stripFragment(s.Href) == stripFragment(href) {
			minutes = int(math.Ceil(float64(s.Words) * (1 - prog) / wpm))
		}
	}
	for _, c := range contents(b) {
		if c.State == "current" {
			if title == "" {
				title = c.Title
			} else {
				title += " · " + c.Title
			}
		}
	}
	return title, minutes
}

// --- handlers --------------------------------------------------------------------

func (a *api) libraries(w http.ResponseWriter, r *http.Request) {
	libs, err := a.Store.Libraries(r.Context(), currentUser(r).ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	type lib struct {
		ID    int64  `json:"id"`
		Name  string `json:"name"`
		Books int    `json:"books"`
	}
	out := make([]lib, len(libs))
	for i, l := range libs {
		out[i] = lib{l.ID, l.Name, l.Books}
	}
	writeJSON(w, http.StatusOK, out)
}

func (a *api) collections(w http.ResponseWriter, r *http.Request) {
	collections, err := a.Store.Collections(r.Context(), currentUser(r).ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, collections)
}

var validStatus = map[string]bool{"": true, "reading": true, "want": true, "finished": true}
var validSort = map[string]bool{"": true, "recent": true, "added": true, "title": true, "author": true, "progress": true}

func (a *api) listBooks(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	opts := store.ListOptions{
		UserID: currentUser(r).ID, Status: q.Get("status"), Collection: q.Get("collection"),
		Query: q.Get("q"), Sort: q.Get("sort"), Cursor: q.Get("cursor"),
	}
	if !validStatus[opts.Status] {
		writeError(w, http.StatusBadRequest, "status must be reading, want or finished")
		return
	}
	if !validSort[opts.Sort] {
		writeError(w, http.StatusBadRequest, "sort must be recent, added, title, author or progress")
		return
	}
	if v := q.Get("library"); v != "" {
		id, err := strconv.ParseInt(v, 10, 64)
		if err != nil {
			writeError(w, http.StatusBadRequest, "library must be an id")
			return
		}
		opts.LibraryID = id
	}
	if v := q.Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 {
			writeError(w, http.StatusBadRequest, "limit must be a positive integer")
			return
		}
		opts.Limit = n
	}
	res, err := a.Store.ListBooks(r.Context(), opts)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	items := make([]bookSummary, len(res.Books))
	for i := range res.Books {
		items[i] = summarize(&res.Books[i])
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": items, "total": res.Total, "nextCursor": res.NextCursor})
}

func (a *api) home(w http.ResponseWriter, r *http.Request) {
	u := currentUser(r)
	ctx := r.Context()
	cr, err := a.Store.ContinueReading(ctx, u.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	shelf, err := a.Store.ListBooks(ctx, store.ListOptions{UserID: u.ID, Sort: "recent", Limit: 24})
	if err != nil {
		a.internal(w, r, err)
		return
	}
	counts, err := a.Store.StatusCounts(ctx, u.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	out := map[string]any{"counts": counts, "total": shelf.Total}
	if cr != nil {
		title, minutes := chapterProgress(cr, a.readingSpeed(r))
		out["continueReading"] = map[string]any{"book": summarize(cr), "chapter": title, "minutesLeftInChapter": minutes}
	} else {
		out["continueReading"] = nil
	}
	items := make([]bookSummary, len(shelf.Books))
	for i := range shelf.Books {
		items[i] = summarize(&shelf.Books[i])
	}
	out["shelf"] = items
	writeJSON(w, http.StatusOK, out)
}

func (a *api) loadBook(w http.ResponseWriter, r *http.Request) (*store.BookWithState, bool) {
	b, err := a.Store.BookForUser(r.Context(), currentUser(r).ID, r.PathValue("id"))
	if err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return nil, false
	}
	return b, true
}

func (a *api) bookPath(r *http.Request, b *store.BookWithState) (path, library string, err error) {
	for _, root := range a.Scanner.Roots() {
		if root.ID == b.LibraryID {
			full := filepath.Join(root.Path, filepath.FromSlash(b.RelPath))
			if !strings.HasPrefix(full, filepath.Clean(root.Path)+string(filepath.Separator)) {
				return "", "", fmt.Errorf("book path escapes library: %s", b.RelPath)
			}
			return full, root.Name, nil
		}
	}
	return "", "", fmt.Errorf("library %d not configured", b.LibraryID)
}

func (a *api) bookDetail(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	_, libName, _ := a.bookPath(r, b)
	highlights, err := a.Store.HighlightCount(r.Context(), currentUser(r).ID, b.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	d := bookDetail{
		bookSummary: summarize(b), Description: b.Description, Language: b.Language, Publisher: b.Publisher,
		Identifiers: b.Identifiers, WordCount: b.WordCount, PrintPageCount: b.PrintPageCount,
		Contents: contents(b), MinutesLeft: minutesLeft(b, a.readingSpeed(r)), Highlights: highlights,
		File:  fileInfo{Name: path.Base(b.RelPath), Size: b.Size, Library: libName},
		Links: map[string]string{"file": "/api/books/" + b.ID + "/file"},
	}
	if d.Identifiers == nil {
		d.Identifiers = []string{}
	}
	switch b.Format {
	case "epub":
		d.Links["manifest"] = "/api/books/" + b.ID + "/pub/manifest.json"
	case "cbz", "pdf":
		d.Links["pages"] = "/api/books/" + b.ID + "/pages"
	}
	writeJSON(w, http.StatusOK, d)
}

func (a *api) setBookState(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	var req struct {
		Status    *string `json:"status"` // reading | want | finished | "" (clear); omit to leave unchanged
		Opened    bool    `json:"opened"` // marks the book as just opened (drives "continue reading")
		UpdatedAt *int64  `json:"updatedAt"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	var status *string
	if req.Status != nil {
		if !validStatus[*req.Status] {
			writeError(w, http.StatusBadRequest, "status must be reading, want, finished or empty")
			return
		}
		if *req.Status != "" {
			status = req.Status
		}
	}
	var updatedAt int64
	if req.UpdatedAt != nil {
		if !validClientTime(w, *req.UpdatedAt) {
			return
		}
		updatedAt = *req.UpdatedAt
	}
	state, err := a.Store.SetSyncedBookState(r.Context(), currentUser(r).ID, b.ID, status, req.Opened, req.Status != nil, updatedAt)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, state)
}

func (a *api) cover(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	size := r.URL.Query().Get("size")
	if size == "" {
		size = "sm"
	}
	if _, ok := library.CoverSizes[size]; !ok {
		writeError(w, http.StatusBadRequest, "size must be sm or md")
		return
	}
	f, err := os.Open(library.CoverPath(a.DataDir, b.ID, size))
	if err != nil {
		writeError(w, http.StatusNotFound, "no cover")
		return
	}
	defer f.Close()
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Cache-Control", "private, max-age=31536000, immutable") // URLs carry ?v=
	w.Header().Set("ETag", `"`+b.Fingerprint+"-"+size+`"`)
	http.ServeContent(w, r, "", time.Unix(b.UpdatedAt, 0), f)
}

// file streams the original book with Range support, so downloads can resume.
func (a *api) file(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	p, _, err := a.bookPath(r, b)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	f, err := os.Open(p)
	if err != nil {
		writeError(w, http.StatusNotFound, "file is not available")
		return
	}
	defer f.Close()
	ct := map[string]string{"epub": "application/epub+zip", "cbz": "application/vnd.comicbook+zip", "pdf": "application/pdf"}[b.Format]
	w.Header().Set("Content-Type", ct)
	w.Header().Set("ETag", `"`+b.Fingerprint+`"`)
	w.Header().Set("Content-Disposition", mime.FormatMediaType("attachment", map[string]string{"filename": path.Base(b.RelPath)}))
	http.ServeContent(w, r, "", time.Unix(0, b.MTime), f)
}

func (a *api) pages(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	if b.Format != "cbz" && b.Format != "pdf" {
		writeError(w, http.StatusBadRequest, "pages are only available for comics and PDFs")
		return
	}
	// A PDF's pages have sizes (in points) but no images: readers draw them.
	type page struct {
		Index  int    `json:"index"`
		Href   string `json:"href,omitempty"`
		Width  int    `json:"width"`
		Height int    `json:"height"`
		Spread bool   `json:"spread"`
		URL    string `json:"url,omitempty"`
	}
	out := make([]page, len(b.Pages))
	for i, p := range b.Pages {
		out[i] = page{Index: i, Width: p.Width, Height: p.Height, Spread: p.Spread}
		if b.Format == "cbz" {
			out[i].Href, out[i].URL = p.Name, fmt.Sprintf("/api/books/%s/pages/%d", b.ID, i)
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"readingDirection": b.ReadingDirection, "pages": out})
}

// pageWidthStep rounds requested widths up so the resize cache stays small.
const pageWidthStep = 160

// page serves one comic page, optionally resized to ?w= (JPEG, cached on disk).
func (a *api) page(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	n, err := strconv.Atoi(r.PathValue("n"))
	if b.Format != "cbz" || err != nil || n < 0 || n >= len(b.Pages) {
		writeError(w, http.StatusNotFound, "no such page")
		return
	}
	pg := b.Pages[n]
	width := 0
	if v := r.URL.Query().Get("w"); v != "" {
		width, err = strconv.Atoi(v)
		if err != nil || width < 1 {
			writeError(w, http.StatusBadRequest, "w must be a positive integer")
			return
		}
		width = min(((width+pageWidthStep-1)/pageWidthStep)*pageWidthStep, 4096)
	}
	etag := fmt.Sprintf(`"%s-%d-%d"`, b.Fingerprint[:12], n, width)
	w.Header().Set("Cache-Control", "private, max-age=86400")
	w.Header().Set("ETag", etag)
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	src, _, err := a.bookPath(r, b)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	modTime := time.Unix(0, b.MTime)

	// Original bytes when no resize is needed (or the size is unknown).
	if width == 0 || pg.Width == 0 || width >= pg.Width {
		rc, _, err := comics.ReadEntry(src, pg.Name)
		if err != nil {
			writeError(w, http.StatusNotFound, "page is not available")
			return
		}
		defer rc.Close()
		data, err := io.ReadAll(io.LimitReader(rc, 128<<20))
		if err != nil {
			a.internal(w, r, err)
			return
		}
		if ct := mime.TypeByExtension(strings.ToLower(path.Ext(pg.Name))); ct != "" {
			w.Header().Set("Content-Type", ct)
		}
		http.ServeContent(w, r, "", modTime, bytes.NewReader(data))
		return
	}

	name := fmt.Sprintf("%s-%d-%d.jpg", b.Fingerprint[:12], n, width)
	if f, err := os.Open(a.PageCache.File(b.ID, name)); err == nil {
		defer f.Close()
		a.PageCache.Touch(b.ID)
		w.Header().Set("Content-Type", "image/jpeg")
		http.ServeContent(w, r, "", modTime, f)
		return
	}
	rc, _, err := comics.ReadEntry(src, pg.Name)
	if err != nil {
		writeError(w, http.StatusNotFound, "page is not available")
		return
	}
	img, _, err := image.Decode(rc)
	rc.Close()
	if err != nil {
		writeError(w, http.StatusUnprocessableEntity, "page image cannot be decoded")
		return
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, library.ResizeTo(img, width), &jpeg.Options{Quality: 85}); err != nil {
		a.internal(w, r, err)
		return
	}
	// Kept for the next reader unless the disk is nearly full (MONTERREY_MIN_FREE).
	if _, low := a.lowOnSpace(a.DataDir, int64(buf.Len())); !low {
		if err := a.PageCache.Put(b.ID, name, buf.Bytes()); err != nil {
			a.log.Warn("page not cached", "book", b.ID, "err", err)
		}
	}
	w.Header().Set("Content-Type", "image/jpeg")
	http.ServeContent(w, r, "", modTime, bytes.NewReader(buf.Bytes()))
}

// publication loads an EPUB the user can access and opens it (cached).
func (a *api) publication(w http.ResponseWriter, r *http.Request) (*store.BookWithState, *pub.Publication, bool) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return nil, nil, false
	}
	if b.Format != "epub" {
		writeError(w, http.StatusBadRequest, "only EPUBs are served as web publications")
		return nil, nil, false
	}
	src, _, err := a.bookPath(r, b)
	if err != nil {
		a.internal(w, r, err)
		return nil, nil, false
	}
	p, err := a.pubs.Get(r.Context(), b.ID+b.Fingerprint, src)
	if err != nil {
		writeError(w, http.StatusUnprocessableEntity, "cannot open publication: "+err.Error())
		return nil, nil, false
	}
	return b, p, true
}

// manifest serves the EPUB as a Readium Web Publication (for the web reader).
func (a *api) manifest(w http.ResponseWriter, r *http.Request) {
	b, p, ok := a.publication(w, r)
	if !ok {
		return
	}
	base := rwpm.RequestBase(r)
	if a.PublicURL != nil {
		base = strings.TrimSuffix(a.PublicURL.String(), "/")
	}
	rwpm.ServeManifest(w, r, p, base+"/api/books/"+url.PathEscape(b.ID)+"/pub/manifest.json")
}

func (a *api) resource(w http.ResponseWriter, r *http.Request) {
	_, p, ok := a.publication(w, r)
	if !ok {
		return
	}
	rwpm.ServeResource(w, r, p, r.PathValue("path"))
}

// search finds text in an EPUB (for the web reader; the apps search on-device
// with Readium). Results are Readium Locators with text context, so readers can
// jump to them and highlight the match.
func (a *api) search(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if len([]rune(q)) < 2 || len(q) > 200 {
		writeError(w, http.StatusBadRequest, "q must be 2–200 characters")
		return
	}
	limit := 100
	if v := r.URL.Query().Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > 500 {
			writeError(w, http.StatusBadRequest, "limit must be between 1 and 500")
			return
		}
		limit = n
	}
	b, p, ok := a.publication(w, r)
	if !ok {
		return
	}
	hits, total := rwpm.Search(r.Context(), p, q, limit)

	// Reading-order index -> first position, to place each hit on a page.
	starts := make([]int, len(b.Spine))
	pos := 1
	for i, s := range b.Spine {
		starts[i] = pos
		pos += s.Positions
	}
	chapters := contents(b)
	type result struct {
		Locator map[string]any `json:"locator"`
		Chapter string         `json:"chapter,omitempty"`
	}
	results := make([]result, 0, len(hits))
	for _, h := range hits {
		position, total := 0, 0.0
		if h.Index < len(b.Spine) && b.PageCount > 0 {
			n := b.Spine[h.Index].Positions
			position = starts[h.Index] + min(int(h.Progression*float64(n)), max(n-1, 0))
			total = (float64(starts[h.Index]-1) + h.Progression*float64(n)) / float64(b.PageCount)
		}
		chapter := ""
		for _, c := range chapters {
			if c.StartPosition <= position {
				chapter = c.Title
			}
		}
		results = append(results, result{Chapter: chapter, Locator: map[string]any{
			"href": h.Href, "type": h.Type,
			"locations": map[string]any{"progression": h.Progression, "position": position, "totalProgression": total},
			"text":      map[string]any{"before": h.Before, "highlight": h.Highlight, "after": h.After},
		}})
	}
	writeJSON(w, http.StatusOK, map[string]any{"query": q, "results": results, "total": total, "truncated": total > len(hits)})
}
