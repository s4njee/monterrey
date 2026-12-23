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
	"time"
	"unicode/utf8"

	"monterrey/server/internal/config"
	"monterrey/server/internal/convert"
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

// libraryUsing names the library, other than except, whose folders hold dir or sit
// inside it.
func (a *api) libraryUsing(dir string, except int64) string {
	if a.Scanner == nil {
		return ""
	}
	for _, r := range a.Scanner.Roots() {
		if r.ID == except {
			continue
		}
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
	}{Root: a.LibraryRoot, Path: clean, Library: a.libraryUsing(real, 0), Folders: []folderEntry{}}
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
			f.Library = a.libraryUsing(subReal, 0)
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

// A library has at most this many folders and exclude patterns.
const (
	maxLibraryFolders = 32
	maxExclude        = 64

	minScanInterval = 5 * 60
	maxScanInterval = 30 * 24 * 60 * 60
)

// libraryRequest is a library's name, folders, kind and settings, from Admin's library
// dialog (like Kavita's). Path is a single folder, from older clients; Folders wins.
type libraryRequest struct {
	Name     *string   `json:"name"`
	Path     *string   `json:"path"`
	Folders  *[]string `json:"folders"`
	Kind     *string   `json:"kind"`
	Formats  *[]string `json:"formats"`
	Exclude  *[]string `json:"exclude"`
	Watch    *bool     `json:"watch"`
	OnHome   *bool     `json:"onHome"`
	InSearch *bool     `json:"inSearch"`
	// ScanInterval is seconds between scans: -1 is the server's setting, 0 never.
	ScanInterval *int64 `json:"scanInterval"`
}

func (req libraryRequest) folders() ([]string, bool) {
	if req.Folders != nil {
		return *req.Folders, true
	}
	if req.Path != nil {
		return []string{*req.Path}, true
	}
	return nil, false
}

// options is o with the request's settings, or what's wrong with them.
func (req libraryRequest) options(o store.LibraryOptions) (store.LibraryOptions, error) {
	if req.Formats != nil {
		formats := []string{}
		for _, f := range *req.Formats {
			f = strings.ToLower(strings.TrimSpace(f))
			if !slices.Contains(library.Formats, f) {
				return o, fmt.Errorf("formats must be some of %s", strings.Join(library.Formats, ", "))
			}
			if !slices.Contains(formats, f) {
				formats = append(formats, f)
			}
		}
		if len(formats) == len(library.Formats)-1 && !slices.Contains(formats, convert.Text) { // what none means
			formats = []string{} // every format, including any added later
		}
		o.Formats = formats
	}
	if req.Exclude != nil {
		exclude := []string{}
		for _, p := range *req.Exclude {
			p = strings.TrimSpace(p)
			if p == "" || slices.Contains(exclude, p) {
				continue
			}
			if utf8.RuneCountInString(p) > 200 || strings.ContainsAny(p, "\n\r") || !library.ValidExclude(p) {
				return o, fmt.Errorf("%q isn't a pattern the scan can use", p)
			}
			exclude = append(exclude, p)
		}
		if len(exclude) > maxExclude {
			return o, fmt.Errorf("a library can have at most %d exclude patterns", maxExclude)
		}
		o.Exclude = exclude
	}
	if req.ScanInterval != nil {
		n := *req.ScanInterval
		if n != store.ScanDefault && n != 0 && (n < minScanInterval || n > maxScanInterval) {
			return o, errors.New("scanInterval must be 0 (never), -1 (the server's setting), or from 5 minutes to 30 days in seconds")
		}
		o.ScanInterval = n
	}
	for _, b := range []struct {
		from *bool
		to   *bool
	}{{req.Watch, &o.Watch}, {req.OnHome, &o.OnHome}, {req.InSearch, &o.InSearch}} {
		if b.from != nil {
			*b.to = *b.from
		}
	}
	return o, nil
}

// libraryFolders checks a library's folders: each a folder in the books folder, none
// inside another or in a library other than except, and none holding the server's data
// or uploads. It returns them cleaned, or writes what's wrong.
func (a *api) libraryFolders(w http.ResponseWriter, paths []string, except int64) ([]string, bool) {
	if len(paths) == 0 || len(paths) > maxLibraryFolders {
		writeError(w, http.StatusBadRequest, fmt.Sprintf("a library needs 1 to %d folders", maxLibraryFolders))
		return nil, false
	}
	root, ok := a.libraryRoot(w)
	if !ok {
		return nil, false
	}
	var clean, reals []string
	for _, p := range paths {
		c, real, err := inRoot(root, p)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return nil, false
		}
		if slices.Contains(reals, real) {
			continue
		}
		for i, other := range reals {
			if config.ContainsDir(other, real) || config.ContainsDir(real, other) {
				writeError(w, http.StatusBadRequest, fmt.Sprintf("%s is inside %s; a library's folders can't hold each other", longer(c, clean[i]), shorter(c, clean[i])))
				return nil, false
			}
		}
		if other := a.libraryUsing(real, except); other != "" {
			writeError(w, http.StatusConflict, fmt.Sprintf("%s is in the %s library, or holds it", c, other))
			return nil, false
		}
		for _, dir := range []string{a.DataDir, a.UploadsDir} {
			if dir == "" {
				continue
			}
			if d, err := filepath.EvalSymlinks(dir); err == nil {
				dir = d
			}
			if config.ContainsDir(dir, real) || config.ContainsDir(real, dir) {
				writeError(w, http.StatusConflict, fmt.Sprintf("%s holds the server's own data or uploads", c))
				return nil, false
			}
		}
		clean, reals = append(clean, c), append(reals, real)
	}
	return clean, true
}

func longer(x, y string) string {
	if len(x) > len(y) {
		return x
	}
	return y
}

func shorter(x, y string) string {
	if len(x) > len(y) {
		return y
	}
	return x
}

// rootOf is the scanner's view of a library set up in Admin.
func rootOf(l *store.Library) (library.Root, error) {
	c, err := config.LibraryFromSpec(l.Name, l.Root)
	if err != nil {
		return library.Root{}, err
	}
	return library.Root{ID: l.ID, Name: l.Name, Path: c.Path, Folders: c.Folders}.WithOptions(l.LibraryOptions).WithKind(l.Kind), nil
}

func sameOptions(x, y store.LibraryOptions) bool {
	return slices.Equal(x.Formats, y.Formats) && slices.Equal(x.Exclude, y.Exclude) &&
		x.Watch == y.Watch && x.OnHome == y.OnHome && x.InSearch == y.InSearch && x.ScanInterval == y.ScanInterval
}

func (a *api) adminCreateLibrary(w http.ResponseWriter, r *http.Request) {
	var req libraryRequest
	if !readJSON(w, r, &req) {
		return
	}
	var name string
	if req.Name != nil {
		name = *req.Name
	}
	name, err := libraryName(name)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	kind := store.KindBooks
	if req.Kind != nil && *req.Kind != "" {
		kind = *req.Kind
	}
	if !store.ValidKind(kind) {
		writeError(w, http.StatusBadRequest, "kind must be books, comics or manga")
		return
	}
	opts, err := req.options(store.DefaultLibraryOptions())
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	paths, _ := req.folders()
	folders, ok := a.libraryFolders(w, paths, 0)
	if !ok {
		return
	}
	lib, err := a.Store.CreateLibrary(r.Context(), name, strings.Join(folders, "; "), kind, opts)
	if errors.Is(err, store.ErrConflict) {
		writeError(w, http.StatusConflict, "a library already has that name")
		return
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	root, err := rootOf(lib)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	a.Scanner.Add(root)
	a.log.Info("library added", "library", lib.Name, "folders", lib.Root, "kind", lib.Kind)
	writeJSON(w, http.StatusCreated, lib)
}

func (a *api) adminUpdateLibrary(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	var req libraryRequest
	if !readJSON(w, r, &req) {
		return
	}
	ctx := r.Context()
	lib, err := a.Store.Library(ctx, id)
	if err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	var u store.LibraryUpdate
	if req.Kind != nil {
		if !store.ValidKind(*req.Kind) {
			writeError(w, http.StatusBadRequest, "kind must be books, comics or manga")
			return
		}
		u.Kind = req.Kind
	}
	if req.Name != nil {
		name, err := libraryName(*req.Name)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		if name != lib.Name {
			if lib.Source == store.SourceEnv {
				writeError(w, http.StatusConflict, "this library's name is set in MONTERREY_LIBRARIES")
				return
			}
			u.Name = &name
		}
	}
	opts, err := req.options(lib.LibraryOptions)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if !sameOptions(opts, lib.LibraryOptions) {
		u.Options = &opts
	}
	if paths, ok := req.folders(); ok {
		folders, ok := a.libraryFolders(w, paths, id)
		if !ok {
			return
		}
		if spec := strings.Join(folders, "; "); spec != lib.Root {
			if lib.Source == store.SourceEnv {
				writeError(w, http.StatusConflict, "this library's folders are set in MONTERREY_LIBRARIES")
				return
			}
			u.Root = &spec
		}
	}

	// A change to what the scan finds waits for a running scan, then scans again.
	kind := lib.Kind
	if u.Kind != nil {
		kind = *u.Kind
	}
	// Comics and Manga libraries read folders of images; others don't (B8.6).
	imageFolders := func(k string) bool { return k == store.KindComics || k == store.KindManga }
	rescan := u.Root != nil || u.Options != nil && (!slices.Equal(opts.Formats, lib.Formats) ||
		!slices.Equal(opts.Exclude, lib.Exclude) || opts.Watch != lib.Watch) || imageFolders(kind) != imageFolders(lib.Kind)
	save := func() error { return a.Store.UpdateLibrary(ctx, id, u) }
	var current library.Root
	var kept bool
	if a.Scanner != nil {
		current, kept = a.Scanner.Root(id)
	}
	switch {
	case rescan && kept:
		next := current.WithOptions(opts).WithKind(kind)
		if u.Name != nil {
			next.Name = *u.Name
		}
		if u.Root != nil {
			c, err := config.LibraryFromSpec(next.Name, *u.Root)
			if err != nil {
				writeError(w, http.StatusBadRequest, err.Error())
				return
			}
			u.OldBase, u.NewBase = current.Path, c.Path
			next.Path, next.Folders = c.Path, c.Folders
		}
		err = a.Scanner.Update(next, save)
	default:
		err = save()
		if err == nil && u.Name != nil && kept {
			a.Scanner.Rename(id, *u.Name)
		}
		if err == nil && u.Options != nil && kept {
			a.Scanner.SetScanEvery(id, time.Duration(opts.ScanInterval)*time.Second)
		}
	}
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
	lib, err = a.Store.Library(ctx, id)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	// A library whose folders couldn't be read at startup is scanned once they're fixed.
	if rescan && !kept && a.Scanner != nil && lib.Source == store.SourceWeb {
		if root, err := rootOf(lib); err == nil {
			a.Scanner.Add(root)
		}
	}
	if u.Root != nil || u.Options != nil {
		a.log.Info("library changed", "library", lib.Name, "folders", lib.Root, "formats", lib.Formats, "exclude", lib.Exclude,
			"watch", lib.Watch, "onHome", lib.OnHome, "inSearch", lib.InSearch)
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
