package httpapi

import (
	"encoding/xml"
	"io"
	"net/http"
	"path"
	"slices"
	"strings"
	"unicode/utf8"

	"monterrey/server/internal/store"
)

// Reading lists (B10.6): books and issues of any series, in an order of your own.

type listSummary struct {
	ID          string    `json:"id"`
	Name        string    `json:"name"`
	Description string    `json:"description,omitempty"`
	Owner       string    `json:"owner"`
	Mine        bool      `json:"mine"`
	Shared      bool      `json:"shared"`
	Entries     int       `json:"entries"`
	Books       int       `json:"books"` // entries that are in the library
	Finished    int       `json:"finished"`
	UpdatedAt   int64     `json:"updatedAt"`
	Cover       *coverURL `json:"cover"`
}

// privateEntry stands in for a book its reader keeps private, while that's locked.
const privateEntry = "A private book"

type listEntry struct {
	store.ListEntry
	Book *bookSummary `json:"book"` // null when it isn't in the library
}

type listDetail struct {
	listSummary
	Continue *bookSummary `json:"continue"`
	Items    []listEntry  `json:"items"`
}

func (a *api) describeList(r *http.Request, l *store.ReadingList) (listDetail, error) {
	user := currentUser(r)
	d := listDetail{listSummary: listSummary{ID: l.ID, Name: l.Name, Description: l.Description, Owner: l.Owner, Mine: l.UserID == user.ID,
		Shared: l.Shared, Entries: len(l.Entries), UpdatedAt: l.UpdatedAt}, Items: []listEntry{}}
	ids := make([]string, len(l.Entries))
	for i, e := range l.Entries {
		ids[i] = e.BookID
	}
	books, err := a.Store.BooksForUser(r.Context(), user.ID, ids)
	if err != nil {
		return d, err
	}
	hidden, err := a.Store.LockedAway(r.Context(), ids)
	if err != nil {
		return d, err
	}
	var found []store.BookWithState
	for _, e := range l.Entries {
		if hidden[e.BookID] {
			e = store.ListEntry{BookID: e.BookID, Series: privateEntry}
		}
		entry := listEntry{ListEntry: e}
		if b := books[e.BookID]; b != nil {
			s := summarize(b)
			entry.Book = &s
			found = append(found, *b)
			d.Books++
			if b.State.Status == "finished" {
				d.Finished++
			}
			if d.Cover == nil {
				d.Cover = s.Cover
			}
		} else if e.BookID != "" && e.Series == "" {
			entry.Series = "A book that isn't available to you"
		}
		d.Items = append(d.Items, entry)
	}
	if i := store.ContinueSeries(found); i >= 0 {
		s := summarize(&found[i])
		d.Continue = &s
	}
	return d, nil
}

func (a *api) readingLists(w http.ResponseWriter, r *http.Request) {
	lists, err := a.Store.ReadingLists(r.Context(), currentUser(r).ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	out := []listSummary{}
	for i := range lists {
		d, err := a.describeList(r, &lists[i])
		if err != nil {
			a.internal(w, r, err)
			return
		}
		out = append(out, d.listSummary)
	}
	writeJSON(w, http.StatusOK, out)
}

func (a *api) loadList(w http.ResponseWriter, r *http.Request) (*store.ReadingList, bool) {
	l, err := a.Store.ReadingList(r.Context(), currentUser(r).ID, r.PathValue("id"))
	if err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return nil, false
	}
	return l, true
}

func (a *api) writeList(w http.ResponseWriter, r *http.Request, status int, id string) {
	l, err := a.Store.ReadingList(r.Context(), currentUser(r).ID, id)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	d, err := a.describeList(r, l)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, status, d)
}

func (a *api) readingList(w http.ResponseWriter, r *http.Request) {
	if l, ok := a.loadList(w, r); ok {
		a.writeList(w, r, http.StatusOK, l.ID)
	}
}

type listRequest struct {
	Name        *string            `json:"name"`
	Description *string            `json:"description"`
	Shared      *bool              `json:"shared"`
	Entries     *[]store.ListEntry `json:"entries"`
}

// apply changes l as the request asks, and returns what's wrong with it, or "".
func (a *api) applyList(r *http.Request, l *store.ReadingList, req listRequest) string {
	if req.Name != nil {
		l.Name = strings.TrimSpace(*req.Name)
	}
	if req.Description != nil {
		l.Description = strings.TrimSpace(*req.Description)
	}
	if l.Name == "" || utf8.RuneCountInString(l.Name) > 200 || len(l.Description) > 5000 {
		return "a reading list needs a name of at most 200 characters"
	}
	if req.Shared != nil && *req.Shared != l.Shared {
		if *req.Shared && !currentUser(r).IsAdmin {
			return "only an admin can share a reading list"
		}
		l.Shared = *req.Shared
	}
	before := l.Entries
	l.Entries = nil
	if req.Entries != nil {
		if len(*req.Entries) > store.MaxListEntries {
			return "a reading list holds at most 5000 books"
		}
		l.Entries = *req.Entries
		if l.Entries == nil {
			l.Entries = []store.ListEntry{}
		}
		for i, e := range l.Entries {
			if e.BookID == "" && e.Series == "" || len(e.Series) > 500 || len(e.Number)+len(e.Volume)+len(e.Year) > 100 {
				return "each entry needs its book, or the series and number it's looked for by"
			}
			if e.BookID == "" {
				continue
			}
			if e.Series == privateEntry { // sent back as it was shown
				if at := slices.IndexFunc(before, func(b store.ListEntry) bool { return b.BookID == e.BookID }); at >= 0 {
					l.Entries[i] = before[at]
					continue
				}
			}
			if _, err := a.Store.BookForUser(r.Context(), currentUser(r).ID, e.BookID); err != nil && e.Series == "" {
				l.Entries[i].Series = "A book that isn't available to you"
			}
		}
	}
	return ""
}

func (a *api) createReadingList(w http.ResponseWriter, r *http.Request) {
	var req listRequest
	if !readJSON(w, r, &req) {
		return
	}
	l := &store.ReadingList{UserID: currentUser(r).ID}
	if msg := a.applyList(r, l, req); msg != "" {
		writeError(w, http.StatusBadRequest, msg)
		return
	}
	if err := a.Store.SaveReadingList(r.Context(), l); err != nil {
		a.internal(w, r, err)
		return
	}
	a.writeList(w, r, http.StatusCreated, l.ID)
}

func (a *api) updateReadingList(w http.ResponseWriter, r *http.Request) {
	l, ok := a.loadList(w, r)
	if !ok {
		return
	}
	var req listRequest
	if !readJSON(w, r, &req) {
		return
	}
	if l.UserID != currentUser(r).ID {
		writeError(w, http.StatusForbidden, "this list belongs to "+l.Owner)
		return
	}
	if msg := a.applyList(r, l, req); msg != "" {
		writeError(w, http.StatusBadRequest, msg)
		return
	}
	if err := a.Store.SaveReadingList(r.Context(), l); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	a.writeList(w, r, http.StatusOK, l.ID)
}

func (a *api) deleteReadingList(w http.ResponseWriter, r *http.Request) {
	if err := a.Store.DeleteReadingList(r.Context(), currentUser(r).ID, r.PathValue("id")); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

const maxCBLBytes = 10 << 20

// cbl is a ComicRack reading list.
type cbl struct {
	XMLName xml.Name `xml:"ReadingList"`
	Name    string   `xml:"Name"`
	Books   []struct {
		Series string `xml:"Series,attr"`
		Number string `xml:"Number,attr"`
		Volume string `xml:"Volume,attr"`
		Year   string `xml:"Year,attr"`
	} `xml:"Books>Book"`
}

// importReadingList makes a list of a CBL file. What isn't in the library stays in it by
// name, and is looked for again after each scan.
func (a *api) importReadingList(w http.ResponseWriter, r *http.Request) {
	var file cbl
	if err := xml.NewDecoder(io.LimitReader(r.Body, maxCBLBytes)).Decode(&file); err != nil || len(file.Books) == 0 {
		writeError(w, http.StatusUnprocessableEntity, "this isn't a CBL reading list, or it has no books")
		return
	}
	if len(file.Books) > store.MaxListEntries {
		writeError(w, http.StatusUnprocessableEntity, "a reading list holds at most 5000 books")
		return
	}
	name := strings.TrimSpace(file.Name)
	if name == "" {
		name = strings.TrimSpace(strings.TrimSuffix(path.Base(r.URL.Query().Get("filename")), ".cbl"))
	}
	if name == "" || name == "." {
		name = "Imported list"
	}
	if runes := []rune(name); len(runes) > 200 {
		name = string(runes[:200])
	}
	l := &store.ReadingList{UserID: currentUser(r).ID, Name: name, Entries: []store.ListEntry{}}
	cut := func(s string, n int) string {
		return strings.ToValidUTF8(strings.TrimSpace(s)[:min(len(strings.TrimSpace(s)), n)], "")
	}
	for _, b := range file.Books {
		if e := (store.ListEntry{Series: cut(b.Series, 500), Number: cut(b.Number, 30), Volume: cut(b.Volume, 30), Year: cut(b.Year, 30)}); e.Series != "" {
			l.Entries = append(l.Entries, e)
		}
	}
	err := a.Store.MatchEntries(r.Context(), l.UserID, l.Entries)
	if err == nil {
		err = a.Store.SaveReadingList(r.Context(), l)
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	a.writeList(w, r, http.StatusCreated, l.ID)
}
