package freecomics

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/xml"
	"errors"
	"fmt"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const (
	indexFresh = time.Hour
	indexRetry = time.Minute
	maxIndex   = 1 << 20
	maxCover   = 3 << 20
	maxPage    = 40 << 20
	maxEpisode = 400 << 20
)

var (
	ErrUnknown     = errors.New("that comic isn't on the Manga page")
	ErrUnreachable = errors.New("the site that offers this couldn't be reached; try again later")
	ErrChanged     = errors.New("the file on the site isn't the one that was checked, so it wasn't kept")
)

// Library answers for the lists and fetches from their sites. It asks a site for
// something only when a reader opens the page or downloads a comic.
type Library struct {
	Manga   *Manga
	Shelves []*Shelf

	client *http.Client
	covers string // the folder covers are kept in

	mu      sync.Mutex
	indexes map[string]*index
}

type index struct {
	mu    sync.Mutex
	items []*Item
	next  time.Time
	err   error
}

// New reads the built-in lists. Covers are kept in dir. client may be nil.
func New(dir string, client *http.Client) *Library {
	manga, err := parseManga(mangaJSON)
	if err != nil {
		panic(err) // the lists are built in, and checked by the tests
	}
	shelves, err := parseComics(comicsJSON)
	if err != nil {
		panic(err)
	}
	if client == nil {
		client = &http.Client{}
	}
	own := *client
	own.CheckRedirect = func(r *http.Request, via []*http.Request) error {
		if len(via) > 5 || !sameSite(r.URL, via[0].URL) {
			return errors.New("sent to another site")
		}
		return nil
	}
	return &Library{Manga: manga, Shelves: shelves, client: &own, covers: dir, indexes: map[string]*index{}}
}

// sameSite allows the Internet Archive's storage servers (ia800000.us.archive.org)
// after archive.org, and www before a name.
func sameSite(to, from *url.URL) bool {
	site := strings.TrimPrefix(from.Hostname(), "www.")
	return to.Scheme == "https" && (to.Hostname() == site || strings.HasSuffix(to.Hostname(), "."+site))
}

// Shelf returns the shelf with an id, or nil.
func (l *Library) Shelf(id string) *Shelf {
	for _, s := range l.Shelves {
		if s.ID == id {
			return s
		}
	}
	return nil
}

// Items is a shelf's comics. For a series that is still published it reads the
// site's index, at most once an hour, and keeps the last one that worked: err is set
// when this one couldn't be read, with or without older items.
func (l *Library) Items(ctx context.Context, shelf *Shelf) ([]*Item, error) {
	if shelf.Episodes == "" {
		return shelf.Items, nil
	}
	l.mu.Lock()
	ix := l.indexes[shelf.ID]
	if ix == nil {
		ix = &index{}
		l.indexes[shelf.ID] = ix
	}
	l.mu.Unlock()
	ix.mu.Lock()
	defer ix.mu.Unlock()
	if time.Now().Before(ix.next) {
		return ix.items, ix.err
	}
	// Not the reader's context: leaving the page mustn't count as a failure.
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 12*time.Second)
	defer cancel()
	data, err := l.get(ctx, shelf.Episodes+"episodes.json", maxIndex)
	var items []*Item
	if err == nil {
		items, err = parseEpisodes(shelf, data)
	}
	if err != nil {
		ix.next, ix.err = time.Now().Add(indexRetry), ErrUnreachable
		return ix.items, ix.err
	}
	ix.items, ix.err, ix.next = items, nil, time.Now().Add(indexFresh)
	return items, nil
}

// Item finds a comic by id.
func (l *Library) Item(ctx context.Context, id string) (*Item, error) {
	for _, shelf := range l.Shelves {
		if shelf.Episodes != "" && !strings.HasPrefix(id, shelf.ID+"-") {
			continue
		}
		items, err := l.Items(ctx, shelf)
		for _, item := range items {
			if item.ID == id {
				return item, nil
			}
		}
		if err != nil {
			return nil, err
		}
	}
	return nil, ErrUnknown
}

// MangaCover and ComicCover return a cover, from the folder or its site.
func (l *Library) MangaCover(ctx context.Context, id int64) ([]byte, error) {
	s := l.Manga.Find(id)
	if s == nil || !strings.HasPrefix(s.Cover, coverPrefix) {
		return nil, ErrUnknown
	}
	return l.cover(ctx, fmt.Sprintf("manga-%d", id), s.Cover)
}

func (l *Library) ComicCover(ctx context.Context, id string) ([]byte, error) {
	item, err := l.Item(ctx, id)
	if err != nil {
		return nil, err
	}
	address := item.pageURL("low-res", -1, "jpg")
	if item.folder == "" {
		_, ident, _ := strings.Cut(item.Page, "/details/")
		address = "https://archive.org/services/img/" + url.PathEscape(ident)
	}
	return l.cover(ctx, "comic-"+item.ID, address)
}

func (l *Library) cover(ctx context.Context, name, address string) ([]byte, error) {
	file := filepath.Join(l.covers, name)
	if data, err := os.ReadFile(file); err == nil {
		return data, nil
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	data, err := l.get(ctx, address, maxCover)
	if err != nil {
		return nil, err
	}
	if !strings.HasPrefix(http.DetectContentType(data), "image/") {
		return nil, ErrUnreachable
	}
	// Keeping it is a convenience: a full disk still shows the cover.
	if os.MkdirAll(l.covers, 0o755) == nil {
		if tmp, err := os.CreateTemp(l.covers, ".cover-"); err == nil {
			_, werr := tmp.Write(data)
			if errors.Join(werr, tmp.Close()) != nil || os.Rename(tmp.Name(), file) != nil {
				os.Remove(tmp.Name())
			}
		}
	}
	return data, nil
}

// errGone is a page that isn't there, as opposed to a site that isn't answering.
var errGone = errors.New("not found")

func (l *Library) open(ctx context.Context, address string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "Cafe (self-hosted reader)")
	res, err := l.client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("%w (%w)", ErrUnreachable, err)
	}
	if res.StatusCode != http.StatusOK {
		res.Body.Close()
		if res.StatusCode == http.StatusNotFound {
			return nil, errGone
		}
		return nil, fmt.Errorf("%w (status %d)", ErrUnreachable, res.StatusCode)
	}
	return res, nil
}

func (l *Library) get(ctx context.Context, address string, limit int64) ([]byte, error) {
	res, err := l.open(ctx, address)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	data, err := io.ReadAll(io.LimitReader(res.Body, limit+1))
	if err != nil {
		return nil, fmt.Errorf("%w (%w)", ErrUnreachable, err)
	}
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("%w (more than %d bytes)", ErrChanged, limit)
	}
	return data, nil
}

// Room is about how much disk space a download needs while it is made.
func (i *Item) Room() int64 {
	if i.folder != "" {
		return int64(i.last+2) * 4 << 20
	}
	return i.Size * 2
}

// Download writes the comic to a new file in dir and returns its path. A comic
// archive also gets a ComicInfo.xml with its title, author, source and licence.
func (l *Library) Download(ctx context.Context, item *Item, dir string) (string, error) {
	path := filepath.Join(dir, "download"+filepath.Ext(item.File))
	if item.folder != "" {
		return path, l.episode(ctx, item, path)
	}
	raw := filepath.Join(dir, "raw")
	if err := l.file(ctx, item, raw); err != nil {
		return "", err
	}
	if filepath.Ext(item.File) != ".cbz" {
		return path, os.Rename(raw, path)
	}
	defer os.Remove(raw)
	return path, item.label(raw, path)
}

func (l *Library) file(ctx context.Context, item *Item, path string) error {
	res, err := l.open(ctx, item.URL)
	if err != nil {
		return errors.Join(ErrUnreachable, err)
	}
	defer res.Body.Close()
	out, err := os.Create(path)
	if err != nil {
		return err
	}
	sum := md5.New()
	body := &source{r: io.LimitReader(res.Body, item.Size+1)}
	n, err := io.Copy(io.MultiWriter(out, sum), body)
	if err := errors.Join(err, out.Close()); err != nil {
		if body.failed {
			return fmt.Errorf("%w (%w)", ErrUnreachable, err)
		}
		return err
	}
	if n != item.Size || hex.EncodeToString(sum.Sum(nil)) != item.MD5 {
		return ErrChanged
	}
	return nil
}

// source remembers whether reading failed, to tell a lost connection from a full disk.
type source struct {
	r      io.Reader
	failed bool
}

func (s *source) Read(p []byte) (int, error) {
	n, err := s.r.Read(p)
	if err != nil && err != io.EOF {
		s.failed = true
	}
	return n, err
}

// label copies the archive's pages, without macOS's own files, and adds ComicInfo.xml.
func (i *Item) label(from, to string) error {
	in, err := zip.OpenReader(from)
	if err != nil {
		return ErrChanged
	}
	defer in.Close()
	return writeZip(to, func(z *zip.Writer) error {
		for _, f := range in.File {
			if strings.HasPrefix(f.Name, "__MACOSX/") || strings.EqualFold(filepath.Base(f.Name), "ComicInfo.xml") {
				continue
			}
			if err := z.Copy(f); err != nil {
				return err
			}
		}
		return i.writeInfo(z)
	})
}

// pageURL is where the site's API documentation says a page is; page -1 is the cover.
func (i *Item) pageURL(size string, page int, ext string) string {
	name := fmt.Sprintf("en_Pepper-and-Carrot_by-David-Revoy_E%02d", i.Number)
	if page >= 0 {
		name += fmt.Sprintf("P%02d", page)
	}
	return i.shelf.Episodes + i.folder + "/" + size + "/" + name + "." + ext
}

// episode fetches the cover and each page in turn, one request at a time.
func (l *Library) episode(ctx context.Context, item *Item, path string) error {
	return writeZip(path, func(z *zip.Writer) error {
		var total int
		for page := -1; page <= item.last; page++ {
			data, ext := []byte(nil), ""
			for _, ext = range []string{"jpg", "gif"} {
				var err error
				if data, err = l.get(ctx, item.pageURL("hi-res", page, ext), maxPage); err == nil {
					break
				} else if !errors.Is(err, errGone) {
					return err
				}
			}
			size, _, err := image.DecodeConfig(bytes.NewReader(data))
			if err != nil {
				return ErrChanged // a missing page would leave a hole in the story
			}
			if size.Height*10 < size.Width {
				continue // a blank strip that spaces the pages out on the site
			}
			if total += len(data); total > maxEpisode {
				return ErrChanged
			}
			w, err := z.CreateHeader(&zip.FileHeader{Name: fmt.Sprintf("%03d.%s", page+1, ext), Method: zip.Store})
			if err != nil {
				return err
			}
			if _, err := w.Write(data); err != nil {
				return err
			}
		}
		return item.writeInfo(z)
	})
}

func writeZip(path string, fill func(*zip.Writer) error) error {
	out, err := os.Create(path)
	if err != nil {
		return err
	}
	z := zip.NewWriter(out)
	if err := fill(z); err != nil {
		out.Close()
		return err
	}
	return errors.Join(z.Close(), out.Close())
}

// writeInfo adds the comic's details. The licence asks for the author, the source
// and the licence to stay with the work, so they go in its description.
func (i *Item) writeInfo(z *zip.Writer) error {
	info := struct {
		XMLName xml.Name `xml:"ComicInfo"`
		Title   string
		Series  string `xml:",omitempty"`
		Number  int    `xml:",omitempty"`
		Summary string
		Year    int `xml:",omitempty"`
		Writer  string
		Web     string
		Lang    string `xml:"LanguageISO"`
		Manga   string
	}{
		Title: i.Title, Number: i.Number, Year: i.Year, Writer: i.Author, Web: i.Page, Lang: "en", Manga: "No",
		Summary: fmt.Sprintf("By %s. From %s. Licence: %s (%s).", i.Author, i.shelf.Source, i.shelf.Licence.Name, i.shelf.Licence.URL),
	}
	if i.folder != "" {
		info.Series = i.shelf.Title
	}
	data, err := xml.MarshalIndent(info, "", "  ")
	if err != nil {
		return err
	}
	w, err := z.Create("ComicInfo.xml")
	if err != nil {
		return err
	}
	_, err = w.Write(append([]byte(xml.Header), data...))
	return err
}
