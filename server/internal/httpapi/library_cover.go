package httpapi

import (
	"errors"
	"io"
	"net/http"
	"slices"
	"strconv"
	"time"

	"monterrey/server/internal/library"
	"monterrey/server/internal/store"
)

// A library's own cover, chosen by an admin and shown where a reader picks a library (B14.11).

func libraryCoverURL(l store.Library) *coverURL {
	if l.CoverAt == 0 {
		return nil
	}
	at, v := "/api/libraries/"+strconv.FormatInt(l.ID, 10)+"/cover?size=", "&v="+strconv.FormatInt(l.CoverAt, 36)
	return &coverURL{Small: at + "sm" + v, Medium: at + "md" + v}
}

func (a *api) libraryCover(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	seen := currentUser(r).ID
	if currentUser(r).IsAdmin {
		seen = 0 // Admin lists every library
	}
	libs, err := a.Store.Libraries(r.Context(), seen)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	i := slices.IndexFunc(libs, func(l store.Library) bool { return l.ID == id && l.CoverAt != 0 })
	if i < 0 {
		writeError(w, http.StatusNotFound, "no cover")
		return
	}
	a.serveCover(w, r, library.LibraryCover(id), strconv.FormatInt(libs[i].CoverAt, 36), time.UnixMilli(libs[i].CoverAt))
}

// libraryID is the library named in the path, which must exist.
func (a *api) libraryID(w http.ResponseWriter, r *http.Request) (int64, bool) {
	id, ok := pathID(w, r)
	if !ok {
		return 0, false
	}
	if _, err := a.Store.Library(r.Context(), id); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return 0, false
	}
	return id, true
}

// adminSetLibraryCover makes the picture in the body the library's cover.
func (a *api) adminSetLibraryCover(w http.ResponseWriter, r *http.Request) {
	id, ok := a.libraryID(w, r)
	if !ok {
		return
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxCoverBytes))
	if err != nil {
		writeError(w, http.StatusRequestEntityTooLarge, "a cover must be 20 MB or smaller")
		return
	}
	if err = a.Scanner.SetLibraryCover(id, data); errors.Is(err, library.ErrNoCover) {
		writeError(w, http.StatusUnprocessableEntity, "that isn't a picture a cover can be made from")
		return
	}
	a.libraryCoverChanged(w, r, id, true)
}

func (a *api) adminRemoveLibraryCover(w http.ResponseWriter, r *http.Request) {
	id, ok := a.libraryID(w, r)
	if !ok {
		return
	}
	a.Scanner.RemoveLibraryCover(id)
	a.libraryCoverChanged(w, r, id, false)
}

func (a *api) libraryCoverChanged(w http.ResponseWriter, r *http.Request, id int64, has bool) {
	if err := a.Store.SetLibraryCover(r.Context(), id, has); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	lib, err := a.Store.Library(r.Context(), id)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, lib)
}
