package httpapi

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"monterrey/server/internal/store"
)

const syncPageSize = 100

func (a *api) syncChanges(w http.ResponseWriter, r *http.Request) {
	var since int64
	if raw := r.URL.Query().Get("since"); raw != "" {
		var err error
		since, err = strconv.ParseInt(raw, 10, 64)
		if err != nil || since < 0 {
			writeError(w, http.StatusBadRequest, "since must be a nonnegative sync cursor")
			return
		}
	}
	marks, words := r.URL.Query().Get("marks") == "1", r.URL.Query().Get("words") == "1"
	diary := r.URL.Query().Get("diary") == "1"
	items, err := a.Store.SyncChanges(r.Context(), currentUser(r).ID, since, syncPageSize+1, marks, words, diary)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	more := len(items) > syncPageSize
	if more {
		items = items[:syncPageSize]
	}
	if len(items) > 0 {
		since = items[len(items)-1].Seq
	} else if since > 0 {
		// A cursor ahead of the feed comes from before a backup was put back by hand, or
		// from another server at this address. The lower one says to start again.
		latest, err := a.Store.LatestSeq(r.Context())
		if err != nil {
			a.internal(w, r, err)
			return
		}
		since = min(since, latest)
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, map[string]any{"changes": items, "nextCursor": since, "hasMore": more, "history": a.Store.History})
}

func validClientTime(w http.ResponseWriter, timestamp int64) bool {
	if timestamp <= 0 || timestamp > time.Now().Add(5*time.Minute).UnixMilli() {
		writeError(w, http.StatusBadRequest, "updatedAt must be a Unix millisecond timestamp within five minutes of the server clock or earlier")
		return false
	}
	return true
}

func validLocator(raw json.RawMessage, selection bool) bool {
	if len(raw) == 0 || len(raw) > 64<<10 {
		return false
	}
	var locator struct {
		Href string `json:"href"`
		Type string `json:"type"`
		Text struct {
			Highlight string `json:"highlight"`
		} `json:"text"`
		Locations struct {
			Position    *int     `json:"position"`
			Progression *float64 `json:"progression"`
			Total       *float64 `json:"totalProgression"`
		} `json:"locations"`
	}
	if json.Unmarshal(raw, &locator) != nil || locator.Href == "" || locator.Type == "" {
		return false
	}
	if strings.IndexFunc(locator.Href, unicode.IsControl) >= 0 {
		return false
	}
	// A comic locator uses the literal ZIP entry name. It is compared to the
	// archive index, so percent signs and colons do not carry URI semantics.
	if !strings.HasPrefix(locator.Type, "image/") || selection {
		link, err := url.Parse(locator.Href)
		if err != nil || link.IsAbs() || link.Host != "" || strings.HasPrefix(locator.Href, "//") {
			return false
		}
	}
	fraction := func(value *float64) bool { return value == nil || (*value >= 0 && *value <= 1) }
	return (!selection || strings.TrimSpace(locator.Text.Highlight) != "") &&
		(locator.Locations.Position == nil || *locator.Locations.Position >= 0) &&
		fraction(locator.Locations.Progression) && fraction(locator.Locations.Total)
}

func (a *api) getProgress(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	progress, err := a.Store.Progress(r.Context(), currentUser(r).ID, b.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, progress)
}

func (a *api) setProgress(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	var req struct {
		Locator          json.RawMessage `json:"locator"`
		TotalProgression *float64        `json:"totalProgression"`
		DeviceID         *int64          `json:"deviceId"`
		UpdatedAt        int64           `json:"updatedAt"`
	}
	if !readJSON(w, r, &req) || !validClientTime(w, req.UpdatedAt) {
		return
	}
	if !validLocator(req.Locator, false) || req.TotalProgression == nil || *req.TotalProgression < 0 || *req.TotalProgression > 1 {
		writeError(w, http.StatusBadRequest, "a valid Locator and totalProgression between 0 and 1 are required")
		return
	}
	token := currentToken(r)
	if req.DeviceID != nil && *req.DeviceID != token.ID {
		writeError(w, http.StatusBadRequest, "deviceId does not match this session")
		return
	}
	name := token.Name
	if name == "" {
		name = token.Platform
	}
	state, err := a.Store.UpdateProgress(r.Context(), token.UserID, b.ID, store.Progress{
		Locator: req.Locator, TotalProgression: *req.TotalProgression, ProgressUpdated: req.UpdatedAt,
		DeviceID: token.ID, DeviceName: name,
	})
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, state.Progress)
}

func (a *api) highlights(w http.ResponseWriter, r *http.Request) {
	a.bookItems(w, r, "highlight")
}

// marks lists a book's bookmarks and page notes for the web reader (B4.2).
func (a *api) marks(w http.ResponseWriter, r *http.Request) {
	a.bookItems(w, r, "mark")
}

// bookNotes is a book with what's been marked in it, and what a client needs to put the
// notes in order under its chapters.
type bookNotes struct {
	ID         string           `json:"id"`
	Title      string           `json:"title"`
	Authors    []string         `json:"authors"`
	Format     string           `json:"format"`
	PageCount  int              `json:"pageCount"`
	PageLabels []string         `json:"pageLabels,omitempty"`
	Contents   []contentsEntry  `json:"contents"`
	Highlights []store.SyncItem `json:"highlights"`
	Marks      []store.SyncItem `json:"marks"`
}

// allNotes lists the highlights and page notes from every book (B7.1).
func (a *api) allNotes(w http.ResponseWriter, r *http.Request) {
	user := currentUser(r).ID
	items, err := a.Store.Notes(r.Context(), user)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	books, last := []bookNotes{}, ""
	for _, item := range items {
		if item.BookID != last {
			last = item.BookID
			b, err := a.Store.BookForUser(r.Context(), user, item.BookID)
			if errors.Is(err, store.ErrNotFound) { // removed since the list was read
				continue
			}
			if err != nil {
				a.internal(w, r, err)
				return
			}
			summary := summarize(b)
			book := bookNotes{ID: b.ID, Title: summary.Title, Authors: summary.Authors, Format: b.Format, PageCount: summary.PageCount,
				Contents: contents(b), Highlights: []store.SyncItem{}, Marks: []store.SyncItem{}}
			if b.Format == "pdf" {
				book.PageLabels = pdfPageLabels(b.Pages)
			}
			books = append(books, book)
		}
		if len(books) == 0 || books[len(books)-1].ID != item.BookID {
			continue
		}
		book := &books[len(books)-1]
		if item.Kind == "mark" {
			book.Marks = append(book.Marks, item)
		} else {
			book.Highlights = append(book.Highlights, item)
		}
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, map[string]any{"books": books})
}

func (a *api) bookItems(w http.ResponseWriter, r *http.Request, kind string) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	items, err := a.Store.BookItems(r.Context(), currentUser(r).ID, b.ID, kind)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, items)
}

var highlightColors = map[string]bool{"paper": true, "rose": true, "sage": true, "lavender": true}

var highlightID = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,80}$`)

func (a *api) putHighlight(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	id := r.PathValue("highlightId")
	// A PDF highlight (B6.5) has its page as the position and its lines' boxes in locations.rects.
	if (b.Format != "epub" && b.Format != "pdf") || !highlightID.MatchString(id) {
		writeError(w, http.StatusBadRequest, "a valid highlight id in an EPUB or PDF is required")
		return
	}
	var req struct {
		Locator   json.RawMessage `json:"locator"`
		Color     string          `json:"color"`
		Style     *string         `json:"style"`
		Note      string          `json:"note"`
		Tags      *[]string       `json:"tags"`
		Deleted   bool            `json:"deleted"`
		UpdatedAt int64           `json:"updatedAt"`
	}
	if !readJSON(w, r, &req) || !validClientTime(w, req.UpdatedAt) {
		return
	}
	value := map[string]any{"deleted": req.Deleted}
	var keep []string
	if !req.Deleted {
		if req.Color == "" {
			req.Color = "paper"
		}
		if !highlightColors[req.Color] {
			writeError(w, http.StatusBadRequest, "unknown highlight color")
			return
		}
		if !validLocator(req.Locator, true) || len(req.Note) > 16000 {
			writeError(w, http.StatusBadRequest, "a highlight needs a Locator with selected text and a note of at most 16000 bytes")
			return
		}
		value["locator"], value["color"], value["note"] = req.Locator, req.Color, req.Note
		switch {
		case req.Style == nil:
			keep = append(keep, "style")
		case *req.Style == "underline":
			value["style"] = *req.Style
		case *req.Style != "highlight":
			writeError(w, http.StatusBadRequest, "style must be highlight or underline")
			return
		}
		if keep, ok = putTags(w, value, req.Tags, keep); !ok {
			return
		}
	}
	a.putSyncItem(w, r, b.ID, "highlight", id, req.UpdatedAt, value, keep...)
}

// putTags gives a highlight or a page note its tags (B7.3). A client from before them sends
// none at all, and the note keeps those it has.
func putTags(w http.ResponseWriter, value map[string]any, tags *[]string, keep []string) ([]string, bool) {
	if tags == nil {
		return append(keep, "tags"), true
	}
	seen := map[string]bool{}
	for _, tag := range *tags {
		if n := utf8.RuneCountInString(tag); n == 0 || n > 40 || tag != strings.TrimSpace(tag) || strings.Contains(tag, ",") ||
			strings.IndexFunc(tag, unicode.IsControl) >= 0 || seen[strings.ToLower(tag)] {
			writeError(w, http.StatusBadRequest, "a tag is 1 to 40 characters without commas, and is given once")
			return keep, false
		}
		seen[strings.ToLower(tag)] = true
	}
	if len(seen) > 20 {
		writeError(w, http.StatusBadRequest, "a note has at most 20 tags")
		return keep, false
	}
	if len(seen) > 0 {
		value["tags"] = *tags
	}
	return keep, true
}

// putMark saves a bookmark or a page note (PR-8). Unlike highlights, they work
// in every format: a PDF page or a comic page is a place too.
func (a *api) putMark(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	id := r.PathValue("markId")
	if !highlightID.MatchString(id) {
		writeError(w, http.StatusBadRequest, "a valid mark id is required")
		return
	}
	var req struct {
		Kind      string          `json:"kind"`
		Locator   json.RawMessage `json:"locator"`
		Note      string          `json:"note"`
		Tags      *[]string       `json:"tags"`
		CreatedAt int64           `json:"createdAt"`
		Deleted   bool            `json:"deleted"`
		UpdatedAt int64           `json:"updatedAt"`
	}
	if !readJSON(w, r, &req) || !validClientTime(w, req.UpdatedAt) {
		return
	}
	if req.Kind != "bookmark" && req.Kind != "pageNote" {
		writeError(w, http.StatusBadRequest, "kind must be bookmark or pageNote")
		return
	}
	value := map[string]any{"kind": req.Kind, "deleted": req.Deleted}
	var keep []string
	if !req.Deleted {
		note := strings.TrimSpace(req.Note)
		if !validLocator(req.Locator, false) || len(req.Note) > 16000 ||
			(req.Kind == "pageNote" && note == "") || req.CreatedAt < 0 {
			writeError(w, http.StatusBadRequest, "a mark needs a Locator, and a page note its text of at most 16000 bytes")
			return
		}
		value["locator"], value["note"], value["createdAt"] = req.Locator, note, req.CreatedAt
		if req.Kind == "pageNote" {
			if keep, ok = putTags(w, value, req.Tags, keep); !ok {
				return
			}
		}
	}
	a.putSyncItem(w, r, b.ID, "mark", id, req.UpdatedAt, value, keep...)
}

func (a *api) setCollection(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	var req struct {
		Name      string `json:"name"`
		Deleted   bool   `json:"deleted"`
		UpdatedAt int64  `json:"updatedAt"`
	}
	if !readJSON(w, r, &req) || !validClientTime(w, req.UpdatedAt) {
		return
	}
	name := strings.TrimSpace(req.Name)
	if name == "" || len([]rune(name)) > 80 || strings.IndexFunc(name, unicode.IsControl) >= 0 {
		writeError(w, http.StatusBadRequest, "collection name must be 1 to 80 characters with no control characters")
		return
	}
	value := map[string]any{"deleted": req.Deleted}
	if !req.Deleted {
		value["book"] = summarize(b)
	}
	a.putSyncItem(w, r, b.ID, "collection", name, req.UpdatedAt, value)
}

func (a *api) putSyncItem(w http.ResponseWriter, r *http.Request, bookID, kind, id string, updatedAt int64, value map[string]any, keep ...string) {
	payload, err := json.Marshal(value)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	item, err := a.Store.PutSyncItem(r.Context(), currentUser(r).ID, store.SyncItem{
		BookID: bookID, Kind: kind, ID: id, UpdatedAt: updatedAt, Value: payload,
	}, keep...)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, item)
}
