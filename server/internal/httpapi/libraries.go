package httpapi

import (
	"errors"
	"fmt"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"unicode/utf8"

	"monterrey/server/internal/config"
	"monterrey/server/internal/library"
	"monterrey/server/internal/store"
)

// Libraries set up in the browser (backlog-server.md SRV-2) and their kinds (SRV-8).

// maxFolders caps a folder listing, so a folder of thousands of folders stays quick.
const maxFolders = 1000

type folderEntry struct {
	Name    string `json:"name"`
	Path    string `json:"path"`
	Books   int    `json:"books"`   // book files directly inside
	Folders int    `json:"folders"` // folders directly inside
	// Library names the library this folder is in or holds, which stops it being added.
	Library string `json:"library,omitempty"`
}

// libraryRoot is the resolved folder libraries are picked from, or an error to show.
func (a *api) libraryRoot(w http.ResponseWriter) (string, bool) {
	if a.LibraryRoot == "" {
		writeError(w, http.StatusNotFound, "adding libraries in the browser is turned off")
		return "", false
	}
	real, err := filepath.EvalSymlinks(a.LibraryRoot)
	if err == nil {
		var fi os.FileInfo
		if fi, err = os.Stat(real); err == nil && !fi.IsDir() {
			err = errors.New("not a folder")
		}
	}
	if err != nil {
		writeError(w, http.StatusConflict, fmt.Sprintf(
			"The server can't read its books folder, %s. Mount your books there (or set MONTERREY_LIBRARY_ROOT) and restart it.", a.LibraryRoot))
		return "", false
	}
	return real, true
}

// inRoot checks that path is a folder inside the library root (after following links)
// and returns it cleaned and resolved.
func inRoot(root, path string) (clean, real string, err error) {
	if !filepath.IsAbs(path) {
		return "", "", errors.New("the folder must be an absolute path")
	}
	clean = filepath.Clean(path)
	real, err = filepath.EvalSymlinks(clean)
	if err != nil {
		return "", "", errors.New("the server can't find that folder")
	}
	if !config.ContainsDir(root, real) {
		return "", "", errors.New("the folder must be inside the books folder")
	}
	fi, err := os.Stat(real)
	if err != nil || !fi.IsDir() {
		return "", "", errors.New("that isn't a folder")
	}
	return clean, real, nil
}

// libraryUsing names the library whose folders hold dir or sit inside it.
func (a *api) libraryUsing(dir string) string {
	if a.Scanner == nil {
		return ""
	}
	for _, r := range a.Scanner.Roots() {
		for _, d := range r.Dirs() {
			if real, err := filepath.EvalSymlinks(d); err == nil {
				d = real
			}
			if config.ContainsDir(d, dir) || config.ContainsDir(dir, d) {
				return r.Name
			}
		}
	}
	return ""
}

// adminFolders lists the folders in one folder of the library root, for picking a
// library's folder. Without ?path it lists the root.
func (a *api) adminFolders(w http.ResponseWriter, r *http.Request) {
	root, ok := a.libraryRoot(w)
	if !ok {
		return
	}
	path := r.URL.Query().Get("path")
	if path == "" {
		path = a.LibraryRoot
	}
	clean, real, err := inRoot(root, path)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	entries, err := os.ReadDir(real)
	if err != nil {
		writeError(w, http.StatusConflict, "the server can't read that folder")
		return
	}
	out := struct {
		Root    string        `json:"root"`
		Path    string        `json:"path"`
		Parent  string        `json:"parent,omitempty"`
		Books   int           `json:"books"`
		Library string        `json:"library,omitempty"`
		Folders []folderEntry `json:"folders"`
		More    bool          `json:"more,omitempty"` // more folders than listed
	}{Root: a.LibraryRoot, Path: clean, Library: a.libraryUsing(real), Folders: []folderEntry{}}
	if clean != filepath.Clean(a.LibraryRoot) {
		out.Parent = filepath.Dir(clean)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), ".") {
			continue
		}
		if !e.IsDir() && e.Type()&fs.ModeSymlink == 0 {
			if library.IsBookFile(e.Name()) {
				out.Books++
			}
			continue
		}
		sub := filepath.Join(real, e.Name())
		fi, err := os.Stat(sub) // follows a link
		if err != nil || !fi.IsDir() {
			continue
		}
		if len(out.Folders) == maxFolders {
			out.More = true
			continue
		}
		f := folderEntry{Name: e.Name(), Path: filepath.Join(clean, e.Name())}
		if subReal, err := filepath.EvalSymlinks(sub); err == nil && config.ContainsDir(root, subReal) {
			f.Library = a.libraryUsing(subReal)
		} else {
			continue // a link out of the books folder
		}
		if inside, err := os.ReadDir(sub); err == nil {
			for _, ie := range inside {
				switch {
				case strings.HasPrefix(ie.Name(), "."):
				case ie.IsDir():
					f.Folders++
				case library.IsBookFile(ie.Name()):
					f.Books++
				}
			}
		}
		out.Folders = append(out.Folders, f)
	}
	slices.SortFunc(out.Folders, func(x, y folderEntry) int { return strings.Compare(strings.ToLower(x.Name), strings.ToLower(y.Name)) })
	writeJSON(w, http.StatusOK, out)
}

func libraryName(name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" || utf8.RuneCountInString(name) > 64 || strings.ContainsAny(name, ",=;") {
		return "", errors.New("a library name must be 1 to 64 characters, without , = or ;")
	}
	return name, nil
}

func (a *api) adminCreateLibrary(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Name string `json:"name"`
		Path string `json:"path"`
		Kind string `json:"kind"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	name, err := libraryName(req.Name)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if req.Kind == "" {
		req.Kind = store.KindBooks
	}
	if !store.ValidKind(req.Kind) {
		writeError(w, http.StatusBadRequest, "kind must be books, comics or manga")
		return
	}
	root, ok := a.libraryRoot(w)
	if !ok {
		return
	}
	clean, real, err := inRoot(root, req.Path)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if other := a.libraryUsing(real); other != "" {
		writeError(w, http.StatusConflict, fmt.Sprintf("that folder is in the %s library, or holds it", other))
		return
	}
	for _, dir := range []string{a.DataDir, a.UploadsDir} {
		if dir == "" {
			continue
		}
		if d, err := filepath.EvalSymlinks(dir); err == nil {
			dir = d
		}
		if config.ContainsDir(dir, real) || config.ContainsDir(real, dir) {
			writeError(w, http.StatusConflict, "that folder holds the server's own data or uploads")
			return
		}
	}
	lib, err := a.Store.CreateLibrary(r.Context(), name, clean, req.Kind)
	if errors.Is(err, store.ErrConflict) {
		writeError(w, http.StatusConflict, "a library already has that name")
		return
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	a.Scanner.Add(library.Root{ID: lib.ID, Name: lib.Name, Path: clean})
	a.log.Info("library added", "library", lib.Name, "path", clean, "kind", lib.Kind)
	writeJSON(w, http.StatusCreated, lib)
}

func (a *api) adminUpdateLibrary(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	var req struct {
		Name *string `json:"name"`
		Kind *string `json:"kind"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	lib, err := a.Store.Library(r.Context(), id)
	if err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	if req.Kind != nil && !store.ValidKind(*req.Kind) {
		writeError(w, http.StatusBadRequest, "kind must be books, comics or manga")
		return
	}
	if req.Name != nil {
		name, err := libraryName(*req.Name)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		if name == lib.Name {
			req.Name = nil
		} else if lib.Source == store.SourceEnv {
			writeError(w, http.StatusConflict, "this library's name is set in MONTERREY_LIBRARIES")
			return
		} else {
			req.Name = &name
		}
	}
	err = a.Store.UpdateLibrary(r.Context(), id, req.Name, req.Kind)
	if errors.Is(err, store.ErrConflict) {
		writeError(w, http.StatusConflict, "a library already has that name")
		return
	}
	if err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	if req.Name != nil {
		a.Scanner.Rename(id, *req.Name)
	}
	lib, err = a.Store.Library(r.Context(), id)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, lib)
}

func (a *api) adminRemoveLibrary(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	lib, err := a.Store.Library(r.Context(), id)
	if err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	if lib.Source == store.SourceEnv {
		writeError(w, http.StatusConflict, "this library is set in MONTERREY_LIBRARIES; remove it there")
		return
	}
	a.Scanner.Remove(id)
	if err := a.Store.RemoveLibrary(r.Context(), id); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	a.log.Info("library removed; its books are kept until the folder is added again", "library", lib.Name)
	w.WriteHeader(http.StatusNoContent)
}
