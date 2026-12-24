package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"image/jpeg"
	"io"
	"mime"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"unicode"

	"monterrey/server/internal/catalogs"
	"monterrey/server/internal/comics"
	"monterrey/server/internal/library"
	"monterrey/server/internal/store"
)

// Outside catalogs through the server (backlog B13.9). An admin adds one, readers browse
// it, and only the server knows its address and sign-in. The answers have the shape of
// the desktop's own catalogs (/api/local/catalogs), so one web page shows both.

const maxCatalogs = 50

type catalogInfo struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	// The rest is for admins.
	Address string `json:"address,omitempty"` // only its host: the rest can be a key
	User    string `json:"user,omitempty"`
	Token   bool   `json:"token,omitempty"`
	Shared  *bool  `json:"shared,omitempty"`
}

type catalogSuggestion struct {
	Name   string `json:"name"`
	URL    string `json:"url"`
	About  string `json:"about"`
	User   string `json:"user"`
	search string
}

// The desktop suggests the same ones (desktop/core/src/opds.rs).
var catalogSuggestions = []catalogSuggestion{
	{
		Name: "Project Gutenberg", URL: "https://www.gutenberg.org/ebooks.opds/",
		About: "More than 75,000 free ebooks, most of them classics in the public domain.",
		// Its OpenSearch description link is broken, so search uses this template.
		search: "https://www.gutenberg.org/ebooks/search.opds/?query={searchTerms}",
	},
	{
		Name: "Standard Ebooks", URL: "https://standardebooks.org/feeds/opds",
		About: "Carefully produced public-domain ebooks. The catalog is for members of their Patrons Circle: sign in with your Patrons Circle email address and leave the password empty.",
		User:  "Patrons Circle email address",
	},
}

func hostOf(address string) string {
	if u, err := url.Parse(address); err == nil {
		return u.Host
	}
	return ""
}

func (a *api) listCatalogs(w http.ResponseWriter, r *http.Request) {
	all, err := a.Store.Catalogs(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	admin := currentUser(r).IsAdmin
	if !seesCatalogs(r) {
		all = nil
	}
	infos, suggestions := []catalogInfo{}, []catalogSuggestion{}
	for _, c := range all {
		info := catalogInfo{ID: c.ID, Name: c.Name}
		if admin {
			info.Address, info.User, info.Token, info.Shared = hostOf(c.URL), c.Username, c.SignIn == catalogs.WithToken, &c.Shared
		} else if !c.Shared {
			continue
		}
		infos = append(infos, info)
	}
	if admin {
		for _, s := range catalogSuggestions {
			if !slices.ContainsFunc(all, func(c *store.Catalog) bool { return c.URL == s.URL }) {
				suggestions = append(suggestions, s)
			}
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"catalogs": infos, "suggestions": suggestions, "canAdd": admin, "canKeep": a.canKeep(r)})
}

// canKeep is whether the reader may add a catalog's books to this server.
func (a *api) canKeep(r *http.Request) bool {
	if a.Scanner == nil || !currentUser(r).CanUpload {
		return false
	}
	_, ok := a.Scanner.UploadRoot()
	return ok && a.uploadsVisible(r)
}

// seesCatalogs is whether outside catalogs are for this reader. Their books come without
// an age rating, so an age limit that hides unrated books hides catalogs too (B14.2).
func seesCatalogs(r *http.Request) bool {
	u := currentUser(r)
	return u.MaxAge == nil || !u.HideUnrated
}

// catalog finds the one a request names, if the reader may see it.
func (a *api) catalog(w http.ResponseWriter, r *http.Request) (*store.Catalog, bool) {
	c, err := a.Store.Catalog(r.Context(), r.PathValue("id"))
	if err == nil && (!c.Shared && !currentUser(r).IsAdmin || !seesCatalogs(r)) {
		err = store.ErrNotFound
	}
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "that catalog isn't on this server")
		return nil, false
	} else if err != nil {
		a.internal(w, r, err)
		return nil, false
	}
	return c, true
}

// catalogFailed answers for a catalog that couldn't be read. Only an admin is asked to
// sign in to it.
func (a *api) catalogFailed(w http.ResponseWriter, r *http.Request, c *store.Catalog, err error) {
	var failed *catalogs.Failure
	switch {
	case errors.Is(err, catalogs.ErrLink):
		writeError(w, http.StatusNotFound, err.Error())
	case r.Context().Err() != nil: // the reader left
	case !errors.As(err, &failed):
		a.internal(w, r, err)
	case failed.Ask != nil && currentUser(r).IsAdmin:
		// 403, not 401: a 401 means the reader's own session has ended.
		writeJSON(w, http.StatusForbidden, map[string]any{"error": c.Name + " needs you to sign in", "signIn": failed.Ask})
	case failed.Ask != nil:
		writeError(w, http.StatusBadGateway, c.Name+" needs an admin of this server to sign in to it again")
	case failed.Missing():
		writeError(w, http.StatusNotFound, failed.Reason)
	default:
		a.log.Warn("catalog not read", "catalog", c.Name, "err", failed.Reason, "cause", errors.Unwrap(failed))
		writeError(w, http.StatusBadGateway, failed.Reason)
	}
}

type catalogPage struct {
	*catalogs.Feed
	Catalog catalogInfo `json:"catalog"`
	Home    bool        `json:"home"`
	CanKeep bool        `json:"canKeep"`
	// CanDownload is whether the reader may have its files on their own device.
	CanDownload bool `json:"canDownload"`
}

func (a *api) catalogPage(w http.ResponseWriter, r *http.Request) {
	c, ok := a.catalog(w, r)
	if !ok {
		return
	}
	feed, home, err := a.catalogs.Page(r.Context(), c, r.URL.Query().Get("url"))
	if err != nil {
		a.catalogFailed(w, r, c, err)
		return
	}
	writeJSON(w, http.StatusOK, catalogPage{feed, catalogInfo{ID: c.ID, Name: c.Name}, home, a.canKeep(r), currentUser(r).CanDownload})
}

func (a *api) searchCatalog(w http.ResponseWriter, r *http.Request) {
	c, ok := a.catalog(w, r)
	if !ok {
		return
	}
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if q == "" || len([]rune(q)) > 200 {
		writeError(w, http.StatusBadRequest, "search for something with 200 characters or fewer")
		return
	}
	feed, err := a.catalogs.Search(r.Context(), c, q, r.URL.Query().Get("link"))
	if err != nil {
		a.catalogFailed(w, r, c, err)
		return
	}
	writeJSON(w, http.StatusOK, catalogPage{feed, catalogInfo{ID: c.ID, Name: c.Name}, false, a.canKeep(r), currentUser(r).CanDownload})
}

// catalogCover fetches a cover through the server and keeps a small copy.
func (a *api) catalogCover(w http.ResponseWriter, r *http.Request) {
	c, ok := a.catalog(w, r)
	if !ok {
		return
	}
	link := r.URL.Query().Get("url")
	name := digest(link) + ".jpg"
	folder := c.ID + "-" + name[:2] // small folders, since the cache drops a whole one
	data, err := os.ReadFile(a.catalogCovers.File(folder, name))
	if err == nil {
		a.catalogCovers.Touch(folder)
	} else {
		if data, err = a.catalogs.Image(r.Context(), c, link); err != nil {
			// No address in the answer or the log, and no sign-in form for a picture.
			writeError(w, http.StatusNotFound, "no cover")
			return
		}
		img, err := comics.Decode(bytes.NewReader(data))
		if err != nil {
			writeError(w, http.StatusNotFound, "no cover")
			return
		}
		var small bytes.Buffer
		if err := jpeg.Encode(&small, library.ResizeTo(img, library.CoverSizes["md"]), &jpeg.Options{Quality: 85}); err != nil {
			a.internal(w, r, err)
			return
		}
		data = small.Bytes()
		if err := a.catalogCovers.Put(folder, name, data); err != nil {
			a.log.Warn("catalog cover not kept", "err", err) // it still shows
		}
		if a.catalogCoversPut.Add(1)%500 == 0 {
			if _, _, err := a.catalogCovers.Trim(); err != nil {
				a.log.Warn("catalog covers not trimmed", "err", err)
			}
		}
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cache-Control", "private, max-age=86400")
	_, _ = w.Write(data)
}

// catalogComicPage passes on one page of a catalog's comic (B13.4), for reading it without
// downloading it. Pages are kept for a while, as they came.
func (a *api) catalogComicPage(w http.ResponseWriter, r *http.Request) {
	c, ok := a.catalog(w, r)
	if !ok {
		return
	}
	query := r.URL.Query()
	n, err := strconv.Atoi(r.PathValue("n"))
	width, badWidth := 0, error(nil)
	if v := query.Get("w"); v != "" {
		width, badWidth = strconv.Atoi(v)
	}
	if err != nil || n < 0 || badWidth != nil || width < 0 {
		writeError(w, http.StatusBadRequest, "choose a page and a width")
		return
	}
	link := query.Get("url")
	folder := c.ID + "-" + digest(link)
	name := strconv.Itoa(n)
	data, err := os.ReadFile(a.catalogPages.File(folder, name))
	if err == nil {
		a.catalogPages.Touch(folder)
	} else {
		if data, err = a.catalogs.PageImage(r.Context(), c, link, n); err != nil {
			a.catalogFailed(w, r, c, err)
			return
		}
		if !strings.HasPrefix(http.DetectContentType(data), "image/") {
			writeError(w, http.StatusBadGateway, c.Name+" didn't send a picture for this page")
			return
		}
		if err := a.catalogPages.Put(folder, name, data); err != nil {
			a.log.Warn("catalog page not kept", "err", err) // it still shows
		}
		if a.catalogPagesPut.Add(1)%50 == 0 {
			if _, _, err := a.catalogPages.Trim(); err != nil {
				a.log.Warn("catalog pages not trimmed", "err", err)
			}
		}
	}
	mimeType := http.DetectContentType(data)
	if width > 0 {
		width = min((width+pageWidthStep-1)/pageWidthStep*pageWidthStep, 4096)
		if img, err := comics.Decode(bytes.NewReader(data)); err == nil && img.Bounds().Dx() > width {
			var small bytes.Buffer
			if err := jpeg.Encode(&small, library.ResizeTo(img, width), &jpeg.Options{Quality: 85}); err != nil {
				a.internal(w, r, err)
				return
			}
			data, mimeType = small.Bytes(), "image/jpeg"
		}
	}
	w.Header().Set("Content-Type", mimeType)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cache-Control", "private, max-age=86400")
	_, _ = w.Write(data)
}

func digest(parts ...string) string {
	sum := sha256.Sum256([]byte(strings.Join(parts, "\n")))
	return hex.EncodeToString(sum[:12])
}

// catalogFile passes a book on to the reader without keeping it here.
func (a *api) catalogFile(w http.ResponseWriter, r *http.Request) {
	if !a.mayDownload(w, r) {
		return
	}
	c, ok := a.catalog(w, r)
	if !ok {
		return
	}
	query := r.URL.Query()
	kind := query.Get("kind")
	if !slices.Contains(catalogs.Kinds, kind) {
		writeError(w, http.StatusBadRequest, "choose an EPUB, a PDF or a comic")
		return
	}
	file, err := a.catalogs.Open(r.Context(), c, query.Get("url"))
	if err != nil {
		a.catalogFailed(w, r, c, err)
		return
	}
	defer file.Body.Close()
	head := make([]byte, 8)
	n, _ := io.ReadFull(file.Body, head)
	if !looksLike(head[:n], kind) {
		writeError(w, http.StatusBadGateway, c.Name+" didn't send a readable "+strings.ToUpper(kind)+" file")
		return
	}
	// Never shown in the browser: it's a file from somewhere else.
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cache-Control", "private, no-store")
	w.Header().Set("Content-Disposition", mime.FormatMediaType("attachment", map[string]string{"filename": bookFileName(file.Name, query.Get("title"), kind)}))
	if file.Size >= 0 {
		w.Header().Set("Content-Length", strconv.FormatInt(file.Size, 10))
	}
	if _, err := io.Copy(w, io.MultiReader(bytes.NewReader(head[:n]), file.Body)); err != nil {
		panic(http.ErrAbortHandler) // so the reader's side sees a broken download, not a short book
	}
}

func looksLike(head []byte, kind string) bool {
	starts := map[string]string{"epub": "PK", "cbz": "PK", "pdf": "%PDF", "cbr": "Rar!", "cb7": "7z\xbc\xaf\x27\x1c", "cbt": ""}
	return len(head) > 0 && bytes.HasPrefix(head, []byte(starts[kind]))
}

// bookFileName is the catalog's name for a file, or its title, always with the extension
// Cafe reads it by.
func bookFileName(served, title, kind string) string {
	name := title
	if stem := strings.TrimSuffix(served, filepath.Ext(served)); strings.TrimSpace(stem) != "" {
		name = stem
	}
	name = strings.Map(func(c rune) rune {
		if unicode.IsControl(c) || strings.ContainsRune(`/\:*?"<>|`, c) {
			return ' '
		}
		return c
	}, name)
	runes := []rune(strings.TrimLeft(strings.Join(strings.Fields(name), " "), "."))
	// At most 200 bytes, so there's room for a number and the extension.
	for len(string(runes)) > 200 {
		runes = runes[:len(runes)-1]
	}
	name = strings.TrimSpace(string(runes))
	if name == "" {
		name = "Book"
	}
	return name + "." + kind
}

// catalogDownloads are books on their way from catalogs into Uploads.
type catalogDownloads struct {
	mu  sync.Mutex
	all map[string]*catalogDownload
	wg  sync.WaitGroup
}

type catalogDownload struct {
	ID    string `json:"id"`
	State string `json:"state"` // downloading, done or failed
	Book  string `json:"bookId,omitempty"`
	Error string `json:"error,omitempty"`
}

// start runs fetch, unless this book is on its way. ok is false when too many are.
func (d *catalogDownloads) start(id string, fetch func() (book, problem string)) (now catalogDownload, ok bool) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if known := d.all[id]; known != nil && known.State == "downloading" {
		return *known, true
	}
	running := 0
	for _, x := range d.all {
		if x.State == "downloading" {
			running++
		}
	}
	if running >= maxComicFetches {
		return now, false
	}
	if d.all == nil || len(d.all) > 500 {
		kept := map[string]*catalogDownload{}
		for id, x := range d.all {
			if x.State == "downloading" {
				kept[id] = x
			}
		}
		d.all = kept
	}
	started := &catalogDownload{ID: id, State: "downloading"}
	d.all[id] = started
	d.wg.Go(func() {
		book, problem := fetch()
		d.mu.Lock()
		defer d.mu.Unlock()
		started.State, started.Book, started.Error = "done", book, problem
		if problem != "" {
			started.State = "failed"
		}
	})
	return *started, true
}

// keepCatalogBook starts downloading a book into Uploads and answers at once, since a
// large one outlasts most reverse proxies. The page asks how it stands.
func (a *api) keepCatalogBook(w http.ResponseWriter, r *http.Request) {
	c, ok := a.catalog(w, r)
	if !ok {
		return
	}
	var req struct {
		Href  string `json:"href"`
		Kind  string `json:"kind"`
		Title string `json:"title"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if !slices.Contains(catalogs.Kinds, req.Kind) {
		writeError(w, http.StatusBadRequest, "choose an EPUB, a PDF or a comic")
		return
	}
	if a.Scanner == nil {
		writeError(w, http.StatusNotFound, library.ErrUploadsDisabled.Error())
		return
	}
	root, ok := a.Scanner.UploadRoot()
	if !ok {
		writeError(w, http.StatusNotFound, library.ErrUploadsDisabled.Error())
		return
	}
	if !a.seesUploads(w, r) {
		return
	}
	for _, dir := range []string{a.DataDir, root.Path} {
		if free, low := a.lowOnSpace(dir, 0); low {
			writeError(w, http.StatusInsufficientStorage, "the server is short of disk space ("+humanBytes(int64(free))+" free)")
			return
		}
	}
	reader := currentUser(r).ID
	id := digest(c.ID, req.Href, req.Kind)
	now, ok := a.catalogBooks.start(id, func() (string, string) {
		book, err := a.fetchCatalogBook(a.Background, c, req.Href, req.Title, req.Kind, root)
		var there *library.DuplicateError
		var failed *catalogs.Failure
		var unread *library.UploadError
		switch {
		case err == nil:
			return book, ""
		case errors.As(err, &there):
			// It's here already, perhaps in a library that isn't the reader's.
			if _, err := a.Store.BookForUser(a.Background, reader, there.Book); err != nil {
				return "", "this book is on the server already, but your account can't see it; ask an admin"
			}
			return there.Book, ""
		case errors.As(err, &failed):
			a.log.Warn("catalog book not downloaded", "catalog", c.Name, "err", failed.Reason, "cause", errors.Unwrap(failed))
			return "", failed.Reason
		case errors.Is(err, catalogs.ErrLink), errors.As(err, &unread), errors.Is(err, library.ErrUploadFormat), errors.Is(err, library.ErrUploadConflict):
			return "", err.Error()
		}
		a.log.Error("catalog book not saved", "catalog", c.Name, "err", err)
		return "", "the book couldn't be saved on the server"
	})
	if !ok {
		writeError(w, http.StatusTooManyRequests, "several books are downloading; try again when one finishes")
		return
	}
	writeJSON(w, http.StatusAccepted, now)
}

func (a *api) catalogDownload(w http.ResponseWriter, r *http.Request) {
	a.catalogBooks.mu.Lock()
	defer a.catalogBooks.mu.Unlock()
	d := a.catalogBooks.all[r.PathValue("id")]
	if d == nil {
		writeError(w, http.StatusNotFound, "that download isn't known any more; look for the book in your library")
		return
	}
	writeJSON(w, http.StatusOK, d)
}

// catalogStaging holds downloads until they are whole. New empties it.
func catalogStaging(dataDir string) string {
	return filepath.Join(dataDir, "cache", "catalog-downloads")
}

// fetchCatalogBook downloads a book and adds it to Uploads.
func (a *api) fetchCatalogBook(ctx context.Context, c *store.Catalog, link, title, kind string, root library.Root) (string, error) {
	file, err := a.catalogs.Open(ctx, c, link)
	if err != nil {
		return "", err
	}
	defer file.Body.Close()
	for _, dir := range []string{a.DataDir, root.Path} {
		if _, low := a.lowOnSpace(dir, max(file.Size, 0)); low {
			return "", &catalogs.Failure{Reason: "the server is short of disk space for this book"}
		}
	}
	if err := os.MkdirAll(catalogStaging(a.DataDir), 0o755); err != nil {
		return "", err
	}
	staged, err := os.CreateTemp(catalogStaging(a.DataDir), "")
	if err != nil {
		return "", err
	}
	defer os.Remove(staged.Name())
	defer staged.Close()
	if _, err := io.Copy(staged, file.Body); err != nil {
		return "", err
	}
	head := make([]byte, 8)
	n, _ := staged.ReadAt(head, 0)
	if !looksLike(head[:n], kind) {
		return "", &catalogs.Failure{Reason: c.Name + " didn't send a readable " + strings.ToUpper(kind) + " file"}
	}
	name := bookFileName(file.Name, title, kind)
	stem := strings.TrimSuffix(name, "."+kind)
	for i := 2; ; i++ {
		if _, err := staged.Seek(0, io.SeekStart); err != nil {
			return "", err
		}
		book, err := a.Scanner.Import(ctx, name, staged)
		if !errors.Is(err, library.ErrUploadConflict) || i > 9 {
			return book, err
		}
		name = stem + " (" + strconv.Itoa(i) + ")." + kind // another book has the name
	}
}

// ---- For admins -------------------------------------------------------------------------

type catalogLogin struct {
	User     string `json:"user"`
	Password string `json:"password"`
	Token    string `json:"token"`
}

// signIn checks what an admin typed. It's nil when they typed nothing.
func (l catalogLogin) signIn() (*catalogs.SignIn, error) {
	token, name := strings.TrimSpace(l.Token), strings.TrimSpace(l.User)
	odd := func(s string) bool {
		return strings.ContainsFunc(s, func(c rune) bool { return c <= ' ' || c > '~' })
	}
	switch {
	case len(token) > 8000 || odd(token):
		return nil, errors.New("check the token: it can't have spaces in it")
	case token != "":
		return &catalogs.SignIn{Token: token}, nil
	case len([]rune(name)) > 200:
		return nil, errors.New("use a shorter user name")
	case strings.ContainsFunc(name, unicode.IsControl) || strings.ContainsAny(l.Password, "\r\n\x00"):
		return nil, errors.New("check the user name and password")
	case name == "":
		return nil, nil
	}
	return &catalogs.SignIn{User: name, Password: l.Password}, nil
}

func (a *api) addCatalog(w http.ResponseWriter, r *http.Request) {
	var req struct {
		URL    string `json:"url"`
		Name   string `json:"name"`
		Shared *bool  `json:"shared"`
		catalogLogin
	}
	if !readJSON(w, r, &req) {
		return
	}
	address, err := catalogs.Address(req.URL)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	name := strings.TrimSpace(req.Name)
	if len([]rune(name)) > 120 {
		writeError(w, http.StatusBadRequest, "use a shorter name")
		return
	}
	typed, err := req.signIn()
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	all, err := a.Store.Catalogs(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if len(all) >= maxCatalogs {
		writeError(w, http.StatusBadRequest, "remove a catalog before adding another")
		return
	}
	for _, c := range all {
		if c.URL == address.String() {
			writeError(w, http.StatusConflict, c.Name+" is already added")
			return
		}
	}
	c := &store.Catalog{Name: name, URL: address.String(), Shared: req.Shared == nil || *req.Shared, Seal: store.NewSeal()}
	for _, s := range catalogSuggestions {
		if s.URL == c.URL {
			c.Search = s.search
		}
	}
	feed, err := a.catalogs.Connect(r.Context(), c, typed, "")
	if err != nil {
		if c.Name == "" {
			c.Name = "The catalog"
		}
		a.catalogFailed(w, r, c, err)
		return
	}
	if c.Name == "" {
		c.Name = feed.Title
		// Some catalogs name themselves by their address, which can be a key.
		if c.Name == "" || strings.Contains(c.Name, "/") {
			c.Name = address.Host
		}
		if runes := []rune(c.Name); len(runes) > 120 {
			c.Name = string(runes[:120])
		}
	}
	if err := a.Store.AddCatalog(r.Context(), c); err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, catalogInfo{ID: c.ID, Name: c.Name})
}

func (a *api) saveCatalog(w http.ResponseWriter, r *http.Request, c *store.Catalog) bool {
	if err := a.Store.SaveCatalog(r.Context(), c); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return false
	}
	return true
}

// updateCatalog renames a catalog, or changes whether readers see it.
func (a *api) updateCatalog(w http.ResponseWriter, r *http.Request) {
	c, ok := a.catalog(w, r)
	if !ok {
		return
	}
	var req struct {
		Name   *string `json:"name"`
		Shared *bool   `json:"shared"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if req.Name != nil {
		c.Name = strings.TrimSpace(*req.Name)
		if c.Name == "" || len([]rune(c.Name)) > 120 {
			writeError(w, http.StatusBadRequest, "give it a name of 120 characters or fewer")
			return
		}
	}
	if req.Shared != nil {
		c.Shared = *req.Shared
	}
	if a.saveCatalog(w, r, c) {
		a.listCatalogs(w, r)
	}
}

func (a *api) removeCatalog(w http.ResponseWriter, r *http.Request) {
	if err := a.Store.RemoveCatalog(r.Context(), r.PathValue("id")); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	a.catalogs.Forget(r.PathValue("id"))
	a.listCatalogs(w, r)
}

// signInCatalog changes the sign-in. It's checked first, and a refused one leaves the old
// one in place.
func (a *api) signInCatalog(w http.ResponseWriter, r *http.Request) {
	c, ok := a.catalog(w, r)
	if !ok {
		return
	}
	var req struct {
		URL string `json:"url"` // the page that asked
		catalogLogin
	}
	if !readJSON(w, r, &req) {
		return
	}
	typed, err := req.signIn()
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if _, err := a.catalogs.Connect(r.Context(), c, typed, req.URL); err != nil {
		a.catalogFailed(w, r, c, err)
		return
	}
	if a.saveCatalog(w, r, c) {
		writeJSON(w, http.StatusOK, catalogInfo{ID: c.ID, Name: c.Name})
	}
}

// moveCatalog changes the address, as for a new key. The name stays, and so does the
// sign-in when the new address is on the same server.
func (a *api) moveCatalog(w http.ResponseWriter, r *http.Request) {
	c, ok := a.catalog(w, r)
	if !ok {
		return
	}
	var req struct {
		URL string `json:"url"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	address, err := catalogs.Address(req.URL)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if old, err := url.Parse(c.URL); err != nil || old.Scheme != address.Scheme || old.Host != address.Host {
		// The password was for the old address, so it isn't sent to the new one.
		c.Username, c.SignIn, c.Secret = "", "", ""
	}
	c.URL, c.Seal = address.String(), store.NewSeal()
	var failed *catalogs.Failure
	// It may have to be signed in to again, which its page asks for.
	if _, _, err := a.catalogs.Page(r.Context(), c, ""); err != nil && (!errors.As(err, &failed) || failed.Ask == nil) {
		a.catalogFailed(w, r, c, err)
		return
	}
	if a.saveCatalog(w, r, c) {
		writeJSON(w, http.StatusOK, catalogInfo{ID: c.ID, Name: c.Name})
	}
}
