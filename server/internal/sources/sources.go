// Package sources looks up books' details online (backlog B10.10): Open Library for
// books, AniList for manga and ComicVine for comics. Each is off until an admin turns it
// on, and nothing is sent to one before that.
package sources

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Match is what a source says about a book. Fields it doesn't know are left out.
type Match struct {
	ID          string   `json:"id"`
	Title       string   `json:"title"`
	Series      string   `json:"series,omitempty"`
	Number      string   `json:"number,omitempty"`
	Year        int      `json:"year,omitempty"`
	Month       int      `json:"month,omitempty"`
	Publisher   string   `json:"publisher,omitempty"`
	Description string   `json:"description,omitempty"`
	Authors     []string `json:"authors,omitempty"` // writers, for a comic
	Artists     []string `json:"artists,omitempty"`
	Genres      []string `json:"genres,omitempty"`
	Tags        []string `json:"tags,omitempty"`
	Characters  []string `json:"characters,omitempty"`
	Page        string   `json:"page"` // its page on the source, for people
	HasCover    bool     `json:"hasCover"`
	cover       string
}

// Source is a place to look books up.
type Source struct {
	Name     string `json:"name"`
	Title    string `json:"title"`
	For      string `json:"for"`      // what it knows
	Receives string `json:"receives"` // what it's sent, for people
	NeedsKey bool   `json:"needsKey"`
	Site     string `json:"site"`
	search   func(c *Client, ctx context.Context, key, query string) ([]Match, error)
	match    func(c *Client, ctx context.Context, key, id string) (*Match, error)
}

// hosts are where the sources' answers and covers come from.
var hosts = []string{"openlibrary.org", "archive.org", "anilist.co", "comicvine.gamespot.com"}

// All are the sources there are.
var All = []Source{
	{Name: "openlibrary", Title: "Open Library", For: "Books", Site: "https://openlibrary.org",
		Receives: "Open Library, run by the Internet Archive, receives the words you search for and this server's internet address.",
		search:   searchOpenLibrary, match: matchOpenLibrary},
	{Name: "anilist", Title: "AniList", For: "Manga", Site: "https://anilist.co",
		Receives: "AniList receives the words you search for and this server's internet address.",
		search:   searchAniList, match: matchAniList},
	{Name: "comicvine", Title: "ComicVine", For: "Comics", Site: "https://comicvine.gamespot.com/api/", NeedsKey: true,
		Receives: "ComicVine receives the words you search for, your ComicVine key and this server's internet address.",
		search:   searchComicVine, match: matchComicVine},
}

// Find returns a source by name, or nil.
func Find(name string) *Source {
	if i := slices.IndexFunc(All, func(s Source) bool { return s.Name == name }); i >= 0 {
		return &All[i]
	}
	return nil
}

// ErrUnknown means a source has no such book.
var ErrUnknown = errors.New("the source has nothing by that id")

// ErrRefused means a source didn't accept the admin's key.
var ErrRefused = errors.New("the source refused the key")

// Client asks sources, over HTTPS and only at their own hosts.
type Client struct{ http *http.Client }

// New makes a client. base is nil outside tests.
func New(base *http.Client) *Client {
	c := http.Client{}
	if base != nil {
		c = *base
	}
	c.Timeout = 20 * time.Second
	c.CheckRedirect = func(r *http.Request, via []*http.Request) error {
		if len(via) > 5 || !allowed(r.URL) {
			return errors.New("the source sent the request somewhere else")
		}
		return nil
	}
	return &Client{&c}
}

func allowed(u *url.URL) bool {
	if u.Scheme != "https" || u.Port() != "" && u.Port() != "443" {
		return false
	}
	return slices.ContainsFunc(hosts, func(h string) bool { return u.Hostname() == h || strings.HasSuffix(u.Hostname(), "."+h) })
}

const maxAnswer = 20 << 20

func (c *Client) do(ctx context.Context, method, address string, body []byte) ([]byte, error) {
	r, err := http.NewRequestWithContext(ctx, method, address, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	if !allowed(r.URL) {
		return nil, errors.New("not an address of the source")
	}
	r.Header.Set("User-Agent", "Cafe (self-hosted reader)")
	if body != nil {
		r.Header.Set("Content-Type", "application/json")
	}
	res, err := c.http.Do(r)
	if err != nil {
		var u *url.Error // its text has the address, and with it a key
		if errors.As(err, &u) {
			err = u.Err
		}
		return nil, err
	}
	defer res.Body.Close()
	switch {
	case res.StatusCode == http.StatusUnauthorized || res.StatusCode == http.StatusForbidden:
		return nil, ErrRefused
	case res.StatusCode == http.StatusNotFound:
		return nil, ErrUnknown
	case res.StatusCode != http.StatusOK:
		return nil, fmt.Errorf("the source answered %d", res.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(res.Body, maxAnswer+1))
	if err == nil && len(data) > maxAnswer {
		err = errors.New("the source sent too much")
	}
	return data, err
}

func (c *Client) json(ctx context.Context, method, address string, body []byte, dst any) error {
	data, err := c.do(ctx, method, address, body)
	if err != nil {
		return err
	}
	if err := json.Unmarshal(data, dst); err != nil {
		return errors.New("the source sent something this server doesn't understand")
	}
	return nil
}

// Search looks for books by the words a person typed.
func (c *Client) Search(ctx context.Context, s *Source, key, query string) ([]Match, error) {
	return s.search(c, ctx, key, query)
}

// Match returns all a source knows about one of its books.
func (c *Client) Match(ctx context.Context, s *Source, key, id string) (*Match, error) {
	return s.match(c, ctx, key, id)
}

// Cover fetches a match's cover.
func (c *Client) Cover(ctx context.Context, m *Match) ([]byte, error) {
	if m.cover == "" {
		return nil, ErrUnknown
	}
	return c.do(ctx, http.MethodGet, m.cover, nil)
}

func clean(m Match) Match {
	m.HasCover = m.cover != ""
	m.Description = plain(m.Description)
	return m
}

var (
	breaks = regexp.MustCompile(`(?i)<br\s*/?>|</p>|</li>|</h\d>`)
	tags   = regexp.MustCompile(`<[^>]*>`)
	blank  = regexp.MustCompile(`\n{3,}`)
)

// plain turns a source's HTML into text.
func plain(s string) string {
	s = html.UnescapeString(tags.ReplaceAllString(breaks.ReplaceAllString(strings.ReplaceAll(s, "\r", ""), "\n"), ""))
	return strings.TrimSpace(blank.ReplaceAllString(s, "\n\n"))
}

func firstOf(list []string, n int) []string { return list[:min(len(list), n)] }

// --- Open Library -------------------------------------------------------------------------

var workID = regexp.MustCompile(`^OL\d+W$`)

type openLibraryBook struct {
	Key       string   `json:"key"`
	Title     string   `json:"title"`
	Subtitle  string   `json:"subtitle"`
	Authors   []string `json:"author_name"`
	Year      int      `json:"first_publish_year"`
	Publisher []string `json:"publisher"`
	Subjects  []string `json:"subject"`
	Cover     int64    `json:"cover_i"`
}

func (c *Client) openLibrary(ctx context.Context, q url.Values, limit int) ([]Match, error) {
	q.Set("fields", "key,title,subtitle,author_name,first_publish_year,publisher,subject,cover_i")
	q.Set("limit", strconv.Itoa(limit))
	var answer struct {
		Docs []openLibraryBook `json:"docs"`
	}
	if err := c.json(ctx, http.MethodGet, "https://openlibrary.org/search.json?"+q.Encode(), nil, &answer); err != nil {
		return nil, err
	}
	out := []Match{}
	for _, d := range answer.Docs {
		m := Match{ID: strings.TrimPrefix(d.Key, "/works/"), Title: d.Title, Year: d.Year, Authors: d.Authors, Tags: firstOf(d.Subjects, 12)}
		if !workID.MatchString(m.ID) {
			continue
		}
		if d.Subtitle != "" {
			m.Title += ": " + d.Subtitle
		}
		if len(d.Publisher) == 1 { // a work has many editions, and none of them is this one
			m.Publisher = d.Publisher[0]
		}
		if d.Cover > 0 {
			m.cover = fmt.Sprintf("https://covers.openlibrary.org/b/id/%d-L.jpg", d.Cover)
		}
		m.Page = "https://openlibrary.org/works/" + m.ID
		out = append(out, clean(m))
	}
	return out, nil
}

func searchOpenLibrary(c *Client, ctx context.Context, _, query string) ([]Match, error) {
	return c.openLibrary(ctx, url.Values{"q": {query}}, 10)
}

func matchOpenLibrary(c *Client, ctx context.Context, _, id string) (*Match, error) {
	if !workID.MatchString(id) {
		return nil, ErrUnknown
	}
	found, err := c.openLibrary(ctx, url.Values{"q": {"key:/works/" + id}}, 1)
	if err != nil {
		return nil, err
	}
	if len(found) == 0 {
		return nil, ErrUnknown
	}
	var work struct {
		Description json.RawMessage `json:"description"`
	}
	if err := c.json(ctx, http.MethodGet, "https://openlibrary.org/works/"+id+".json", nil, &work); err == nil && len(work.Description) > 0 {
		var text string
		var typed struct {
			Value string `json:"value"`
		}
		if json.Unmarshal(work.Description, &text) != nil && json.Unmarshal(work.Description, &typed) == nil {
			text = typed.Value
		}
		found[0].Description = plain(text)
	}
	return &found[0], nil
}

// --- AniList ------------------------------------------------------------------------------

const aniListFields = `id siteUrl title { romaji english } startDate { year } description(asHtml: false) genres
	tags { name rank isMediaSpoiler } coverImage { extraLarge } staff(perPage: 12, sort: RELEVANCE) { edges { role node { name { full } } } }`

type aniListMedia struct {
	ID    int64  `json:"id"`
	Site  string `json:"siteUrl"`
	Title struct {
		Romaji  string `json:"romaji"`
		English string `json:"english"`
	} `json:"title"`
	StartDate struct {
		Year int `json:"year"`
	} `json:"startDate"`
	Description string   `json:"description"`
	Genres      []string `json:"genres"`
	Tags        []struct {
		Name    string `json:"name"`
		Rank    int    `json:"rank"`
		Spoiler bool   `json:"isMediaSpoiler"`
	} `json:"tags"`
	Cover struct {
		Large string `json:"extraLarge"`
	} `json:"coverImage"`
	Staff struct {
		Edges []struct {
			Role string `json:"role"`
			Node struct {
				Name struct {
					Full string `json:"full"`
				} `json:"name"`
			} `json:"node"`
		} `json:"edges"`
	} `json:"staff"`
}

func (c *Client) aniList(ctx context.Context, query string, variables map[string]any) ([]Match, error) {
	body, _ := json.Marshal(map[string]any{"query": query, "variables": variables})
	var answer struct {
		Data struct {
			Page struct {
				Media []aniListMedia `json:"media"`
			} `json:"Page"`
		} `json:"data"`
	}
	if err := c.json(ctx, http.MethodPost, "https://graphql.anilist.co", body, &answer); err != nil {
		return nil, err
	}
	out := []Match{}
	for _, d := range answer.Data.Page.Media {
		m := Match{ID: strconv.FormatInt(d.ID, 10), Title: d.Title.English, Year: d.StartDate.Year, Description: d.Description, Genres: d.Genres,
			Page: d.Site, cover: d.Cover.Large}
		if m.Title == "" {
			m.Title = d.Title.Romaji
		}
		m.Series = m.Title
		for _, t := range d.Tags {
			if !t.Spoiler && t.Rank >= 60 {
				m.Tags = append(m.Tags, t.Name)
			}
		}
		for _, s := range d.Staff.Edges {
			role, name := strings.ToLower(s.Role), s.Node.Name.Full
			if both := strings.HasPrefix(role, "story & art"); both || strings.HasPrefix(role, "story") || strings.HasPrefix(role, "original") {
				m.Authors = append(m.Authors, name)
				if both {
					m.Artists = append(m.Artists, name)
				}
			} else if strings.HasPrefix(role, "art") && !strings.Contains(role, "assist") {
				m.Artists = append(m.Artists, name)
			}
		}
		out = append(out, clean(m))
	}
	return out, nil
}

func searchAniList(c *Client, ctx context.Context, _, query string) ([]Match, error) {
	return c.aniList(ctx, `query ($q: String) { Page(perPage: 10) { media(search: $q, type: MANGA, isAdult: false) { `+aniListFields+` } } }`, map[string]any{"q": query})
}

func matchAniList(c *Client, ctx context.Context, _, id string) (*Match, error) {
	n, err := strconv.ParseInt(id, 10, 64)
	if err != nil {
		return nil, ErrUnknown
	}
	found, err := c.aniList(ctx, `query ($id: Int) { Page(perPage: 1) { media(id: $id, type: MANGA) { `+aniListFields+` } } }`, map[string]any{"id": n})
	if err == nil && len(found) == 0 {
		err = ErrUnknown
	}
	if err != nil {
		return nil, err
	}
	return &found[0], nil
}

// --- ComicVine ----------------------------------------------------------------------------

type comicVineIssue struct {
	ID     int64  `json:"id"`
	Name   string `json:"name"`
	Number string `json:"issue_number"`
	Date   string `json:"cover_date"`
	Text   string `json:"description"`
	Deck   string `json:"deck"`
	Site   string `json:"site_detail_url"`
	Volume struct {
		Name string `json:"name"`
	} `json:"volume"`
	Image struct {
		Super string `json:"super_url"`
	} `json:"image"`
	People []struct {
		Name string `json:"name"`
		Role string `json:"role"`
	} `json:"person_credits"`
	Characters []struct {
		Name string `json:"name"`
	} `json:"character_credits"`
}

func (i comicVineIssue) match() Match {
	m := Match{ID: strconv.FormatInt(i.ID, 10), Title: i.Name, Series: i.Volume.Name, Number: i.Number, Description: i.Text, Page: i.Site, cover: i.Image.Super}
	if m.Description == "" {
		m.Description = i.Deck
	}
	if m.Title == "" {
		m.Title = strings.TrimSpace(i.Volume.Name + " #" + i.Number)
	}
	if t, err := time.Parse(time.DateOnly, i.Date); err == nil {
		m.Year, m.Month = t.Year(), int(t.Month())
	}
	for _, p := range i.People {
		role := strings.ToLower(p.Role)
		if strings.Contains(role, "writer") {
			m.Authors = append(m.Authors, p.Name)
		}
		if strings.Contains(role, "pencil") || strings.Contains(role, "artist") {
			m.Artists = append(m.Artists, p.Name)
		}
	}
	for _, ch := range i.Characters {
		m.Characters = append(m.Characters, ch.Name)
	}
	m.Characters = firstOf(m.Characters, 30)
	return clean(m)
}

func (c *Client) comicVine(ctx context.Context, path, key string, q url.Values, dst any) error {
	q.Set("api_key", key)
	q.Set("format", "json")
	var answer struct {
		Status  int             `json:"status_code"`
		Results json.RawMessage `json:"results"`
	}
	if err := c.json(ctx, http.MethodGet, "https://comicvine.gamespot.com/api/"+path+"/?"+q.Encode(), nil, &answer); err != nil {
		return err
	}
	switch answer.Status {
	case 1:
		return json.Unmarshal(answer.Results, dst)
	case 100:
		return ErrRefused
	case 101:
		return ErrUnknown
	}
	return fmt.Errorf("ComicVine answered with its error %d", answer.Status)
}

func searchComicVine(c *Client, ctx context.Context, key, query string) ([]Match, error) {
	var issues []comicVineIssue
	if err := c.comicVine(ctx, "search", key, url.Values{"query": {query}, "resources": {"issue"}, "limit": {"10"},
		"field_list": {"id,name,issue_number,cover_date,deck,description,site_detail_url,volume,image"}}, &issues); err != nil {
		return nil, err
	}
	out := []Match{}
	for _, i := range issues {
		out = append(out, i.match())
	}
	return out, nil
}

func matchComicVine(c *Client, ctx context.Context, key, id string) (*Match, error) {
	if _, err := strconv.ParseInt(id, 10, 64); err != nil {
		return nil, ErrUnknown
	}
	var issue comicVineIssue
	if err := c.comicVine(ctx, "issue/4000-"+id, key, url.Values{
		"field_list": {"id,name,issue_number,cover_date,deck,description,site_detail_url,volume,image,person_credits,character_credits"}}, &issue); err != nil {
		return nil, err
	}
	m := issue.match()
	return &m, nil
}
