// Package freecomics is the Manga page's two lists (backlog B9.5, B9.6): manga and
// webtoons their publishers let anyone read free, which are only linked to, and
// public-domain or openly licensed comics, which can be downloaded into the library.
//
// Both lists are checked by hand and built in, copied from design/ by
// tools/gen_tokens.dart. Nothing here searches or scrapes a site: a download is one
// published file that must match its size and checksum, or the pages of an episode at
// the addresses in the site's own API documentation.
package freecomics

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"sync"
)

//go:embed manga-free.json
var mangaJSON []byte

//go:embed free-comics.json
var comicsJSON []byte

// coverPrefix is where the manga covers come from, whatever the list says.
const coverPrefix = "https://s4.anilist.co/file/anilistcdn/media/manga/cover/"

// Service is a publisher's own site or app.
type Service struct {
	Name    string   `json:"name"`
	About   string   `json:"about"`
	Home    string   `json:"home"`
	Search  string   `json:"-"`
	Regions []string `json:"regions"`
}

// Offered reports whether the service has free chapters in country ("" = not chosen).
func (s *Service) Offered(country string) bool {
	return s.Regions == nil || country == "" || slices.Contains(s.Regions, country)
}

// Series is a manga or webtoon that Services let anyone read free.
type Series struct {
	ID        int64    `json:"anilistId"`
	Title     string   `json:"title"`
	Publisher string   `json:"publisher"`
	Services  []string `json:"services"`
	URL       string   `json:"url"`
	Keep      *bool    `json:"keep"`
	AniList   string   `json:"anilistUrl"`
	Cover     string   `json:"cover"`
}

// Manga is the list of series to link to.
type Manga struct {
	// Services are in the order they first appear in the series.
	Services []*Service
	Series   []*Series
}

func (m *Manga) service(name string) *Service {
	for _, s := range m.Services {
		if s.Name == name {
			return s
		}
	}
	return nil
}

// Find returns the series with an id, or nil.
func (m *Manga) Find(id int64) *Series {
	for _, s := range m.Series {
		if s.ID == id {
			return s
		}
	}
	return nil
}

// Offered is the series' services with free chapters in country, in the list's order.
func (m *Manga) Offered(s *Series, country string) []string {
	var out []string
	for _, name := range s.Services {
		if m.service(name).Offered(country) {
			out = append(out, name)
		}
	}
	return out
}

// Link is the page to open: the series on that service when the list has it, else
// the service's search for the title, else its front page.
func (m *Manga) Link(s *Series, service string) string {
	info := m.service(service)
	switch {
	case isHTTPS(s.URL):
		return s.URL
	case strings.Contains(info.Search, "{title}"):
		return strings.Replace(info.Search, "{title}", strings.ReplaceAll(url.QueryEscape(s.Title), "+", "%20"), 1)
	default:
		return info.Home
	}
}

func parseManga(data []byte) (*Manga, error) {
	var raw struct {
		Services map[string]struct {
			About, Home string
			Search      *string
			Regions     []string
		}
		Series []*Series
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		return nil, err
	}
	m := &Manga{}
	for _, s := range raw.Series {
		if s.Keep != nil && !*s.Keep || s.ID == 0 {
			continue
		}
		for _, name := range s.Services {
			if m.service(name) != nil {
				continue
			}
			info, ok := raw.Services[name]
			if !ok || !isHTTPS(info.Home) {
				return nil, fmt.Errorf("%s: no service %s", s.Title, name)
			}
			service := &Service{Name: name, About: info.About, Home: info.Home, Regions: info.Regions}
			if info.Search != nil && isHTTPS(*info.Search) {
				service.Search = *info.Search
			}
			m.Services = append(m.Services, service)
		}
		m.Series = append(m.Series, s)
	}
	return m, nil
}

// Licence says what may be done with a comic, and where that is written.
type Licence struct {
	Name string `json:"name"`
	URL  string `json:"url"`
}

// Shelf is a row of comics that share a source and a licence.
type Shelf struct {
	ID      string  `json:"id"`
	Title   string  `json:"title"`
	Author  string  `json:"author"`
	About   string  `json:"about"`
	Page    string  `json:"page"`
	Source  string  `json:"source"`
	Licence Licence `json:"licence"`
	// Episodes, on a series that is still published, is the folder with its
	// episodes.json and pages. Its Items are read from there.
	Episodes string  `json:"episodes"`
	Items    []*Item `json:"items"`
}

// Item is one comic to download.
type Item struct {
	ID     string `json:"id"`
	Title  string `json:"title"`
	Author string `json:"author"`
	Year   int    `json:"year"`
	// Number is the issue's, in a series that is still published.
	Number int    `json:"number"`
	Page   string `json:"page"`
	// File is the name it is saved under, which is also how it's found again.
	File string `json:"file"`

	// A published file, checked by hand.
	URL  string `json:"url"`
	Size int64  `json:"size"`
	MD5  string `json:"md5"`

	// Or an episode: its folder's name, and its last page.
	folder string
	last   int
	shelf  *Shelf
}

func parseComics(data []byte) ([]*Shelf, error) {
	var raw struct{ Shelves []*Shelf }
	if err := json.Unmarshal(data, &raw); err != nil {
		return nil, err
	}
	for _, shelf := range raw.Shelves {
		for _, item := range shelf.Items {
			item.shelf = shelf
		}
	}
	return raw.Shelves, nil
}

// years finds the listed comics by the name each is saved under.
var years = sync.OnceValue(func() map[string]*Item {
	files := map[string]*Item{}
	shelves, err := parseComics(comicsJSON)
	if err != nil {
		return files // New reports it
	}
	for _, shelf := range shelves {
		for _, item := range shelf.Items {
			files[item.File] = item
		}
	}
	return files
})

// YearOf is the year a listed file was published, or 0 for any other file. A scan's own
// date is when it was scanned.
func YearOf(name string, size int64) int {
	if item := years()[name]; item != nil && item.Size == size {
		return item.Year
	}
	return 0
}

var episodeName = regexp.MustCompile(`^ep(\d{2,3})_([A-Za-z0-9-]+)$`)

// parseEpisodes reads the site's index of complete episodes, oldest first
// (peppercarrot.com/en/documentation/130_API.html). An entry that isn't as
// documented is left out.
func parseEpisodes(shelf *Shelf, data []byte) ([]*Item, error) {
	var raw []struct {
		Name      string   `json:"name"`
		Pages     int      `json:"total_pages"`
		Languages []string `json:"translated_languages"`
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		return nil, err
	}
	var items []*Item
	for _, e := range raw {
		name := episodeName.FindStringSubmatch(e.Name)
		if name == nil || e.Pages < 1 || e.Pages > 200 || !slices.Contains(e.Languages, "en") {
			continue
		}
		var number int
		fmt.Sscanf(name[1], "%d", &number)
		title := strings.ReplaceAll(name[2], "-", " ")
		items = append(items, &Item{
			ID: fmt.Sprintf("%s-%d", shelf.ID, number), Title: title, Author: shelf.Author, Number: number, Page: shelf.Page,
			File:   fmt.Sprintf("%s %02d - %s.cbz", shelf.Title, number, title),
			folder: e.Name, last: e.Pages, shelf: shelf,
		})
	}
	if len(items) == 0 {
		return nil, fmt.Errorf("%s lists no episodes", shelf.Source)
	}
	return items, nil
}

func isHTTPS(address string) bool {
	u, err := url.Parse(address)
	return err == nil && u.Scheme == "https" && u.Host != "" && u.User == nil
}
