// Package tracker keeps a reader's list on AniList in step with what they finish here
// (backlog B12.8). It's used only with a token the reader gave, for series they chose.
package tracker

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

const api = "https://graphql.anilist.co"

// PinPage is where AniList shows a new token to copy: the redirect address an admin gives
// the client they make there.
const PinPage = "https://anilist.co/api/v2/oauth/pin"

// ConnectPage is where a reader lets the admin's client into their account.
func ConnectPage(client string) string {
	return "https://anilist.co/api/v2/oauth/authorize?" + url.Values{"client_id": {client}, "response_type": {"token"}}.Encode()
}

// ErrRefused means the token no longer works, or never did.
var ErrRefused = errors.New("AniList didn't accept the token")

// ErrUnknown means AniList has no such manga.
var ErrUnknown = errors.New("AniList has no manga by that id")

// Busy is how long AniList asks to be left alone.
type Busy struct{ Wait time.Duration }

func (b Busy) Error() string { return "AniList is busy" }

// Media is a manga or novel on AniList.
type Media struct {
	ID    int    `json:"id"`
	Title string `json:"title"`
	Year  int    `json:"year,omitempty"`
	Kind  string `json:"kind,omitempty"` // MANGA, NOVEL or ONE_SHOT
	Page  string `json:"page"`
}

// Progress is how far the reader is, in whole volumes and chapters.
type Progress struct{ Volumes, Chapters int }

type Client struct{ http *http.Client }

// New makes a client. base is nil outside tests.
func New(base *http.Client) *Client {
	c := http.Client{}
	if base != nil {
		c = *base
	}
	c.Timeout = 20 * time.Second
	c.CheckRedirect = func(*http.Request, []*http.Request) error {
		return errors.New("AniList sent the request somewhere else") // the token isn't for there
	}
	return &Client{&c}
}

func (c *Client) ask(ctx context.Context, token, query string, variables map[string]any, dst any) error {
	body, err := json.Marshal(map[string]any{"query": query, "variables": variables})
	if err != nil {
		return err
	}
	r, err := http.NewRequestWithContext(ctx, http.MethodPost, api, bytes.NewReader(body))
	if err != nil {
		return err
	}
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("Accept", "application/json")
	r.Header.Set("Authorization", "Bearer "+token)
	r.Header.Set("User-Agent", "Cafe (self-hosted reader)")
	res, err := c.http.Do(r)
	if err != nil {
		return err
	}
	defer func() { _ = res.Body.Close() }()
	if res.StatusCode == http.StatusTooManyRequests {
		wait, _ := strconv.Atoi(res.Header.Get("Retry-After"))
		return Busy{time.Duration(min(max(wait, 60), 3600)) * time.Second}
	}
	var answer struct {
		Data   json.RawMessage
		Errors []struct{ Message string }
	}
	data, err := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if err != nil {
		return err
	}
	_ = json.Unmarshal(data, &answer)
	said := ""
	if len(answer.Errors) > 0 {
		said = answer.Errors[0].Message
	}
	switch {
	case res.StatusCode == http.StatusUnauthorized || strings.EqualFold(said, "Invalid token"):
		return ErrRefused
	case res.StatusCode == http.StatusNotFound:
		return ErrUnknown
	case said != "":
		return fmt.Errorf("AniList answered: %.200s", said) // 403 too: that's how it says it's down
	case res.StatusCode != http.StatusOK:
		return fmt.Errorf("AniList answered %d", res.StatusCode)
	}
	return json.Unmarshal(answer.Data, dst)
}

// Who is whose token it is.
func (c *Client) Who(ctx context.Context, token string) (string, error) {
	var data struct{ Viewer struct{ Name string } }
	if err := c.ask(ctx, token, `query { Viewer { name } }`, nil, &data); err != nil {
		return "", err
	}
	if data.Viewer.Name == "" {
		return "", ErrRefused
	}
	return data.Viewer.Name, nil
}

// Expires reads when a token stops working from the token itself, in Unix seconds; 0 when
// it doesn't say.
func Expires(token string) int64 {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return 0
	}
	data, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return 0
	}
	var claims struct {
		Exp float64 `json:"exp"`
	}
	_ = json.Unmarshal(data, &claims)
	return int64(claims.Exp)
}

type medium struct {
	ID        int
	SiteURL   string `json:"siteUrl"`
	Format    string
	Title     struct{ UserPreferred string }
	StartDate struct{ Year int }
	Volumes   int
	Chapters  int
	Entry     *struct {
		Status                    string
		Progress, ProgressVolumes int
	} `json:"mediaListEntry"`
}

func (m medium) media() Media {
	return Media{ID: m.ID, Title: m.Title.UserPreferred, Year: m.StartDate.Year, Kind: m.Format, Page: m.SiteURL}
}

const mediaFields = `id siteUrl format title { userPreferred } startDate { year }`

// Search finds manga and novels by name.
func (c *Client) Search(ctx context.Context, token, name string) ([]Media, error) {
	var data struct{ Page struct{ Media []medium } }
	err := c.ask(ctx, token, `query ($name: String) { Page(perPage: 10) { media(search: $name, type: MANGA) { `+mediaFields+` } } }`,
		map[string]any{"name": name}, &data)
	out := []Media{}
	for _, m := range data.Page.Media {
		out = append(out, m.media())
	}
	return out, err
}

// Find is the manga with this id.
func (c *Client) Find(ctx context.Context, token string, id int) (Media, error) {
	var data struct{ Media *medium }
	if err := c.ask(ctx, token, `query ($id: Int) { Media(id: $id, type: MANGA) { `+mediaFields+` } }`, map[string]any{"id": id}, &data); err != nil {
		return Media{}, err
	}
	if data.Media == nil {
		return Media{}, ErrUnknown
	}
	return data.Media.media(), nil
}

// Update raises the reader's progress on their list to p. It never lowers what's there, and
// leaves an entry they marked completed, or are rereading, as it is.
func (c *Client) Update(ctx context.Context, token string, id int, p Progress) error {
	var data struct{ Media *medium }
	if err := c.ask(ctx, token, `query ($id: Int) { Media(id: $id, type: MANGA) { id volumes chapters mediaListEntry { status progress progressVolumes } } }`,
		map[string]any{"id": id}, &data); err != nil {
		return err
	}
	if data.Media == nil {
		return ErrUnknown
	}
	// Editions differ: a longer one than AniList knows ends where AniList's does.
	if data.Media.Volumes > 0 {
		p.Volumes = min(p.Volumes, data.Media.Volumes)
	}
	if data.Media.Chapters > 0 {
		p.Chapters = min(p.Chapters, data.Media.Chapters)
	}
	set := map[string]any{"id": id, "status": "CURRENT"}
	raised := false
	have := data.Media.Entry
	if have != nil && (have.Status == "COMPLETED" || have.Status == "REPEATING") {
		return nil
	}
	if p.Volumes > 0 && (have == nil || p.Volumes > have.ProgressVolumes) {
		set["volumes"], raised = p.Volumes, true
	}
	if p.Chapters > 0 && (have == nil || p.Chapters > have.Progress) {
		set["chapters"], raised = p.Chapters, true
	}
	if !raised {
		return nil
	}
	if data.Media.Volumes > 0 && p.Volumes == data.Media.Volumes || data.Media.Chapters > 0 && p.Chapters == data.Media.Chapters {
		set["status"] = "COMPLETED"
	}
	var saved struct{ SaveMediaListEntry struct{ ID int } }
	return c.ask(ctx, token, `mutation ($id: Int, $status: MediaListStatus, $volumes: Int, $chapters: Int) {
		SaveMediaListEntry(mediaId: $id, status: $status, progressVolumes: $volumes, progress: $chapters) { id } }`, set, &saved)
}
