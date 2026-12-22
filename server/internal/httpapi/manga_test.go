package httpapi

import (
	"archive/zip"
	"bytes"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"monterrey/server/internal/freecomics"
)

// fakeSites answers for the sites the Manga page fetches from.
type fakeSites struct {
	mu    sync.Mutex
	files map[string][]byte
	asked []string
}

func (f *fakeSites) RoundTrip(r *http.Request) (*http.Response, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.asked = append(f.asked, r.URL.String())
	data, ok := f.files[r.URL.String()]
	status := http.StatusOK
	if !ok {
		status = http.StatusNotFound
	}
	return &http.Response{StatusCode: status, Header: http.Header{}, Body: io.NopCloser(bytes.NewReader(data)), Request: r}, nil
}

func (f *fakeSites) set(url string, data []byte) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.files[url] = data
}

func jpegOf(t *testing.T, w, h int, shade uint8) []byte {
	t.Helper()
	im := image.NewGray(image.Rect(0, 0, w, h))
	for i := range im.Pix {
		im.Pix[i] = shade + uint8(i%7)
	}
	im.SetGray(0, 0, color.Gray{shade})
	var b bytes.Buffer
	if err := jpeg.Encode(&b, im, nil); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

func waitFor(t *testing.T, done func() bool) {
	t.Helper()
	for range 500 {
		if done() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("waited too long")
}

// restart serves the same library again, as after the server was stopped.
func (a *testApp) restart(configure func(*Options)) *testApp {
	opts := Options{Logger: slog.New(slog.DiscardHandler), Store: a.st, Scanner: a.sc, DataDir: a.t.TempDir(), warmer: newPageWarmer()}
	configure(&opts)
	srv := httptest.NewServer(New(opts))
	a.t.Cleanup(srv.Close)
	return &testApp{a.t, srv, a.st, a.sc}
}

type comicsPage struct {
	CanDownload bool
	Shelves     []freeShelf
}

func (p comicsPage) item(t *testing.T, id string) freeComic {
	t.Helper()
	for _, s := range p.Shelves {
		for _, i := range s.Items {
			if i.ID == id {
				return i
			}
		}
	}
	t.Fatalf("%s isn't on the page", id)
	return freeComic{}
}

const episodes = "https://www.peppercarrot.com/0_sources/"

func TestFreeComicsDownloadIntoUploads(t *testing.T) {
	sites := &fakeSites{files: map[string][]byte{}}
	sites.set(episodes+"episodes.json", []byte(`[
		{"name": "ep01_Potion-of-Flight", "total_pages": 3, "translated_languages": ["en", "fr"]},
		{"name": "ep02_Pas-Encore", "total_pages": 3, "translated_languages": ["fr"]},
		{"name": "../ep03_Sneaky", "total_pages": 3, "translated_languages": ["en"]}]`))
	first := episodes + "ep01_Potion-of-Flight/hi-res/en_Pepper-and-Carrot_by-David-Revoy_E01"
	sites.set(first+".jpg", jpegOf(t, 60, 80, 10))
	sites.set(first+"P00.jpg", jpegOf(t, 60, 20, 20))
	sites.set(first+"P01.jpg", jpegOf(t, 60, 90, 30))
	sites.set(first+"P02.jpg", jpegOf(t, 60, 2, 40)) // a blank strip
	uploads := t.TempDir()
	app := newAppWithUploadDir(t, false, nil, uploads, func(o *Options) { o.FreeComics = &http.Client{Transport: sites} })
	admin := app.setupAdmin()
	admin.json("POST", "/api/admin/users", map[string]string{"username": "reader", "password": pw}, 201, nil)
	reader := app.device("reader", pw)

	var page comicsPage
	reader.json("GET", "/api/comics", nil, 200, &page)
	if page.CanDownload || len(page.Shelves) != 2 || len(page.Shelves[0].Items) != 1 || !page.Shelves[0].Followable {
		t.Fatalf("reader's page: %+v", page)
	}
	for _, s := range page.Shelves {
		if s.Licence.Name == "" || !strings.HasPrefix(s.Licence.URL, "https://creativecommons.org/") {
			t.Errorf("%s has no licence", s.ID)
		}
	}
	const id = "pepper-and-carrot-1"
	reader.json("POST", "/api/comics/download", map[string]string{"id": id}, 403, nil)
	admin.json("POST", "/api/comics/download", map[string]string{"id": "little-nemo-2"}, 404, nil)

	wait := func(id string) freeComic {
		t.Helper()
		var item freeComic
		waitFor(t, func() bool {
			page = comicsPage{}
			admin.json("GET", "/api/comics", nil, 200, &page)
			item = page.item(t, id)
			return item.State != "downloading"
		})
		return item
	}
	// The third page is missing, so nothing is kept.
	admin.json("POST", "/api/comics/download", map[string]string{"id": id}, 202, nil)
	if got := wait(id); got.State != "failed" || got.Error == "" || got.BookID != "" {
		t.Fatalf("a missing page: %+v", got)
	}
	sites.set(first+"P03.jpg", jpegOf(t, 60, 90, 50))
	admin.json("POST", "/api/comics/download", map[string]string{"id": id}, 202, nil)
	got := wait(id)
	if got.BookID == "" || got.State != "" || !page.CanDownload {
		t.Fatalf("downloaded: %+v", got)
	}
	var book struct {
		Title, Description, Series string
		PageCount                  int
		File                       struct{ Library string }
	}
	reader.json("GET", "/api/books/"+got.BookID, nil, 200, &book)
	if book.Title != "Pepper&Carrot #1: Potion of Flight" || book.Series != "Pepper&Carrot" || book.File.Library != "Uploads" || book.PageCount != 4 ||
		!strings.Contains(book.Description, "David Revoy") || !strings.Contains(book.Description, "CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/)") {
		t.Fatalf("the book: %+v", book)
	}

	// Following marks only issues that come later.
	reader.json("POST", "/api/comics/follow", map[string]any{"id": "early-comics", "follow": true}, 404, nil)
	reader.json("POST", "/api/comics/follow", map[string]any{"id": "pepper-and-carrot", "follow": true}, 200, &page)
	if !page.Shelves[0].Followed || page.item(t, id).New {
		t.Fatalf("followed: %+v", page.Shelves[0])
	}
}

func TestNewIssuesOfFollowedComics(t *testing.T) {
	st := newApp(t, false, nil)
	st.setupAdmin()
	sites := &fakeSites{files: map[string][]byte{}}
	index := func(n int) {
		var all []map[string]any
		for i := 1; i <= n; i++ {
			all = append(all, map[string]any{"name": fmt.Sprintf("ep%02d_Story", i), "total_pages": 2, "translated_languages": []string{"en"}})
		}
		data, _ := json.Marshal(all)
		sites.set(episodes+"episodes.json", data)
	}
	index(2)
	// Each app has its own copy of the index, so a restart stands in for an hour.
	client := &http.Client{Transport: sites}
	serve := func(method, path string, body any) comicsPage {
		t.Helper()
		app := st.restart(func(o *Options) { o.FreeComics = client })
		var page comicsPage
		app.device("ada", pw).json(method, path, body, 200, &page)
		return page
	}
	serve("POST", "/api/comics/follow", map[string]any{"id": "pepper-and-carrot", "follow": true})
	index(3)
	page := serve("GET", "/api/comics", nil)
	if s := page.Shelves[0]; len(s.Items) != 3 || s.Items[0].Number != 3 || !s.Items[0].New || s.Items[1].New {
		t.Fatalf("a new issue: %+v", s.Items)
	}
	page = serve("POST", "/api/comics/follow", map[string]any{"id": "pepper-and-carrot", "follow": true})
	if page.Shelves[0].Items[0].New {
		t.Fatal("still new after it was marked seen")
	}
	sites.files = map[string][]byte{}
	page = serve("GET", "/api/comics", nil)
	if s := page.Shelves[0]; !s.Unavailable || len(s.Items) != 0 || len(page.Shelves[1].Items) == 0 {
		t.Fatalf("the site is down: %+v", s)
	}
	page = serve("POST", "/api/comics/follow", map[string]any{"id": "pepper-and-carrot", "follow": false})
	if page.Shelves[0].Followed {
		t.Fatal("still followed")
	}
}

// A file on the list is kept only when it is the one that was checked.
func TestFreeComicFilesAreChecked(t *testing.T) {
	var cbz bytes.Buffer
	z := zip.NewWriter(&cbz)
	for name, data := range map[string][]byte{"__MACOSX/._1.jpeg": []byte("x"), "1.jpeg": jpegOf(t, 40, 60, 1), "2.jpeg": jpegOf(t, 40, 60, 90)} {
		w, _ := z.Create(name)
		_, _ = w.Write(data)
	}
	z.Close()
	sum := md5.Sum(cbz.Bytes())
	sites := &fakeSites{files: map[string][]byte{"https://archive.org/download/x/x.cbz": cbz.Bytes()}}
	lib := freecomics.New(t.TempDir(), &http.Client{Transport: sites})
	item := *lib.Shelf("early-comics").Items[0]
	item.URL, item.Size, item.MD5 = "https://archive.org/download/x/x.cbz", int64(cbz.Len()), hex.EncodeToString(sum[:])
	dir := t.TempDir()
	path, err := lib.Download(t.Context(), &item, dir)
	if err != nil {
		t.Fatal(err)
	}
	r, err := zip.OpenReader(path)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	var names []string
	for _, f := range r.File {
		names = append(names, f.Name)
	}
	if len(names) != 3 || names[2] != "ComicInfo.xml" || strings.Contains(strings.Join(names, " "), "MACOSX") {
		t.Fatalf("pages: %v", names)
	}
	item.MD5 = strings.Repeat("0", 32)
	if _, err := lib.Download(t.Context(), &item, t.TempDir()); err != freecomics.ErrChanged {
		t.Fatalf("a changed file: %v", err)
	}
	if left, _ := os.ReadDir(dir); len(left) != 1 || left[0].Name() != filepath.Base(path) {
		t.Fatalf("left behind: %v", left)
	}
}

func TestMangaPage(t *testing.T) {
	sites := &fakeSites{files: map[string][]byte{}}
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) { o.FreeComics = &http.Client{Transport: sites} })
	admin := app.setupAdmin()
	type listing struct {
		Country   string
		Countries []string
		Follows   []int64
		Services  []struct {
			Name      string
			Available bool
		}
		Series []struct {
			ID       int64
			Title    string
			Services []string
			Links    map[string]string
			Followed bool
		}
	}
	var page listing
	admin.json("GET", "/api/manga", nil, 200, &page)
	if len(page.Series) < 40 || len(page.Services) < 5 || len(page.Countries) == 0 {
		t.Fatalf("the list: %d series, %d services", len(page.Series), len(page.Services))
	}
	var onePiece int64
	for _, s := range page.Series {
		if s.Title == "One Piece" {
			onePiece = s.ID
		}
		for _, name := range s.Services {
			if !strings.HasPrefix(s.Links[name], "https://") {
				t.Errorf("%s on %s has no link", s.Title, name)
			}
		}
	}
	admin.json("POST", "/api/manga/country", map[string]string{"country": "fr"}, 400, nil)
	admin.json("POST", "/api/manga/country", map[string]string{"country": "FR"}, 200, &page)
	admin.json("POST", "/api/manga/follow", map[string]any{"id": 1, "follow": true}, 404, nil)
	admin.json("POST", "/api/manga/follow", map[string]any{"id": onePiece, "follow": true}, 200, nil)
	page = listing{}
	admin.json("GET", "/api/manga", nil, 200, &page)
	if page.Country != "FR" || len(page.Follows) != 1 || page.Follows[0] != onePiece {
		t.Fatalf("kept: %s %v", page.Country, page.Follows)
	}
	for _, s := range page.Series {
		if s.ID == onePiece && (!s.Followed || len(s.Services) != 1 || s.Services[0] != "MANGA Plus") {
			t.Fatalf("One Piece in France: %+v", s)
		}
	}
	// Covers come from AniList, once.
	free := freecomics.New(t.TempDir(), nil)
	sites.set(free.Manga.Find(onePiece).Cover, jpegOf(t, 40, 60, 5))
	for range 2 {
		if res, _ := admin.request("GET", fmt.Sprintf("/api/manga/cover/%d", onePiece), nil, ""); res.StatusCode != 200 {
			t.Fatalf("cover: %d", res.StatusCode)
		}
	}
	if len(sites.asked) != 1 {
		t.Fatalf("asked %v", sites.asked)
	}
	admin.json("GET", "/api/manga/cover/1", nil, 404, nil)
	admin.json("POST", "/api/comics/download", map[string]string{"id": "seaman-si"}, 404, nil)
}
