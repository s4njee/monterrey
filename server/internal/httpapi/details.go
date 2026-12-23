package httpapi

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strconv"

	"monterrey/server/internal/library"
	"monterrey/server/internal/store"
)

// Pages to browse by (B10.5), and what admins change about books: their details and
// covers (B10.4), which copy shows (B10.11), and removing them (B10.12).

// browse lists the names of a role, such as the authors, among the books a listing with
// the same filters would show.
func (a *api) browse(w http.ResponseWriter, r *http.Request) {
	role := r.PathValue("role")
	if role != "language" && !store.ValidTermRole(role) {
		writeError(w, http.StatusNotFound, "not found")
		return
	}
	var opts store.ListOptions
	if !listFilters(w, r, &opts) || !dateFilters(w, r, &opts) {
		return
	}
	limit, offset := 100, 0
	for name, dst := range map[string]*int{"limit": &limit, "offset": &offset} {
		if v := r.URL.Query().Get(name); v != "" {
			n, err := strconv.Atoi(v)
			if err != nil || n < 0 {
				writeError(w, http.StatusBadRequest, name+" must be a whole number")
				return
			}
			*dst = n
		}
	}
	items, total, err := a.Store.Browse(r.Context(), role, opts, r.URL.Query().Get("find"), min(max(limit, 1), 500), offset)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": items, "total": total})
}

const maxEditedBooks = 5000

// adminEditBooks changes the details of one book, a selection or a series. What's set is
// locked against scans until it's unlocked. Files are never changed.
func (a *api) adminEditBooks(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Books  []string                   `json:"books"`
		Series string                     `json:"series"` // all of a series, instead of books
		Set    map[string]json.RawMessage `json:"set"`
		Add    map[string][]string        `json:"add"`
		Unlock []string                   `json:"unlock"`
		// KeepLocked leaves fields that are locked already as they are.
		KeepLocked bool `json:"keepLocked"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if (len(req.Books) == 0) == (req.Series == "") || len(req.Books) > maxEditedBooks {
		writeError(w, http.StatusBadRequest, "name the books to change, or a series")
		return
	}
	if req.Series != "" {
		_, books, err := a.Store.SeriesForUser(r.Context(), currentUser(r).ID, req.Series)
		if err != nil {
			if !notFound(w, err) {
				a.internal(w, r, err)
			}
			return
		}
		for _, b := range books {
			req.Books = append(req.Books, b.ID)
		}
	} else if u := currentUser(r); !u.IsAdmin { // only books they can see
		seen, err := a.Store.BooksForUser(r.Context(), u.ID, req.Books)
		if err != nil {
			a.internal(w, r, err)
			return
		}
		for _, id := range req.Books {
			if seen[id] == nil {
				writeError(w, http.StatusNotFound, "not found")
				return
			}
		}
	}
	unlock := []string{}
	covers := false
	for _, f := range req.Unlock {
		if f == "cover" {
			covers = true
		} else {
			unlock = append(unlock, f)
		}
	}
	err := a.Store.EditBooks(r.Context(), req.Books, store.Edit{Set: req.Set, Add: req.Add, Unlock: unlock, KeepLocked: req.KeepLocked})
	var bad store.ErrBadDetail
	switch {
	case errors.As(err, &bad):
		writeError(w, http.StatusBadRequest, bad.Error())
		return
	case err != nil:
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	if covers {
		for _, id := range req.Books {
			b, err := a.Store.BookForUser(r.Context(), currentUser(r).ID, id)
			if err == nil {
				err = a.resetCover(r, b)
			}
			if err != nil && !errors.Is(err, store.ErrNotFound) {
				a.internal(w, r, err)
				return
			}
		}
	}
	for _, root := range a.Scanner.Roots() {
		if err := a.Store.TidySeries(r.Context(), root.ID); err != nil {
			a.log.Warn("empty series not removed", "library", root.Name, "err", err)
		}
	}
	writeJSON(w, http.StatusOK, map[string]int{"books": len(req.Books)})
}

func (a *api) resetCover(r *http.Request, b *store.BookWithState) error {
	file, _, err := a.bookPath(r, b)
	if err != nil {
		return err
	}
	return a.Scanner.ResetCover(r.Context(), b.Book, file)
}

// adminBookDetails is everything about a book that can be edited, and what's locked. Where
// its file is, and whether it can be replaced or deleted, are for admins.
func (a *api) adminBookDetails(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	locked, err := a.Store.EditedFields(r.Context(), []string{b.ID})
	if err != nil {
		a.internal(w, r, err)
		return
	}
	fields := locked[b.ID]
	if fields == nil {
		fields = []string{}
	}
	out := map[string]any{"details": b.Details(), "locked": fields, "comic": comicFormat(b.Format), "pages": len(b.Pages)}
	if currentUser(r).IsAdmin {
		root, uploads := a.Scanner.UploadRoot()
		out["path"], out["uploaded"] = b.RelPath, uploads && b.LibraryID == root.ID && b.Part == ""
	}
	writeJSON(w, http.StatusOK, out)
}

const maxCoverBytes = 20 << 20

// adminSetCover makes one of a comic's pages its cover (?page=3), a source's cover
// (?source=openlibrary&match=...), or a picture in the request's body.
func (a *api) adminSetCover(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	var err error
	if v := r.URL.Query().Get("page"); v != "" {
		n, bad := strconv.Atoi(v)
		if bad != nil {
			writeError(w, http.StatusBadRequest, "page must be a whole number")
			return
		}
		var file string
		if file, _, err = a.bookPath(r, b); err == nil {
			err = a.Scanner.SetCoverPage(r.Context(), b.Book, file, n)
		}
	} else if match := r.URL.Query().Get("match"); match != "" {
		data, ok := a.sourceCover(w, r, r.URL.Query().Get("source"), match)
		if !ok {
			return
		}
		err = a.Scanner.SetCover(r.Context(), b.Book, data, r.URL.Query().Get("source"))
	} else {
		var data []byte
		if data, err = io.ReadAll(http.MaxBytesReader(w, r.Body, maxCoverBytes)); err != nil {
			writeError(w, http.StatusRequestEntityTooLarge, "a cover must be 20 MB or smaller")
			return
		}
		err = a.Scanner.SetCover(r.Context(), b.Book, data, "picture")
	}
	if errors.Is(err, library.ErrNoCover) {
		writeError(w, http.StatusUnprocessableEntity, "that isn't a page or picture a cover can be made from")
		return
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	a.adminBookDetails(w, r)
}

// adminResetCover gives a book the cover its file has.
func (a *api) adminResetCover(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	if err := a.resetCover(r, b); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	a.adminBookDetails(w, r)
}

// adminEditSeries changes a series' own record.
func (a *api) adminEditSeries(w http.ResponseWriter, r *http.Request) {
	s, books, ok := a.loadSeries(w, r)
	if !ok {
		return
	}
	var req struct {
		Name        *string `json:"name"`
		Description *string `json:"description"`
		Direction   *string `json:"direction"` // ltr, rtl, or "" for what its books say
		Cover       *string `json:"cover"`     // a book of the series, or "" for its first
	}
	if !readJSON(w, r, &req) {
		return
	}
	if req.Name != nil && (*req.Name == "" || len(*req.Name) > 500) || req.Description != nil && len(*req.Description) > 20000 {
		writeError(w, http.StatusBadRequest, "a series needs a name of at most 500 bytes, and its description is at most 20000")
		return
	}
	if req.Direction != nil && *req.Direction != "" && *req.Direction != "ltr" && *req.Direction != "rtl" {
		writeError(w, http.StatusBadRequest, "direction must be ltr, rtl or empty")
		return
	}
	if req.Cover != nil && *req.Cover != "" {
		found := false
		for _, b := range books {
			found = found || b.ID == *req.Cover
		}
		if !found {
			writeError(w, http.StatusBadRequest, "the cover must be one of the series' books")
			return
		}
	}
	if err := a.Store.EditSeries(r.Context(), s.ID, store.SeriesEdit{Name: req.Name, Description: req.Description, Direction: req.Direction, CoverBook: req.Cover}); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	if s, books, ok = a.loadSeries(w, r); ok {
		a.writeSeries(w, s, books)
	}
}

// uploadErrors writes what went wrong with an uploaded book, if anything did.
func (a *api) uploadErrors(w http.ResponseWriter, r *http.Request, err error) bool {
	var tooLarge *http.MaxBytesError
	var unreadable *library.UploadError
	var duplicate *library.DuplicateError
	switch {
	case err == nil:
		return false
	case errors.Is(err, library.ErrUploadsDisabled):
		writeError(w, http.StatusNotFound, err.Error())
	case errors.Is(err, library.ErrNoUpload), errors.Is(err, store.ErrNotFound):
		writeError(w, http.StatusNotFound, err.Error())
	case errors.Is(err, library.ErrUploadName):
		writeError(w, http.StatusBadRequest, err.Error())
	case errors.Is(err, library.ErrUploadSize):
		writeError(w, http.StatusRequestEntityTooLarge, err.Error())
	case errors.Is(err, library.ErrTooManyParts), errors.Is(err, library.ErrUploadPartial):
		writeError(w, http.StatusConflict, err.Error())
	case errors.As(err, &tooLarge):
		writeError(w, http.StatusRequestEntityTooLarge, "files must be 512 MiB or smaller")
	case errors.As(err, &duplicate):
		answer := map[string]string{"error": err.Error()}
		if _, err := a.Store.BookForUser(r.Context(), currentUser(r).ID, duplicate.Book); err == nil || currentUser(r).IsAdmin {
			answer["book"] = duplicate.Book
		}
		writeJSON(w, http.StatusConflict, answer)
	case errors.Is(err, library.ErrUploadDuplicate), errors.Is(err, library.ErrUploadConflict),
		errors.Is(err, library.ErrNotUploaded), errors.Is(err, library.ErrSharedFile):
		writeError(w, http.StatusConflict, err.Error())
	case errors.As(err, &unreadable):
		writeError(w, http.StatusUnprocessableEntity, unreadable.Reason)
	case errors.Is(err, library.ErrUploadFormat):
		writeError(w, http.StatusUnprocessableEntity, library.ErrUploadFormat.Error())
	default:
		a.internal(w, r, err)
	}
	return true
}

// adminDeleteBook deletes an uploaded book for everyone.
func (a *api) adminDeleteBook(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok || a.uploadErrors(w, r, a.Scanner.RemoveUploaded(r.Context(), b.Book)) {
		return
	}
	a.log.Info("book deleted", "book", b.ID, "by", currentUser(r).Username)
	w.WriteHeader(http.StatusNoContent)
}

// adminReplaceFile puts another file in an uploaded book's place.
func (a *api) adminReplaceFile(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok || !a.roomForUpload(w, r) {
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxUploadBytes)
	defer r.Body.Close()
	if a.uploadErrors(w, r, a.Scanner.Replace(r.Context(), b.Book, r.URL.Query().Get("filename"), r.Body)) {
		return
	}
	a.bookDetail(w, r)
}

// adminHideBooks keeps books out of every list, or shows them again.
func (a *api) adminHideBooks(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Books  []string `json:"books"`
		Hidden bool     `json:"hidden"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if len(req.Books) == 0 || len(req.Books) > maxEditedBooks {
		writeError(w, http.StatusBadRequest, "name the books to hide or show")
		return
	}
	if err := a.Store.SetHidden(r.Context(), req.Books, req.Hidden); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (a *api) adminHiddenBooks(w http.ResponseWriter, r *http.Request) {
	books, err := a.Store.HiddenBooks(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, books)
}

// adminDuplicates lists books that are likely the same.
func (a *api) adminDuplicates(w http.ResponseWriter, r *http.Request) {
	groups, err := a.Store.Duplicates(r.Context(), r.URL.Query().Get("settled") == "1")
	if err != nil {
		a.internal(w, r, err)
		return
	}
	total := len(groups)
	writeJSON(w, http.StatusOK, map[string]any{"groups": groups[:min(total, 200)], "total": total})
}

// adminChooseCopy settles which of several copies shows, or that all of them do.
func (a *api) adminChooseCopy(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Books []string `json:"books"`
		Shown string   `json:"shown"` // the one listed, or "" for all
	}
	if !readJSON(w, r, &req) {
		return
	}
	found := req.Shown == ""
	for _, id := range req.Books {
		found = found || id == req.Shown
	}
	if len(req.Books) < 2 || len(req.Books) > 1000 || !found {
		writeError(w, http.StatusBadRequest, "name the copies, and which of them to show")
		return
	}
	if err := a.Store.ChooseCopy(r.Context(), req.Shown, req.Books); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
