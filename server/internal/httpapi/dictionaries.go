package httpapi

import (
	"errors"
	"net/http"
	"os"
	"path"
	"strings"
	"unicode/utf8"

	"monterrey/server/internal/dictionary"
)

// Dictionaries an admin adds for everyone on the server (backlog B4.6). The
// web asks the server for a word; the app keeps a copy of each file, so Look
// up works offline.

const (
	maxDictionaryBytes = 512 << 20
	maxLookupBytes     = 400
)

func (a *api) listDictionaries(w http.ResponseWriter, r *http.Request) {
	list, err := a.dictionaries.List()
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"dictionaries": list})
}

func (a *api) lookUpWord(w http.ResponseWriter, r *http.Request) {
	term := strings.TrimSpace(r.URL.Query().Get("term"))
	if term == "" || len(term) > maxLookupBytes || !utf8.ValidString(term) {
		writeError(w, http.StatusBadRequest, "choose a word or short phrase to look up")
		return
	}
	results, err := a.dictionaries.Lookup(r.Context(), term)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, map[string]any{"results": results})
}

// dictionaryFile serves an installed dictionary, an SQLite file, for the app
// to keep. Its id is a hash of what was added, so it never changes.
func (a *api) dictionaryFile(w http.ResponseWriter, r *http.Request) {
	file, err := a.dictionaries.File(r.PathValue("id"))
	if errors.Is(err, os.ErrNotExist) {
		writeError(w, http.StatusNotFound, "no such dictionary")
		return
	} else if err != nil {
		a.internal(w, r, err)
		return
	}
	w.Header().Set("Content-Type", "application/vnd.sqlite3")
	w.Header().Set("Cache-Control", "private, max-age=31536000, immutable")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	http.ServeFile(w, r, file)
}

// adminAddDictionary takes a StarDict archive as the request body.
func (a *api) adminAddDictionary(w http.ResponseWriter, r *http.Request) {
	const tooLarge = "dictionaries must be 512 MiB or smaller"
	if r.ContentLength > maxDictionaryBytes {
		writeError(w, http.StatusRequestEntityTooLarge, tooLarge)
		return
	}
	if free, low := a.lowOnSpace(a.DataDir, max(r.ContentLength, 0)); low {
		writeError(w, http.StatusInsufficientStorage, "the server is short of disk space ("+humanBytes(int64(free))+" free)")
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxDictionaryBytes)
	defer r.Body.Close()
	name := path.Base(strings.ReplaceAll(r.URL.Query().Get("filename"), "\\", "/"))
	name, _, _ = strings.Cut(name, ".")
	info, err := a.dictionaries.Add(r.Context(), r.Body, name)
	var over *http.MaxBytesError
	switch {
	case err == nil:
		writeJSON(w, http.StatusCreated, info)
	case errors.As(err, &over):
		writeError(w, http.StatusRequestEntityTooLarge, tooLarge)
	case errors.Is(err, dictionary.ErrTooLarge):
		writeError(w, http.StatusRequestEntityTooLarge, err.Error())
	case errors.Is(err, dictionary.ErrInstalled):
		writeError(w, http.StatusConflict, err.Error())
	case errors.Is(err, dictionary.ErrFormat):
		writeError(w, http.StatusUnprocessableEntity, err.Error())
	default:
		a.internal(w, r, err)
	}
}

func (a *api) adminRemoveDictionary(w http.ResponseWriter, r *http.Request) {
	found, err := a.dictionaries.Remove(r.PathValue("id"))
	switch {
	case err != nil:
		a.internal(w, r, err)
	case !found:
		writeError(w, http.StatusNotFound, "no such dictionary")
	default:
		w.WriteHeader(http.StatusNoContent)
	}
}
