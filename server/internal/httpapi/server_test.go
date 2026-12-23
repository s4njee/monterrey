package httpapi

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"image"
	_ "image/jpeg"
	"io"
	"log/slog"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"testing/fstest"
	"time"

	"github.com/gen2brain/avif"

	"monterrey/server/internal/library"
	"monterrey/server/internal/store"
)

type testApp struct {
	t   *testing.T
	srv *httptest.Server
	st  *store.Store
	sc  *library.Scanner
}

func sampleDir(t *testing.T) string {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	dir := filepath.Join(filepath.Dir(file), "../../../tools/sample-library/books")
	if _, err := os.Stat(dir); err != nil {
		t.Skip("sample library not built; run `make sample-library`")
	}
	return dir
}

func newApp(t *testing.T, withBooks bool, web fstest.MapFS) *testApp {
	t.Helper()
	return newAppWithUploadDir(t, withBooks, web, "")
}

func newAppWithUploadDir(t *testing.T, withBooks bool, web fstest.MapFS, uploads string, configure ...func(*Options)) *testApp {
	t.Helper()
	ctx := context.Background()
	libDir := t.TempDir()
	if withBooks {
		src := sampleDir(t)
		for dst, rel := range map[string]string{
			"Middlemarch.epub":      "Books/george-eliot_middlemarch.epub",
			"Persuasion.epub":       "Books/jane-austen_persuasion.epub",
			"Comics/Sample 001.cbz": "Comics/Sample Series/Sample Series 001.cbz",
			"Fixtures/corrupt.epub": "Books/Fixtures/corrupt.epub",
		} {
			data, err := os.ReadFile(filepath.Join(src, rel))
			if err != nil {
				t.Fatal(err)
			}
			_ = os.MkdirAll(filepath.Dir(filepath.Join(libDir, dst)), 0o755)
			if err := os.WriteFile(filepath.Join(libDir, dst), data, 0o644); err != nil {
				t.Fatal(err)
			}
		}
	}
	st, err := store.Open(ctx, ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	libs := []store.EnvLibrary{{Name: "Books", Root: libDir}}
	if uploads != "" {
		libs = append(libs, store.EnvLibrary{Name: "Uploads", Root: uploads})
	}
	ids, err := st.SyncLibraries(ctx, libs)
	if err != nil {
		t.Fatal(err)
	}
	roots := []library.Root{{ID: ids["Books"], Name: "Books", Path: libDir}}
	if uploads != "" {
		roots = append(roots, library.Root{ID: ids["Uploads"], Name: "Uploads", Path: uploads, Writable: true})
	}
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	dataDir := t.TempDir()
	sc := library.NewScanner(st, dataDir, roots, log, 0)
	if withBooks {
		if _, err := sc.Scan(ctx, ids["Books"]); err != nil {
			t.Fatal(err)
		}
	}
	opts := Options{Logger: log, Store: st, Scanner: sc, DataDir: dataDir, warmer: newPageWarmer()}
	// Pages read ahead are written to dataDir: wait for them before it goes.
	t.Cleanup(opts.warmer.wg.Wait)
	if web != nil {
		opts.Web = web
	}
	for _, f := range configure {
		f(&opts)
	}
	srv := httptest.NewServer(New(opts))
	t.Cleanup(srv.Close)
	return &testApp{t, srv, st, sc}
}

// client is a cookie-keeping web client or a bearer-token device client.
type client struct {
	app   *testApp
	http  *http.Client
	token string
	csrf  bool
	// forwardedFor, when set, is sent as X-Forwarded-For (as a reverse proxy would).
	forwardedFor string
}

func (a *testApp) web() *client {
	jar, _ := cookiejar.New(nil)
	return &client{app: a, http: &http.Client{Jar: jar}, csrf: true}
}

func (c *client) do(method, path string, body any) (*http.Response, []byte) {
	c.app.t.Helper()
	if body == nil {
		return c.request(method, path, nil, "")
	}
	data, _ := json.Marshal(body)
	return c.request(method, path, bytes.NewReader(data), "application/json")
}

func (c *client) request(method, path string, r io.Reader, contentType string) (*http.Response, []byte) {
	c.app.t.Helper()
	req, _ := http.NewRequest(method, c.app.srv.URL+path, r)
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	if c.csrf {
		req.Header.Set(csrfHeader, "1")
	}
	if c.forwardedFor != "" {
		req.Header.Set("X-Forwarded-For", c.forwardedFor)
	}
	h := c.http
	if h == nil {
		h = http.DefaultClient
	}
	res, err := h.Do(req)
	if err != nil {
		c.app.t.Fatal(err)
	}
	data, _ := io.ReadAll(res.Body)
	res.Body.Close()
	return res, data
}

func (c *client) json(method, path string, body any, want int, out any) {
	c.app.t.Helper()
	res, data := c.do(method, path, body)
	if res.StatusCode != want {
		c.app.t.Fatalf("%s %s: status %d, want %d: %s", method, path, res.StatusCode, want, data)
	}
	if out != nil {
		if err := json.Unmarshal(data, out); err != nil {
			c.app.t.Fatalf("%s %s: %v: %s", method, path, err, data)
		}
	}
}

const pw = "a long password"

// setupAdmin runs first-run setup with a web client and returns it.
func (a *testApp) setupAdmin() *client {
	c := a.web()
	c.json("POST", "/api/setup", map[string]any{"username": "ada", "password": pw, "client": "web"}, 201, nil)
	return c
}

func (a *testApp) device(username, password string) *client {
	c := &client{app: a}
	var res struct{ Token string }
	c.json("POST", "/api/auth/login", map[string]any{"username": username, "password": password, "client": "device", "deviceName": "Pixel Tablet", "platform": "android"}, 200, &res)
	c.token = res.Token
	return c
}

func TestHealthzAndInfo(t *testing.T) {
	app := newApp(t, false, nil)
	c := &client{app: app}
	res, body := c.do("GET", "/healthz", nil)
	if res.StatusCode != 200 || string(body) != "ok" {
		t.Fatalf("healthz %d %q", res.StatusCode, body)
	}
	var info struct {
		Service    string
		APIVersion int
	}
	c.json("GET", "/api/info", nil, 200, &info)
	if info.Service != "monterrey" || info.APIVersion != APIVersion {
		t.Fatalf("info %+v", info)
	}
	if res, _ := c.do("GET", "/api/nope", nil); res.StatusCode != 404 {
		t.Fatalf("unknown API path: %d", res.StatusCode)
	}
}

func TestSetupLoginAndCSRF(t *testing.T) {
	app := newApp(t, false, nil)
	anon := &client{app: app}
	var status struct{ NeedsSetup bool }
	anon.json("GET", "/api/setup", nil, 200, &status)
	if !status.NeedsSetup {
		t.Fatal("fresh server should need setup")
	}
	anon.json("GET", "/api/books", nil, 401, nil)
	anon.json("POST", "/api/setup", map[string]any{"username": "ada", "password": "short"}, 400, nil)

	web := app.setupAdmin()
	anon.json("GET", "/api/setup", nil, 200, &status)
	if status.NeedsSetup {
		t.Fatal("setup should be complete")
	}
	anon.json("POST", "/api/setup", map[string]any{"username": "eve", "password": pw}, 409, nil)

	var me struct {
		User struct {
			Username string
			IsAdmin  bool
		}
	}
	web.json("GET", "/api/me", nil, 200, &me)
	if me.User.Username != "ada" || !me.User.IsAdmin {
		t.Fatalf("me = %+v", me)
	}

	// Cookie-authenticated writes need the CSRF header.
	web.csrf = false
	web.json("POST", "/api/auth/logout", nil, 403, nil)
	web.csrf = true

	// Device login returns a bearer token, listed under devices.
	dev := app.device("ada", pw)
	var devices []struct {
		ID       int64
		Kind     string
		Name     string
		Platform string
		Current  bool
	}
	dev.json("GET", "/api/me/devices", nil, 200, &devices)
	var current int64
	for _, d := range devices {
		if d.Current {
			current = d.ID
			if d.Kind != "device" || d.Name != "Pixel Tablet" || d.Platform != "android" {
				t.Fatalf("device = %+v", d)
			}
		}
	}
	// Revoke it from the web session; the token stops working.
	web.json("DELETE", fmt.Sprintf("/api/me/devices/%d", current), nil, 204, nil)
	dev.json("GET", "/api/me", nil, 401, nil)

	// Logout ends the web session.
	web.json("POST", "/api/auth/logout", nil, 204, nil)
	web.json("GET", "/api/me", nil, 401, nil)
}

func TestLoginRateLimit(t *testing.T) {
	app := newApp(t, false, nil)
	app.setupAdmin()
	anon := &client{app: app}
	for i := 0; i < 5; i++ {
		anon.json("POST", "/api/auth/login", map[string]any{"username": "ada", "password": "wrong password!"}, 401, nil)
	}
	res, _ := anon.do("POST", "/api/auth/login", map[string]any{"username": "ada", "password": pw})
	if res.StatusCode != 429 || res.Header.Get("Retry-After") == "" {
		t.Fatalf("6th attempt: %d", res.StatusCode)
	}
}

// Behind a trusted proxy each client has its own limit; otherwise X-Forwarded-For is ignored.
func TestLoginRateLimitBehindProxy(t *testing.T) {
	wrong := map[string]any{"username": "ada", "password": "wrong password!"}
	right := map[string]any{"username": "ada", "password": pw}

	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) {
		o.TrustedProxies = []netip.Prefix{netip.MustParsePrefix("127.0.0.1/32"), netip.MustParsePrefix("::1/128")}
	})
	app.setupAdmin()
	guesser := &client{app: app, forwardedFor: "203.0.113.7"}
	for range 5 {
		guesser.json("POST", "/api/auth/login", wrong, 401, nil)
	}
	guesser.json("POST", "/api/auth/login", right, 429, nil)
	// A friend behind the same proxy still signs in.
	(&client{app: app, forwardedFor: "198.51.100.20"}).json("POST", "/api/auth/login", right, 200, nil)
	// A forged entry on the left doesn't hide the guesser.
	(&client{app: app, forwardedFor: "198.51.100.99, 203.0.113.7"}).json("POST", "/api/auth/login", right, 429, nil)

	// Not trusted: the header is ignored, so changing it doesn't escape the limit.
	direct := newApp(t, false, nil)
	direct.setupAdmin()
	for i := range 5 {
		(&client{app: direct, forwardedFor: fmt.Sprintf("203.0.113.%d", i)}).json("POST", "/api/auth/login", wrong, 401, nil)
	}
	(&client{app: direct, forwardedFor: "198.51.100.20"}).json("POST", "/api/auth/login", right, 429, nil)
}

func TestChangePassword(t *testing.T) {
	app := newApp(t, false, nil)
	web := app.setupAdmin()
	tablet := app.device("ada", pw)
	const next = "an even longer password"

	// A wrong current password is 403 (not 401: the session stays valid).
	web.json("POST", "/api/me/password", map[string]any{"current": "not my password", "new": next}, 403, nil)
	web.json("GET", "/api/me", nil, 200, nil)
	// The new password follows the usual rules.
	web.json("POST", "/api/me/password", map[string]any{"current": pw, "new": "short"}, 400, nil)

	web.json("POST", "/api/me/password", map[string]any{"current": pw, "new": next}, 204, nil)
	// Every session and device is signed out, including the one that changed it.
	web.json("GET", "/api/me", nil, 401, nil)
	tablet.json("GET", "/api/me", nil, 401, nil)
	(&client{app: app}).json("POST", "/api/auth/login", map[string]any{"username": "ada", "password": pw}, 401, nil)
	again := app.device("ada", next)
	again.json("GET", "/api/me", nil, 200, nil)

	// Guessing is rate-limited like sign-in.
	for range 5 {
		again.json("POST", "/api/me/password", map[string]any{"current": "guess guess", "new": next}, 403, nil)
	}
	res, _ := again.do("POST", "/api/me/password", map[string]any{"current": next, "new": pw})
	if res.StatusCode != 429 || res.Header.Get("Retry-After") == "" {
		t.Fatalf("6th attempt: %d", res.StatusCode)
	}
}

type summary struct {
	ID        string
	Format    string
	Title     string
	Authors   []string
	PageCount int
	Cover     *struct{ Small, Medium string }
	State     struct {
		Status           string
		TotalProgression float64
	}
}

func TestLibraryAPI(t *testing.T) {
	app := newApp(t, true, nil)
	app.setupAdmin()
	dev := app.device("ada", pw)

	var list struct {
		Items      []summary
		Total      int
		NextCursor string
	}
	dev.json("GET", "/api/books?sort=title", nil, 200, &list)
	if list.Total != 3 { // corrupt.epub is excluded
		t.Fatalf("total = %d: %+v", list.Total, list.Items)
	}
	byTitle := map[string]summary{}
	for _, b := range list.Items {
		byTitle[b.Title] = b
	}
	mm, comic := byTitle["Middlemarch"], byTitle["Sample Series #1: The First One"]
	if mm.ID == "" || comic.ID == "" || mm.Cover == nil || len(mm.Authors) != 1 {
		t.Fatalf("items = %+v", list.Items)
	}
	dev.json("GET", "/api/books?q=eliot", nil, 200, &list)
	if list.Total != 1 || list.Items[0].ID != mm.ID {
		t.Fatalf("search = %+v", list)
	}
	dev.json("GET", "/api/books?limit=2&sort=title", nil, 200, &list)
	if len(list.Items) != 2 || list.NextCursor == "" {
		t.Fatalf("pagination = %+v", list)
	}
	dev.json("GET", "/api/books?status=bogus", nil, 400, nil)

	// Detail with contents.
	var detail struct {
		summary
		Description string
		Contents    []struct {
			Title         string
			Level         int
			StartPosition int
			Pages         int
			State         string
		}
		MinutesLeft int
		Links       map[string]string
		File        struct {
			Name string
			Size int64
		}
	}
	dev.json("GET", "/api/books/"+mm.ID, nil, 200, &detail)
	if detail.Description == "" || len(detail.Contents) < 5 || detail.MinutesLeft < 1000 || detail.Links["manifest"] == "" || detail.File.Size == 0 {
		t.Fatalf("detail = %+v", detail)
	}
	total := 0
	for _, c := range detail.Contents {
		if c.Level == 0 {
			total += c.Pages
		}
		if c.State != "unread" {
			t.Fatalf("unopened book has %q entries", c.State)
		}
	}
	if total == 0 || total > detail.PageCount {
		t.Fatalf("top-level pages sum %d of %d", total, detail.PageCount)
	}
	dev.json("GET", "/api/books/nope", nil, 404, nil)

	// Cover.
	res, img := dev.do("GET", mm.Cover.Small, nil)
	if res.StatusCode != 200 || res.Header.Get("Content-Type") != "image/jpeg" || len(img) < 1000 {
		t.Fatalf("cover %d %s %d", res.StatusCode, res.Header.Get("Content-Type"), len(img))
	}

	// Ranged download (resumable).
	req, _ := http.NewRequest("GET", app.srv.URL+"/api/books/"+mm.ID+"/file", nil)
	req.Header.Set("Authorization", "Bearer "+dev.token)
	req.Header.Set("Range", "bytes=0-99")
	rres, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	part, _ := io.ReadAll(rres.Body)
	rres.Body.Close()
	if rres.StatusCode != 206 || len(part) != 100 || !bytes.HasPrefix(part, []byte("PK")) || rres.Header.Get("ETag") == "" {
		t.Fatalf("range: %d len %d", rres.StatusCode, len(part))
	}

	// Comic pages: list, original, resized.
	var pages struct {
		ReadingDirection string
		Pages            []struct {
			Href   string
			Width  int
			Spread bool
			URL    string
		}
	}
	dev.json("GET", "/api/books/"+comic.ID+"/pages", nil, 200, &pages)
	if len(pages.Pages) != 8 || !pages.Pages[4].Spread || pages.Pages[0].Href != "000.jpg" {
		t.Fatalf("pages = %+v", pages)
	}
	res, orig := dev.do("GET", pages.Pages[0].URL, nil)
	if res.StatusCode != 200 || res.Header.Get("Content-Type") != "image/jpeg" {
		t.Fatalf("page 0: %d %s", res.StatusCode, res.Header.Get("Content-Type"))
	}
	start := time.Now()
	res, small := dev.do("GET", pages.Pages[1].URL+"?w=300", nil)
	if res.StatusCode != 200 || len(small) >= len(orig) {
		t.Fatalf("resized page: %d, %d bytes (orig %d)", res.StatusCode, len(small), len(orig))
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(small))
	if err != nil || cfg.Width != 320 { // rounded up to the 160px step
		t.Fatalf("resized width %d (%v)", cfg.Width, err)
	}
	if took := time.Since(start); took > 2*time.Second && !raceEnabled {
		t.Errorf("resize took %s", took)
	}
	dev.json("GET", "/api/books/"+comic.ID+"/pages/99", nil, 404, nil)
	dev.json("GET", "/api/books/"+mm.ID+"/pages", nil, 400, nil)

	// EPUB as a web publication.
	var man struct {
		Links []struct {
			Rel  any
			Href string
		}
		ReadingOrder []struct{ Href string }
	}
	dev.json("GET", "/api/books/"+mm.ID+"/pub/manifest.json", nil, 200, &man)
	if len(man.ReadingOrder) < 90 {
		t.Fatalf("manifest reading order %d", len(man.ReadingOrder))
	}
	res, chapter := dev.do("GET", "/api/books/"+mm.ID+"/pub/"+man.ReadingOrder[5].Href, nil)
	if res.StatusCode != 200 || !strings.Contains(string(chapter), "<html") {
		t.Fatalf("resource %d", res.StatusCode)
	}
	var pos struct{ Total int }
	dev.json("GET", "/api/books/"+mm.ID+"/pub/~readium/positions.json", nil, 200, &pos)
	if pos.Total != detail.PageCount {
		t.Fatalf("positions %d != pageCount %d", pos.Total, detail.PageCount)
	}

	// State drives "continue reading" and status filters.
	dev.json("PUT", "/api/books/"+mm.ID+"/state", map[string]any{"status": "reading", "opened": true}, 200, nil)
	dev.json("PUT", "/api/books/"+mm.ID+"/state", map[string]any{"status": "nope"}, 400, nil)
	var home struct {
		ContinueReading *struct{ Book summary }
		Counts          map[string]int
		Shelf           []summary
	}
	dev.json("GET", "/api/home", nil, 200, &home)
	if home.ContinueReading == nil || home.ContinueReading.Book.ID != mm.ID || home.Counts["reading"] != 1 || len(home.Shelf) != 3 {
		t.Fatalf("home = %+v", home)
	}
	dev.json("GET", "/api/books?status=reading", nil, 200, &list)
	if list.Total != 1 {
		t.Fatalf("reading filter = %d", list.Total)
	}
	dev.json("PUT", "/api/books/"+mm.ID+"/state", map[string]any{"status": ""}, 200, nil)
	dev.json("GET", "/api/books?status=reading", nil, 200, &list)
	if list.Total != 0 {
		t.Fatal("clearing status failed")
	}
}

func TestAdmin(t *testing.T) {
	app := newApp(t, true, nil)
	admin := app.setupAdmin()

	var u struct{ ID int64 }
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bob", "password": pw}, 201, &u)
	admin.json("POST", "/api/admin/users", map[string]any{"username": "BOB", "password": pw}, 409, nil)
	bob := app.device("bob", pw)
	bob.json("GET", "/api/admin/users", nil, 403, nil)

	// Restrict bob to no visible books: a library id that has none of them.
	var libs []struct {
		ID            int64
		Books, Errors int
	}
	admin.json("GET", "/api/admin/libraries", nil, 200, &libs)
	if len(libs) != 1 || libs[0].Books != 3 || libs[0].Errors != 1 {
		t.Fatalf("libraries = %+v", libs)
	}
	var errs []struct{ Path string }
	admin.json("GET", "/api/admin/errors", nil, 200, &errs)
	if len(errs) != 1 || errs[0].Path != "Fixtures/corrupt.epub" {
		t.Fatalf("errors = %+v", errs)
	}
	admin.json("POST", "/api/admin/scan", map[string]any{}, 202, nil)

	// Disabling bob revokes his tokens.
	admin.json("PATCH", fmt.Sprintf("/api/admin/users/%d", u.ID), map[string]any{"disabled": true}, 200, nil)
	bob.json("GET", "/api/me", nil, 401, nil)

	// The last admin can't be demoted or deleted.
	var me struct{ User struct{ ID int64 } }
	admin.json("GET", "/api/me", nil, 200, &me)
	admin.json("PATCH", fmt.Sprintf("/api/admin/users/%d", me.User.ID), map[string]any{"isAdmin": false}, 409, nil)
	admin.json("DELETE", fmt.Sprintf("/api/admin/users/%d", me.User.ID), nil, 409, nil)

	// Password reset revokes sessions.
	admin.json("POST", fmt.Sprintf("/api/admin/users/%d/password", u.ID), map[string]any{"password": "another long one"}, 204, nil)
	admin.json("DELETE", fmt.Sprintf("/api/admin/users/%d", u.ID), nil, 204, nil)
}

func TestSPAFallback(t *testing.T) {
	web := fstest.MapFS{
		"index.html":    {Data: []byte("<html>app</html>")},
		"assets/app.js": {Data: []byte("console.log(1)")},
	}
	app := newApp(t, false, web)
	c := &client{app: app}
	for path, want := range map[string]string{
		"/":              "<html>app</html>",
		"/library/123":   "<html>app</html>",
		"/assets/app.js": "console.log(1)",
	} {
		res, body := c.do("GET", path, nil)
		if string(body) != want {
			t.Errorf("%s: got %q want %q (%d)", path, body, want, res.StatusCode)
		}
	}
}

// A browser installs the app from its manifest, and finds a new version of the
// page and its offline worker only if it asks for them each time.
func TestInstallableWebApp(t *testing.T) {
	web := fstest.MapFS{
		"index.html":           {Data: []byte("<html>app</html>")},
		"manifest.webmanifest": {Data: []byte("{}")},
		"sw.js":                {Data: []byte("self")},
	}
	c := &client{app: newApp(t, false, web)}
	for path, kind := range map[string]string{
		"/":                     "text/html",
		"/manifest.webmanifest": "application/manifest+json",
		"/sw.js":                "text/javascript",
	} {
		res, _ := c.do("GET", path, nil)
		if got := res.Header.Get("Content-Type"); res.StatusCode != 200 || !strings.HasPrefix(got, kind) {
			t.Errorf("%s: %d %q, want %q", path, res.StatusCode, got, kind)
		}
		if got := res.Header.Get("Cache-Control"); got != "no-cache" {
			t.Errorf("%s: Cache-Control %q", path, got)
		}
	}
}

func TestBrowserName(t *testing.T) {
	cases := map[string]string{
		"Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0 Safari/537.36":           "Chrome on Linux",
		"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_1) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/19 Safari/605": "Safari on macOS",
		"Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0":                            "Firefox on Windows",
		"curl/8.0": "Browser",
	}
	for ua, want := range cases {
		if got := browserName(ua); got != want {
			t.Errorf("%q -> %q, want %q", ua, got, want)
		}
	}
}

// Middlemarch's TOC wraps the books in one "Middlemarch" entry; contents unwraps it.
// Sections that are #fragments of one chapter file start at their own positions,
// so the current section (and its "N pp.") is right, not the file's last section.
func TestContentsPlacesSectionsInsideAFile(t *testing.T) {
	// Chapter 1 is a small part of the book (a chapter holding most of a book is
	// unwrapped instead; see TestContentsUnwrapsWholeBookEntry).
	b := &store.BookWithState{Book: &store.Book{Format: "epub", PageCount: 130,
		Spine: []store.SpineItem{{Href: "ch1.xhtml", Positions: 30}, {Href: "ch2.xhtml", Positions: 100}},
		TOC: []store.TOCEntry{
			{Title: "1 Introduction", Href: "ch1.xhtml", Children: []store.TOCEntry{
				{Title: "1.1", Href: "ch1.xhtml#s1", Progression: 0.02},
				{Title: "1.2", Href: "ch1.xhtml#s2", Progression: 0.35},
				{Title: "1.3", Href: "ch1.xhtml#s3", Progression: 0.68},
			}},
			{Title: "2", Href: "ch2.xhtml"},
		}},
		State: store.UserState{Locator: `{"href":"ch1.xhtml","locations":{"position":14}}`},
	}
	var got []string
	for _, c := range contents(b) {
		got = append(got, fmt.Sprintf("%s@%d+%d:%s", c.Title, c.StartPosition, c.Pages, c.State))
	}
	want := "1 Introduction@1+30:current,1.1@1+10:read,1.2@11+10:current,1.3@21+10:unread,2@31+100:unread"
	if strings.Join(got, ",") != want {
		t.Fatalf("contents =\n%s\nwant\n%s", strings.Join(got, ","), want)
	}
}

func TestContentsUnwrapsWholeBookEntry(t *testing.T) {
	b := &store.BookWithState{Book: &store.Book{Format: "epub", PageCount: 100,
		Spine: []store.SpineItem{{Href: "front.xhtml", Positions: 4}, {Href: "b1.xhtml", Positions: 46}, {Href: "b2.xhtml", Positions: 50}},
		TOC: []store.TOCEntry{
			{Title: "Front", Href: "front.xhtml"},
			{Title: "Middlemarch", Href: "b1.xhtml", Children: []store.TOCEntry{
				{Title: "Book I", Href: "b1.xhtml", Children: []store.TOCEntry{{Title: "I", Href: "b1.xhtml#c1"}}},
				{Title: "Book II", Href: "b2.xhtml"},
			}},
		}}}
	got := contents(b)
	var titles []string
	for _, c := range got {
		titles = append(titles, fmt.Sprintf("%d:%s", c.Level, c.Title))
	}
	if strings.Join(titles, ",") != "0:Front,0:Book I,1:I,0:Book II" {
		t.Fatalf("contents = %v", titles)
	}
}

func TestReaderSettingsAndReadingSpeed(t *testing.T) {
	app := newApp(t, true, nil)
	app.setupAdmin()
	phone := app.device("ada", pw)
	laptop := app.device("ada", pw)

	type settings = map[string]any
	var got struct {
		Settings  settings
		Version   int
		UpdatedAt int64
	}
	// Numbers come back as float64; compare through JSON.
	same := func(a, b settings) bool {
		x, _ := json.Marshal(a)
		y, _ := json.Marshal(b)
		return string(x) == string(y)
	}
	got.Settings = nil
	phone.json("GET", "/api/me/settings", nil, 200, &got)
	if got.UpdatedAt != 0 || len(got.Settings) != 0 || got.Version != 2 {
		t.Fatalf("never saved = %+v", got)
	}

	// v2: only the values the reader chose are stored and returned.
	now := time.Now().UnixMilli()
	chosen := settings{"pageTheme": "sepia", "warmth": 0.6, "font": "system", "layout": "scroll", "textSize": 8, "margins": "wide",
		"paragraphSpacing": 1, "letterSpacing": 0.04, "wordSpacing": 0.12}
	got.Settings = nil
	phone.json("PUT", "/api/me/settings", map[string]any{"settings": chosen, "version": 2, "updatedAt": now}, 200, &got)
	got.Settings = nil
	laptop.json("GET", "/api/me/settings", nil, 200, &got)
	if !same(got.Settings, chosen) || got.UpdatedAt != now {
		t.Fatalf("other device sees %+v", got)
	}

	// An older write loses; the newer settings stay.
	got.Settings = nil
	laptop.json("PUT", "/api/me/settings", map[string]any{"settings": settings{}, "version": 2, "updatedAt": now - 1000}, 200, &got)
	if !same(got.Settings, chosen) {
		t.Fatalf("stale write won: %+v", got.Settings)
	}
	// A write replaces the whole set: anything not sent follows the defaults again.
	got.Settings = nil
	laptop.json("PUT", "/api/me/settings", map[string]any{"settings": settings{"pageTheme": "night"}, "version": 2, "updatedAt": now + 1}, 200, &got)
	if !same(got.Settings, settings{"pageTheme": "night"}) {
		t.Fatalf("partial = %+v", got.Settings)
	}
	for _, bad := range []settings{
		{"pageTheme": "neon"}, {"warmth": 2}, {"textSize": 11}, {"textSize": -1}, {"font": "comic-sans"},
		{"lineHeight": 5}, {"margins": 2}, {"margins": "huge"}, {"colour": "red"},
		{"paragraphSpacing": 3}, {"letterSpacing": -0.1}, {"wordSpacing": 0.5},
	} {
		laptop.json("PUT", "/api/me/settings", map[string]any{"settings": bad, "version": 2, "updatedAt": now + 2}, 400, nil)
	}
	laptop.json("PUT", "/api/me/settings", map[string]any{"settings": settings{}, "version": 3, "updatedAt": now + 2}, 400, nil)

	// Page colours of the reader's own and a schedule sync like the rest (B3.8).
	schedule := settings{"mode": "sunset", "day": settings{"pageTheme": "custom", "warmth": 0},
		"night": settings{"pageTheme": "night", "warmth": 0.4}, "dayAt": "07:00", "nightAt": "21:30",
		"place": settings{"name": "Lisbon", "lat": 38.72, "lon": -9.14}}
	own := settings{"pageTheme": "custom", "pageColors": settings{"bg": "#203040", "ink": "#F0E0C0"}, "themeSchedule": schedule}
	got.Settings = nil
	phone.json("PUT", "/api/me/settings", map[string]any{"settings": own, "version": 2, "updatedAt": now + 2}, 200, &got)
	got.Settings = nil
	laptop.json("GET", "/api/me/settings", nil, 200, &got)
	if !same(got.Settings, own) {
		t.Fatalf("own colours = %+v", got.Settings)
	}
	with := func(change func(s settings)) settings {
		copied := settings{}
		raw, _ := json.Marshal(schedule)
		_ = json.Unmarshal(raw, &copied)
		change(copied)
		return settings{"themeSchedule": copied}
	}
	for _, bad := range []settings{
		{"pageColors": settings{"bg": "red", "ink": "#000000"}}, {"pageColors": settings{"bg": "#FFF", "ink": "#000000"}},
		{"pageColors": settings{"bg": "#FFFFFF", "ink": "#000000", "accent": "#FF0000"}},
		with(func(s settings) { s["mode"] = "moon" }),
		with(func(s settings) { s["day"] = settings{"pageTheme": "auto", "warmth": 0} }),
		with(func(s settings) { s["night"] = settings{"pageTheme": "night", "warmth": 3} }),
		with(func(s settings) { s["dayAt"] = "7:00" }),
		with(func(s settings) { s["nightAt"] = "24:00" }),
		with(func(s settings) { delete(s, "place") }),
		with(func(s settings) { s["place"] = settings{"name": "Nowhere", "lat": 91, "lon": 0} }),
		with(func(s settings) { s["place"] = settings{"name": "Here", "lat": 1, "lon": 1, "accuracy": 5} }),
	} {
		laptop.json("PUT", "/api/me/settings", map[string]any{"settings": bad, "version": 2, "updatedAt": now + 2}, 400, nil)
	}
	// Set times need no place.
	timed := with(func(s settings) { s["mode"] = "times"; delete(s, "place") })
	laptop.json("PUT", "/api/me/settings", map[string]any{"settings": timed, "version": 2, "updatedAt": now + 2}, 200, nil)

	// v1 (clients from before R2.7 send every value, without a version): values equal
	// to the old defaults count as never chosen; text size and margin steps map across.
	v1 := settings{
		"pageTheme": "auto", "warmth": 0, "textSize": 5, "font": "literata", "layout": "paged",
		"lineHeight": 1.65, "margins": 0, "justify": true, "hyphens": false, "publisherStyles": false,
	}
	got.Settings = nil
	phone.json("PUT", "/api/me/settings", map[string]any{"settings": v1, "updatedAt": now + 3}, 200, &got)
	// Old step 5 (1.48 × 16 = 23.7 px) is closest to 23.5 px, step 6.
	if want := (settings{"textSize": 6, "margins": "narrow", "hyphens": false}); !same(got.Settings, want) {
		t.Fatalf("v1 PUT = %+v, want %+v", got.Settings, want)
	}
	phone.json("PUT", "/api/me/settings", map[string]any{"settings": settings{"colour": "red"}, "updatedAt": now + 4}, 400, nil)

	// A v1 payload already in the database (saved by M5) is converted when read.
	stored := `{"pageTheme":"dusk","warmth":0,"textSize":3,"font":"newsreader","layout":"paged","lineHeight":1.65,"margins":3,"justify":true,"hyphens":true,"publisherStyles":false}`
	if _, err := app.st.SaveReaderSettings(context.Background(), 1, stored, now+5); err != nil {
		t.Fatal(err)
	}
	got.Settings = nil
	laptop.json("GET", "/api/me/settings", nil, 200, &got)
	if want := (settings{"pageTheme": "dusk", "font": "newsreader", "margins": "wide"}); !same(got.Settings, want) {
		t.Fatalf("stored v1 = %+v, want %+v", got.Settings, want)
	}

	// Reading speed: default until 10 samples, then the median; outliers dropped.
	var me struct {
		ReadingSpeed struct {
			WordsPerMinute float64
			Samples        int
			Measured       bool
		}
	}
	phone.json("GET", "/api/me", nil, 200, &me)
	if me.ReadingSpeed.WordsPerMinute != 250 || me.ReadingSpeed.Measured {
		t.Fatalf("default speed = %+v", me.ReadingSpeed)
	}
	samples := []map[string]float64{
		{"words": 300, "seconds": 60},  // 300 wpm
		{"words": 300, "seconds": 1},   // too short
		{"words": 300, "seconds": 900}, // a pause
		{"words": 5000, "seconds": 60}, // a skim
	}
	for i := 0; i < 11; i++ {
		samples = append(samples, map[string]float64{"words": 200, "seconds": 60}) // 200 wpm
	}
	var res struct {
		Accepted       int
		WordsPerMinute float64
	}
	phone.json("POST", "/api/me/reading-speed", map[string]any{"samples": samples}, 200, &res)
	if res.Accepted != 12 || res.WordsPerMinute != 200 {
		t.Fatalf("speed = %+v", res)
	}

	// The detail's time left uses the learned speed: twice as long as at 400 wpm.
	var list struct{ Items []summary }
	phone.json("GET", "/api/books?q=persuasion", nil, 200, &list)
	var detail struct{ MinutesLeft, WordCount int }
	phone.json("GET", "/api/books/"+list.Items[0].ID, nil, 200, &detail)
	if want := (detail.WordCount + 199) / 200; detail.MinutesLeft != want {
		t.Fatalf("minutesLeft = %d, want %d at 200 wpm", detail.MinutesLeft, want)
	}
}

func TestSearchBook(t *testing.T) {
	app := newApp(t, true, nil)
	app.setupAdmin()
	dev := app.device("ada", pw)
	var list struct{ Items []summary }
	dev.json("GET", "/api/books?q=middlemarch", nil, 200, &list)
	id := list.Items[0].ID
	var res struct {
		Total     int
		Truncated bool
		Results   []struct {
			Chapter string
			Locator struct {
				Href      string
				Locations struct {
					Position         int
					TotalProgression float64
				}
				Text struct{ Before, Highlight, After string }
			}
		}
	}
	dev.json("GET", "/api/books/"+id+"/search?q=Casaubon&limit=20", nil, 200, &res)
	if res.Total < 100 || !res.Truncated || len(res.Results) != 20 {
		t.Fatalf("total %d truncated %v results %d", res.Total, res.Truncated, len(res.Results))
	}
	first, last := res.Results[0].Locator, res.Results[19].Locator
	if first.Text.Highlight != "Casaubon" || first.Locations.Position < 1 || first.Locations.Position > last.Locations.Position ||
		last.Locations.TotalProgression <= first.Locations.TotalProgression || res.Results[0].Chapter == "" {
		t.Fatalf("results out of order or incomplete: %+v ... %+v", res.Results[0], res.Results[19])
	}
	dev.json("GET", "/api/books/"+id+"/search?q=x", nil, 400, nil)
	var comics struct{ Items []summary }
	dev.json("GET", "/api/books?q=sample", nil, 200, &comics)
	dev.json("GET", "/api/books/"+comics.Items[0].ID+"/search?q=page", nil, 400, nil)
}

// A CBR's pages are served like a CBZ's, and apps that read comics as ZIPs can
// download it as one.
func TestCBR(t *testing.T) {
	app := newApp(t, true, nil)
	app.setupAdmin()
	dev := app.device("ada", pw)
	root := app.sc.Roots()[0]
	data, err := os.ReadFile("../comics/testdata/rar5-solid.cbr")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root.Path, "Comics", "Tales 008.cbr"), data, 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}
	var list struct{ Items []summary }
	dev.json("GET", "/api/books?q=Tales", nil, 200, &list)
	if len(list.Items) != 1 || list.Items[0].Format != "cbr" {
		t.Fatalf("list = %+v", list.Items)
	}
	id := list.Items[0].ID
	var pages struct {
		Pages []struct {
			Href  string
			Width int
			URL   string
		}
	}
	dev.json("GET", "/api/books/"+id+"/pages", nil, 200, &pages)
	if len(pages.Pages) != 2 || pages.Pages[1].Href != "Issue/10.png" || pages.Pages[1].Width != 40 {
		t.Fatalf("pages = %+v", pages)
	}
	if res, body := dev.do("GET", pages.Pages[1].URL, nil); res.StatusCode != 200 || !bytes.HasPrefix(body, []byte("\x89PNG")) {
		t.Fatalf("page: %d", res.StatusCode)
	}

	res, original := dev.do("GET", "/api/books/"+id+"/file", nil)
	if res.StatusCode != 200 || !bytes.Equal(original, data) || res.Header.Get("Content-Type") != "application/vnd.comicbook-rar" {
		t.Fatalf("original: %d %s", res.StatusCode, res.Header.Get("Content-Type"))
	}
	res, packed := dev.do("GET", "/api/books/"+id+"/file?as=cbz", nil)
	if res.StatusCode != 200 || !strings.Contains(res.Header.Get("Content-Disposition"), "Tales 008.cbz") {
		t.Fatalf("as cbz: %d %s", res.StatusCode, res.Header.Get("Content-Disposition"))
	}
	zr, err := zip.NewReader(bytes.NewReader(packed), int64(len(packed)))
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, f := range zr.File {
		names = append(names, f.Name)
	}
	slices.Sort(names)
	if !slices.Equal(names, []string{"Issue/10.png", "Issue/2.png"}) {
		t.Fatalf("zip entries = %v", names)
	}
}

// AVIF comics (the Marvel collection) get page sizes and covers, and apps get
// their pages as JPEG.
func TestAVIFComic(t *testing.T) {
	app := newApp(t, true, nil)
	app.setupAdmin()
	dev := app.device("ada", pw)
	root := app.sc.Roots()[0]

	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for i, size := range [][2]int{{60, 90}, {120, 90}} {
		img := image.NewRGBA(image.Rect(0, 0, size[0], size[1]))
		for p := range img.Pix {
			img.Pix[p] = byte(p * 7)
		}
		f, _ := zw.Create(fmt.Sprintf("200408 Amazing Spider-Man v1 050/%02d.avif", i))
		if err := avif.Encode(f, img); err != nil {
			t.Fatal(err)
		}
	}
	zw.Close()
	if err := os.WriteFile(filepath.Join(root.Path, "Comics", "Amazing Spider-Man v1.cbz"), buf.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}
	var list struct {
		Items []struct {
			ID    string
			Cover map[string]any
		}
	}
	dev.json("GET", "/api/books?q=Amazing", nil, 200, &list)
	if len(list.Items) != 1 || list.Items[0].Cover == nil {
		t.Fatalf("list = %+v", list.Items)
	}
	id := list.Items[0].ID
	var pages struct {
		Pages []struct {
			Width, Height int
			Spread        bool
			URL           string
		}
	}
	dev.json("GET", "/api/books/"+id+"/pages", nil, 200, &pages)
	if len(pages.Pages) != 2 || pages.Pages[0].Width != 60 || pages.Pages[0].Height != 90 || !pages.Pages[1].Spread {
		t.Fatalf("pages = %+v", pages)
	}
	// Resized for an app: JPEG, even when it asks for more than the page's width.
	for _, w := range []string{"40", "1600"} {
		res, body := dev.do("GET", pages.Pages[0].URL+"?w="+w, nil)
		cfg, format, err := image.DecodeConfig(bytes.NewReader(body))
		if res.StatusCode != 200 || res.Header.Get("Content-Type") != "image/jpeg" || format != "jpeg" || err != nil ||
			cfg.Width > 60 {
			t.Fatalf("w=%s: %d %s %s %v", w, res.StatusCode, res.Header.Get("Content-Type"), format, err)
		}
	}
	// The original, for the web.
	if res, _ := dev.do("GET", pages.Pages[0].URL, nil); res.Header.Get("Content-Type") != "image/avif" {
		t.Fatalf("original: %s", res.Header.Get("Content-Type"))
	}
	res, packed := dev.do("GET", "/api/books/"+id+"/file?as=cbz", nil)
	zr, err := zip.NewReader(bytes.NewReader(packed), int64(len(packed)))
	if res.StatusCode != 200 || err != nil || len(zr.File) != 2 || zr.File[1].Name != "200408 Amazing Spider-Man v1 050/01.jpg" {
		t.Fatalf("as cbz: %d %v", res.StatusCode, err)
	}
	rc, _ := zr.File[1].Open()
	cfg, format, err := image.DecodeConfig(rc)
	rc.Close()
	if err != nil || format != "jpeg" || cfg.Width != 120 {
		t.Fatalf("downloaded page: %s %v %v", format, cfg, err)
	}
}
