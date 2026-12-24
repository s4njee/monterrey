package release

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strings"
	"time"

	"monterrey/server/internal/store"
	"monterrey/server/internal/tasks"
)

// Page is where releases are published, and latest is GitHub's description of the newest,
// which is never a candidate or a draft.
const (
	Page   = "https://github.com/s4njee/cafe/releases"
	latest = "https://api.github.com/repos/s4njee/cafe/releases/latest"
)

// Every is how often the server asks.
const Every = 24 * time.Hour

// settings in the database
const (
	settingCheck  = "updates.check"  // "off", or nothing
	settingLatest = "updates.latest" // the Release found last, as JSON
)

// Release is one that was published.
type Release struct {
	Version     string `json:"version"`
	Page        string `json:"page"`
	Notes       string `json:"notes"` // Markdown, breaking changes first
	PublishedAt string `json:"publishedAt,omitempty"`
}

// Checker asks GitHub once a day whether there's a newer release.
type Checker struct {
	Store *store.Store
	Tasks *tasks.Runner
	Log   *slog.Logger
	// Off means MONTERREY_UPDATE_CHECK=false: an admin can't turn it on either.
	Off    bool
	Client *http.Client // nil uses the default
	URL    string       // for tests; "" is GitHub
}

// On reports whether the server asks by itself.
func (c *Checker) On(ctx context.Context) (bool, error) {
	if c.Off {
		return false, nil
	}
	v, err := c.Store.Setting(ctx, settingCheck)
	return v != "off", err
}

// Set turns the daily check on or off. Off also forgets what was found.
func (c *Checker) Set(ctx context.Context, on bool) error {
	if on {
		return c.Store.SetSettings(ctx, map[string]string{settingCheck: ""})
	}
	return c.Store.SetSettings(ctx, map[string]string{settingCheck: "off", settingLatest: ""})
}

// Latest is the release found last, or nil.
func (c *Checker) Latest(ctx context.Context) (*Release, error) {
	v, err := c.Store.Setting(ctx, settingLatest)
	if err != nil || v == "" {
		return nil, err
	}
	var r Release
	if err := json.Unmarshal([]byte(v), &r); err != nil {
		return nil, nil // asked again tomorrow
	}
	return &r, nil
}

// Next is when the server asks next, or false when it doesn't.
func (c *Checker) Next(ctx context.Context) (time.Time, bool) {
	if on, err := c.On(ctx); err != nil || !on {
		return time.Time{}, false
	}
	runs, err := c.Tasks.Last(ctx)
	if err != nil {
		return time.Time{}, false
	}
	last, ok := runs[tasks.Updates]
	if !ok {
		return time.Now(), true
	}
	return time.Unix(last.StartedAt, 0).Add(Every), true
}

// Run asks whenever it's time to, until ctx ends. It doesn't ask before there's an admin,
// who can turn it off.
func (c *Checker) Run(ctx context.Context, check time.Duration) {
	for {
		if next, ok := c.Next(ctx); ok && !next.After(time.Now()) {
			if n, err := c.Store.AdminCount(ctx); err == nil && n > 0 {
				if err := c.Check(ctx); err != nil && ctx.Err() == nil {
					c.Log.Warn("couldn't check for a newer release", "err", err)
				}
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(check):
		}
	}
}

// Check asks now. GitHub learns this server's address and nothing else about it.
func (c *Checker) Check(ctx context.Context) error {
	return c.Tasks.Do(ctx, tasks.Updates, func(func(int, int)) error {
		found, err := c.ask(ctx)
		if err != nil {
			return err
		}
		if on, err := c.On(ctx); err != nil || !on { // turned off meanwhile
			return err
		}
		value := ""
		if found != nil {
			b, err := json.Marshal(found)
			if err != nil {
				return err
			}
			value = string(b)
		}
		return c.Store.SetSettings(ctx, map[string]string{settingLatest: value})
	})
}

// ask returns the newest release, or nil when there is none yet.
func (c *Checker) ask(ctx context.Context) (*Release, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	address := c.URL
	if address == "" {
		address = latest
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", "Cafe (self-hosted reader)")
	client := c.Client
	if client == nil {
		client = http.DefaultClient
	}
	res, err := client.Do(req)
	if err != nil {
		var u *url.Error
		if errors.As(err, &u) {
			err = u.Err
		}
		return nil, fmt.Errorf("GitHub couldn't be reached: %w", err)
	}
	defer res.Body.Close()
	switch res.StatusCode {
	case http.StatusOK:
	case http.StatusNotFound:
		return nil, nil
	default:
		return nil, fmt.Errorf("GitHub answered %d", res.StatusCode)
	}
	var answer struct {
		Tag         string `json:"tag_name"`
		Page        string `json:"html_url"`
		Body        string `json:"body"`
		PublishedAt string `json:"published_at"`
	}
	if err := json.NewDecoder(io.LimitReader(res.Body, 4<<20)).Decode(&answer); err != nil {
		return nil, errors.New("GitHub's answer couldn't be read")
	}
	version := strings.TrimPrefix(answer.Tag, "v")
	if _, ok := Parse(version); !ok {
		return nil, fmt.Errorf("the newest release has no version: %.40q", answer.Tag)
	}
	if !strings.HasPrefix(answer.Page, "https://github.com/") {
		answer.Page = Page
	}
	return &Release{Version: version, Page: answer.Page, Notes: changes(answer.Body), PublishedAt: answer.PublishedAt}, nil
}

// changes is what's new from a release's page, without how to install and check it, which
// come after (tools/release/notes.sh).
func changes(body string) string {
	body = strings.ReplaceAll(body, "\r\n", "\n")
	if i := strings.Index(body, "\n## Install\n"); i >= 0 {
		body = body[:i]
	}
	if rest, ok := strings.CutPrefix(body, "# "); ok { // the version, shown beside it
		_, body, _ = strings.Cut(rest, "\n")
	}
	body = strings.TrimSpace(body)
	if len(body) > 20_000 {
		body = strings.ToValidUTF8(body[:20_000], "") + "…"
	}
	return body
}
