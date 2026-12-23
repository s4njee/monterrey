package httpapi

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"

	"monterrey/server/internal/freecomics"
	"monterrey/server/internal/library"
	"monterrey/server/internal/store"
)

// The Manga page (backlog B9.6): manga that publishers let anyone read free, as
// links to their own sites, and free comics an admin can download into Uploads. The
// desktop app answers the same requests under /api/local.

var countryCode = regexp.MustCompile(`^([A-Z]{2})?$`)

// mangaSeries is the follow of a linked series, kept apart from the comics' ids.
func mangaSeries(id int64) string { return "anilist:" + strconv.FormatInt(id, 10) }

func (a *api) mangaPage(w http.ResponseWriter, r *http.Request) {
	user := currentUser(r).ID
	country, err := a.Store.MangaCountry(r.Context(), user)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	follows, err := a.Store.MangaFollows(r.Context(), user)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	list := a.free.Manga
	followed := []int64{}
	for _, f := range follows {
		id, err := strconv.ParseInt(strings.TrimPrefix(f.Series, "anilist:"), 10, 64)
		if err == nil && list.Find(id) != nil {
			followed = append(followed, id)
		}
	}
	type service struct {
		*freecomics.Service
		Available bool `json:"available"`
	}
	services, countries := []service{}, []string{}
	for _, s := range list.Services {
		services = append(services, service{s, s.Offered(country)})
		countries = append(countries, s.Regions...)
	}
	slices.Sort(countries)
	type series struct {
		ID        int64             `json:"id"`
		Title     string            `json:"title"`
		Publisher string            `json:"publisher"`
		Services  []string          `json:"services"`
		Links     map[string]string `json:"links"`
		AniList   string            `json:"anilist"`
		Cover     bool              `json:"cover"`
		Followed  bool              `json:"followed"`
	}
	all := []series{}
	for _, s := range list.Series {
		offered := list.Offered(s, country)
		if len(offered) == 0 {
			continue
		}
		links := map[string]string{}
		for _, name := range offered {
			links[name] = list.Link(s, name)
		}
		all = append(all, series{s.ID, s.Title, s.Publisher, offered, links, s.AniList, s.Cover != "", slices.Contains(followed, s.ID)})
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, map[string]any{
		"country": country, "countries": slices.Compact(countries), "follows": followed, "services": services, "series": all,
	})
}

func (a *api) setMangaCountry(w http.ResponseWriter, r *http.Request) {
	var req struct{ Country string }
	if !readJSON(w, r, &req) {
		return
	}
	if !countryCode.MatchString(req.Country) {
		writeError(w, http.StatusBadRequest, "choose a country")
		return
	}
	if err := a.Store.SetMangaCountry(r.Context(), currentUser(r).ID, req.Country); err != nil {
		a.internal(w, r, err)
		return
	}
	a.mangaPage(w, r)
}

func (a *api) followManga(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ID     int64
		Follow bool
	}
	if !readJSON(w, r, &req) {
		return
	}
	if a.free.Manga.Find(req.ID) == nil {
		writeError(w, http.StatusNotFound, "that series isn't on the Manga page")
		return
	}
	if err := a.follow(r, mangaSeries(req.ID), req.Follow, 0); err != nil {
		a.internal(w, r, err)
		return
	}
	a.mangaPage(w, r)
}

func (a *api) follow(r *http.Request, series string, follow bool, seen int) error {
	if follow {
		return a.Store.FollowManga(r.Context(), currentUser(r).ID, series, seen)
	}
	return a.Store.UnfollowManga(r.Context(), currentUser(r).ID, series)
}

func (a *api) mangaCover(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		writeError(w, http.StatusNotFound, "no such cover")
		return
	}
	data, err := a.free.MangaCover(r.Context(), id)
	a.freeCover(w, data, err)
}

func (a *api) comicCover(w http.ResponseWriter, r *http.Request) {
	data, err := a.free.ComicCover(r.Context(), r.PathValue("id"))
	a.freeCover(w, data, err)
}

func (a *api) freeCover(w http.ResponseWriter, data []byte, err error) {
	if err != nil {
		// Expected when a site is down: the card shows its title instead.
		w.Header().Set("Cache-Control", "no-store")
		writeError(w, http.StatusNotFound, "no such cover")
		return
	}
	w.Header().Set("Content-Type", http.DetectContentType(data))
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cache-Control", "private, max-age=86400")
	_, _ = w.Write(data)
}

type freeComic struct {
	ID     string `json:"id"`
	Title  string `json:"title"`
	Author string `json:"author"`
	Year   int    `json:"year,omitempty"`
	Number int    `json:"number,omitempty"`
	Page   string `json:"page"`
	Size   int64  `json:"size,omitempty"`
	// New marks an issue that came out after the reader followed the series.
	New    bool   `json:"new"`
	BookID string `json:"bookId,omitempty"`
	// State is "downloading" or "failed", with Error.
	State string `json:"state,omitempty"`
	Error string `json:"error,omitempty"`
}

type freeShelf struct {
	ID         string             `json:"id"`
	Title      string             `json:"title"`
	About      string             `json:"about"`
	Page       string             `json:"page"`
	Source     string             `json:"source"`
	Licence    freecomics.Licence `json:"licence"`
	Followable bool               `json:"followable"`
	Followed   bool               `json:"followed"`
	// Unavailable is set when the series' newest issues couldn't be looked up.
	Unavailable bool        `json:"unavailable"`
	Items       []freeComic `json:"items"`
}

func (a *api) freeComics(w http.ResponseWriter, r *http.Request) {
	user := currentUser(r)
	follows, err := a.Store.MangaFollows(r.Context(), user.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	var uploads library.Root
	var writable bool
	if a.Scanner != nil {
		uploads, writable = a.Scanner.UploadRoot()
	}
	shelves := []freeShelf{}
	for _, shelf := range a.free.Shelves {
		items, err := a.free.Items(r.Context(), shelf)
		out := freeShelf{
			ID: shelf.ID, Title: shelf.Title, About: shelf.About, Page: shelf.Page, Source: shelf.Source, Licence: shelf.Licence,
			Followable: shelf.Episodes != "", Unavailable: err != nil, Items: []freeComic{},
		}
		seen := 0
		if i := slices.IndexFunc(follows, func(f store.Follow) bool { return f.Series == shelf.ID }); i >= 0 {
			out.Followed, seen = true, follows[i].Seen
		}
		files := []string{}
		// How the downloads stand is read before the books are: one that ends in between
		// shows as its book, not as a comic nobody asked for.
		states := make([]comicState, len(items))
		for i, item := range items {
			files = append(files, item.File)
			states[i].state, states[i].problem = a.fetches.state(item.ID)
		}
		var have map[string]string
		if writable {
			if have, err = a.Store.BooksByFile(r.Context(), user.ID, uploads.ID, files); err != nil {
				a.internal(w, r, err)
				return
			}
		}
		for i, item := range items {
			c := freeComic{
				ID: item.ID, Title: item.Title, Author: item.Author, Year: item.Year, Number: item.Number, Page: item.Page,
				Size: item.Size, BookID: have[item.File],
			}
			if c.BookID == "" {
				c.State, c.Error = states[i].state, states[i].problem
				c.New = out.Followed && item.Number > seen
			}
			out.Items = append(out.Items, c)
		}
		if out.Followable {
			slices.Reverse(out.Items) // the newest issue first
		}
		shelves = append(shelves, out)
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, map[string]any{"canDownload": writable && user.IsAdmin, "shelves": shelves})
}

// followComics follows a series that is still published. Its issues so far count as
// seen, so only later ones are new; following again marks those seen too.
func (a *api) followComics(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ID     string
		Follow bool
	}
	if !readJSON(w, r, &req) {
		return
	}
	shelf := a.free.Shelf(req.ID)
	if shelf == nil || shelf.Episodes == "" {
		writeError(w, http.StatusNotFound, "that series isn't on the Manga page")
		return
	}
	seen := 0
	if req.Follow {
		items, err := a.free.Items(r.Context(), shelf)
		if len(items) == 0 {
			// Without the list every issue would look new later.
			writeError(w, http.StatusBadGateway, err.Error())
			return
		}
		seen = items[len(items)-1].Number
	}
	if err := a.follow(r, shelf.ID, req.Follow, seen); err != nil {
		a.internal(w, r, err)
		return
	}
	a.freeComics(w, r)
}

// comicFetches are the downloads under way, and why the last ones failed.
type comicFetches struct {
	mu      sync.Mutex
	running map[string]bool
	failed  map[string]string
	wg      sync.WaitGroup
}

const maxComicFetches = 3

type comicState struct{ state, problem string }

func (f *comicFetches) state(id string) (state, problem string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.running[id] {
		return "downloading", ""
	}
	if f.failed[id] != "" {
		return "failed", f.failed[id]
	}
	return "", ""
}

// start runs fetch unless this comic is already on its way. ok is false when too many are.
func (f *comicFetches) start(id string, fetch func() string) (ok bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.running[id] {
		return true
	}
	if len(f.running) >= maxComicFetches {
		return false
	}
	if f.running == nil {
		f.running, f.failed = map[string]bool{}, map[string]string{}
	}
	f.running[id] = true
	delete(f.failed, id)
	f.wg.Go(func() {
		problem := fetch()
		f.mu.Lock()
		defer f.mu.Unlock()
		delete(f.running, id)
		if problem != "" {
			f.failed[id] = problem
		}
	})
	return true
}

// adminDownloadComic starts a download and answers at once: some are 300 MB, which
// outlasts most reverse proxies. The page asks again until the comic is in Uploads.
func (a *api) adminDownloadComic(w http.ResponseWriter, r *http.Request) {
	var req struct{ ID string }
	if !readJSON(w, r, &req) {
		return
	}
	var root library.Root
	writable := false
	if a.Scanner != nil {
		root, writable = a.Scanner.UploadRoot()
	}
	if !writable {
		writeError(w, http.StatusNotFound, library.ErrUploadsDisabled.Error())
		return
	}
	item, err := a.free.Item(r.Context(), req.ID)
	if errors.Is(err, freecomics.ErrUnknown) {
		writeError(w, http.StatusNotFound, err.Error())
		return
	} else if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	for _, dir := range []string{a.DataDir, root.Path} {
		if free, low := a.lowOnSpace(dir, item.Room()); low {
			writeError(w, http.StatusInsufficientStorage, "the server is short of disk space ("+humanBytes(int64(free))+" free)")
			return
		}
	}
	if !a.fetches.start(item.ID, func() string { return a.fetchComic(a.Background, item) }) {
		writeError(w, http.StatusTooManyRequests, "several comics are downloading; try again when one finishes")
		return
	}
	w.WriteHeader(http.StatusAccepted)
}

// fetchComic downloads a comic into Uploads. It returns what to tell the reader when
// it can't.
func (a *api) fetchComic(ctx context.Context, item *freecomics.Item) string {
	err := func() error {
		parent := comicStaging(a.DataDir)
		if err := os.MkdirAll(parent, 0o755); err != nil {
			return err
		}
		dir, err := os.MkdirTemp(parent, "")
		if err != nil {
			return err
		}
		defer os.RemoveAll(dir)
		path, err := a.free.Download(ctx, item, dir)
		if err != nil {
			return err
		}
		file, err := os.Open(path)
		if err != nil {
			return err
		}
		defer file.Close()
		_, err = a.Scanner.Import(ctx, item.File, file)
		return err
	}()
	if err == nil {
		return ""
	}
	a.log.Warn("comic not downloaded", "comic", item.ID, "err", err)
	for _, known := range []error{
		freecomics.ErrChanged, freecomics.ErrUnreachable, library.ErrUploadDuplicate, library.ErrUploadConflict, library.ErrUploadFormat,
	} {
		if errors.Is(err, known) {
			return known.Error()
		}
	}
	return "the comic couldn't be saved on the server"
}

// comicStaging holds downloads until they are whole. New empties it.
func comicStaging(dataDir string) string { return filepath.Join(dataDir, "cache", "comic-downloads") }
