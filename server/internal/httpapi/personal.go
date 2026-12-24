package httpapi

import (
	"encoding/csv"
	"encoding/json"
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

// What each reader keeps for themselves: ratings, reviews and the dates they read a book
// (B10.8), statistics and a goal (B10.9), collections (B10.7), saved filters and shelves
// (B10.3, B10.5). Nobody else sees any of it; an admin sees totals for the server.

func (a *api) diary(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	items, err := a.Store.Diary(r.Context(), currentUser(r).ID, b.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, items)
}

func (a *api) putReview(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	var req struct {
		Rating    int    `json:"rating"` // 1-5, or 0 for none
		Text      string `json:"text"`
		UpdatedAt int64  `json:"updatedAt"`
	}
	if !readJSON(w, r, &req) || !validClientTime(w, req.UpdatedAt) {
		return
	}
	text := strings.TrimSpace(req.Text)
	if req.Rating < 0 || req.Rating > 5 || len(text) > 50000 {
		writeError(w, http.StatusBadRequest, "a rating is 1 to 5, or 0 for none, and a review is at most 50000 bytes")
		return
	}
	value := map[string]any{"deleted": req.Rating == 0 && text == "", "rating": req.Rating, "text": text}
	a.putSyncItem(w, r, b.ID, "review", "", req.UpdatedAt, value)
}

func (a *api) putReadingDates(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	id := r.PathValue("readingId")
	var req struct {
		StartedAt  int64 `json:"startedAt"`
		FinishedAt int64 `json:"finishedAt"`
		StoppedAt  int64 `json:"stoppedAt"`
		Deleted    bool  `json:"deleted"`
		UpdatedAt  int64 `json:"updatedAt"`
	}
	if !readJSON(w, r, &req) || !validClientTime(w, req.UpdatedAt) {
		return
	}
	end := max(req.FinishedAt, req.StoppedAt)
	if !highlightID.MatchString(id) || !req.Deleted && (min(req.StartedAt, req.FinishedAt, req.StoppedAt) < 0 ||
		req.StartedAt == 0 && end == 0 || req.FinishedAt != 0 && req.StoppedAt != 0 || end != 0 && end < req.StartedAt ||
		max(end, req.StartedAt) > time.Now().Add(24*time.Hour).UnixMilli()) {
		writeError(w, http.StatusBadRequest, "a reading needs a start or an end, in that order and not in the future")
		return
	}
	reading := store.Reading{Deleted: req.Deleted}
	if !req.Deleted {
		reading.StartedAt, reading.FinishedAt, reading.StoppedAt = req.StartedAt, req.FinishedAt, req.StoppedAt
	}
	raw, _ := json.Marshal(reading)
	var value map[string]any
	_ = json.Unmarshal(raw, &value)
	a.putSyncItem(w, r, b.ID, "reading", id, req.UpdatedAt, value)
}

func validCollection(name string) bool {
	return name != "" && utf8.RuneCountInString(name) <= 80 && strings.IndexFunc(name, unicode.IsControl) < 0
}

// renameCollection gives a collection another name. Naming it as another one of yours
// puts the two together.
func (a *api) renameCollection(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Name string `json:"name"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	to := strings.TrimSpace(req.Name)
	if !validCollection(to) {
		writeError(w, http.StatusBadRequest, "collection name must be 1 to 80 characters with no control characters")
		return
	}
	a.changeCollection(w, r, to)
}

func (a *api) deleteCollection(w http.ResponseWriter, r *http.Request) { a.changeCollection(w, r, "") }

func (a *api) changeCollection(w http.ResponseWriter, r *http.Request, to string) {
	from := r.PathValue("name")
	if from != to {
		found, err := a.Store.RenameCollection(r.Context(), currentUser(r).ID, from, to)
		if err != nil {
			a.internal(w, r, err)
			return
		}
		if !found {
			writeError(w, http.StatusNotFound, "not found")
			return
		}
	}
	a.collections(w, r)
}

// --- saved filters, shelves, the order of collections, goals ---------------------------

func (a *api) userItems(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	items, err := a.Store.UserItems(r.Context(), currentUser(r).ID, q.Get("kind"), q.Get("id"), q.Get("deleted") == "1")
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, items)
}

var goalYear = regexp.MustCompile(`^[12]\d{3}$`)

func names(list []string, limit int) bool {
	if len(list) > limit {
		return false
	}
	for _, s := range list {
		if s == "" || len(s) > 400 {
			return false
		}
	}
	return true
}

func (a *api) putUserItem(w http.ResponseWriter, r *http.Request) {
	kind, id := r.PathValue("kind"), r.PathValue("id")
	var req struct {
		Value     json.RawMessage `json:"value"`
		Deleted   bool            `json:"deleted"`
		UpdatedAt int64           `json:"updatedAt"`
	}
	if !readJSON(w, r, &req) || !validClientTime(w, req.UpdatedAt) {
		return
	}
	value, msg := any(map[string]bool{"deleted": true}), ""
	if !highlightID.MatchString(id) {
		msg = "a valid id is required"
	} else if req.Deleted {
		switch kind {
		case "filter", "shelves", "collections", "goal", "colors", "reading":
		default:
			msg = "kind must be filter, shelves, collections, goal, colors or reading"
		}
	} else {
		value, msg = readUserItem(kind, id, req.Value)
	}
	if msg != "" {
		writeError(w, http.StatusBadRequest, msg)
		return
	}
	payload, err := json.Marshal(value)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	item, err := a.Store.PutUserItem(r.Context(), currentUser(r).ID, store.UserItem{Kind: kind, ID: id, UpdatedAt: req.UpdatedAt, Value: payload})
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, item)
}

// savedFilter is a listing's filters under a name. Query is what follows ? in a request
// for the listing.
type savedFilter struct {
	Name   string `json:"name"`
	Query  string `json:"query"`
	Series bool   `json:"series"` // it lists series, not books
	Pinned bool   `json:"pinned"` // it has a shelf on the home page
}

type shelfLayout struct {
	Order  []string `json:"order"`
	Hidden []string `json:"hidden"`
}

func readUserItem(kind, id string, raw json.RawMessage) (value any, msg string) {
	bad := func(dst any) bool { return json.Unmarshal(raw, dst) != nil }
	switch kind {
	case "filter":
		var f savedFilter
		if bad(&f) || strings.TrimSpace(f.Name) == "" || utf8.RuneCountInString(f.Name) > 80 || len(f.Query) > 4000 {
			return nil, "a saved filter needs a name of at most 80 characters, and its query"
		}
		q, err := url.ParseQuery(f.Query)
		if err != nil {
			return nil, "a saved filter needs its query"
		}
		var opts store.ListOptions
		if msg := readFilters(q, &opts); msg != "" {
			return nil, msg
		}
		if msg := readDates(q, &opts); msg != "" {
			return nil, msg
		}
		f.Name = strings.TrimSpace(f.Name)
		return f, ""
	case "shelves":
		var s shelfLayout
		if id != "home" || bad(&s) || !names(s.Order, 200) || !names(s.Hidden, 200) {
			return nil, "the home page's shelves are an order and those hidden, as lists of names"
		}
		return s, ""
	case "collections":
		var c struct {
			Order []string `json:"order"`
		}
		if id != "order" || bad(&c) || !names(c.Order, 2000) {
			return nil, "the order of collections is a list of names"
		}
		return c, ""
	case "goal":
		var g struct {
			Books int `json:"books"`
		}
		if !goalYear.MatchString(id) || bad(&g) || g.Books < 1 || g.Books > 10000 {
			return nil, "a goal is a year and a number of books"
		}
		return g, ""
	case "colors": // what the highlight colours are called (B7.3); those left out keep their own names
		var c struct {
			Names map[string]string `json:"names"`
		}
		fine := id == "names" && !bad(&c)
		for color, name := range c.Names {
			fine = fine && highlightColors[color] && name != "" && name == strings.TrimSpace(name) &&
				utf8.RuneCountInString(name) <= 40 && strings.IndexFunc(name, unicode.IsControl) < 0
		}
		if !fine {
			return nil, "the names of highlight colours are at most 40 characters each"
		}
		return c, ""
	case "reading": // a book's own reading settings (B3.6), over the reader's; the id is the book's
		s, msg := decodeSettings(raw, readingVersion)
		if msg == "" && s.ThemeSchedule != nil {
			msg = "a book has no themeSchedule of its own"
		}
		return s, msg
	}
	return nil, "kind must be filter, shelves, collections, goal, colors or reading"
}

// --- statistics -------------------------------------------------------------------------

// putSession records time spent reading. A device sends a session again as it grows.
func (a *api) putSession(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	id := r.PathValue("sessionId")
	var req struct {
		Day     string `json:"day"`
		Seconds int    `json:"seconds"`
		Pages   int    `json:"pages"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	day, err := time.Parse(time.DateOnly, req.Day)
	if err != nil || day.After(time.Now().Add(36*time.Hour)) || !highlightID.MatchString(id) ||
		req.Seconds < 1 || req.Seconds > 24*3600 || req.Pages < 0 || req.Pages > 100000 {
		writeError(w, http.StatusBadRequest, "a session needs its day, such as 2026-12-21, and its seconds and pages")
		return
	}
	if err := a.Store.SaveSession(r.Context(), currentUser(r).ID, store.Session{ID: id, BookID: b.ID, Day: req.Day, Seconds: req.Seconds, Pages: req.Pages}); err != nil {
		a.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// sessions lists time spent reading by day and book, for a client that works out the
// statistics itself.
func (a *api) sessions(w http.ResponseWriter, r *http.Request) {
	rows, err := a.Store.SessionRows(r.Context(), currentUser(r).ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	type row struct {
		BookID  string `json:"bookId"`
		Day     string `json:"day"`
		Seconds int    `json:"seconds"`
		Pages   int    `json:"pages"`
	}
	out := make([]row, len(rows))
	for i, x := range rows {
		out[i] = row{x.BookID, x.Day, x.Seconds, x.Pages}
	}
	writeJSON(w, http.StatusOK, out)
}

func (a *api) stats(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	loc, err := time.LoadLocation(q.Get("zone"))
	if err != nil {
		loc = time.UTC
	}
	now := time.Now().In(loc)
	today, year := now.Format(time.DateOnly), now.Year()
	if v := q.Get("year"); v != "" {
		if year, err = strconv.Atoi(v); err != nil || year < 1000 || year > 2999 {
			writeError(w, http.StatusBadRequest, "year must be a year, such as 2026")
			return
		}
	}
	stats, err := a.Store.Stats(r.Context(), currentUser(r).ID, year, today, loc)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, stats)
}

// history lists what a reader has noted of their books (B11.8), or every book with
// of=all, for matching a history from elsewhere. The pages write and read the file.
func (a *api) history(w http.ResponseWriter, r *http.Request) {
	books, err := a.Store.ReadingHistory(r.Context(), currentUser(r).ID, r.URL.Query().Get("of") == "all")
	if err != nil {
		a.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, books)
}

// csvText keeps a title from being read as a formula by a spreadsheet.
func csvText(s string) string {
	if s != "" && strings.ContainsRune("=+-@\t\r", rune(s[0])) {
		return "'" + s
	}
	return s
}

// exportStats sends a reader's own statistics as CSV: each day's reading by book, or the
// books finished.
func (a *api) exportStats(w http.ResponseWriter, r *http.Request) {
	user, what := currentUser(r).ID, r.URL.Query().Get("of")
	var rows [][]string
	switch what {
	case "", "days":
		what = "days"
		rows = append(rows, []string{"day", "title", "authors", "minutes", "pages"})
		days, err := a.Store.SessionRows(r.Context(), user)
		if err != nil {
			a.internal(w, r, err)
			return
		}
		for _, d := range days {
			rows = append(rows, []string{d.Day, csvText(d.Title), csvText(d.Authors), strconv.FormatFloat(float64(d.Seconds)/60, 'f', 1, 64), strconv.Itoa(d.Pages)})
		}
	case "finished":
		rows = append(rows, []string{"title", "authors", "started", "finished"})
		books, err := a.Store.FinishedBooks(r.Context(), user)
		if err != nil {
			a.internal(w, r, err)
			return
		}
		loc, err := time.LoadLocation(r.URL.Query().Get("zone"))
		if err != nil {
			loc = time.UTC
		}
		day := func(ms int64) string {
			if ms == 0 {
				return ""
			}
			return time.UnixMilli(ms).In(loc).Format(time.DateOnly)
		}
		for _, b := range books {
			rows = append(rows, []string{csvText(b.Title), csvText(strings.Join(b.Authors, "; ")), day(b.StartedAt), day(b.FinishedAt)})
		}
	default:
		writeError(w, http.StatusBadRequest, "of must be days or finished")
		return
	}
	w.Header().Set("Content-Type", "text/csv; charset=utf-8")
	w.Header().Set("Content-Disposition", `attachment; filename="reading-`+what+`.csv"`)
	w.Header().Set("Cache-Control", "private, no-store")
	_ = csv.NewWriter(w).WriteAll(rows)
}

// adminStats are totals for the server; they don't say who read what.
func (a *api) adminStats(w http.ResponseWriter, r *http.Request) {
	s, err := a.Store.ServerStats(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, s)
}
