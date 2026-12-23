package httpapi

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/binary"
	"hash/crc32"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"testing/fstest"

	"monterrey/server/internal/store"
)

// B14.4: what the server sends, takes and spends.

// scriptedEPUB is a small book with a script, a picture and a style sheet.
func scriptedEPUB(t *testing.T, file string) {
	t.Helper()
	f, err := os.Create(file)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	z := zip.NewWriter(f)
	for _, e := range [][2]string{
		{"mimetype", "application/epub+zip"},
		{"META-INF/container.xml", `<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`},
		{"c.opf", `<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="i"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="i">scripted</dc:identifier><dc:title>Scripted</dc:title><dc:language>en</dc:language></metadata><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="j" href="x.js" media-type="text/javascript"/></manifest><spine><itemref idref="a"/></spine></package>`},
		{"a.xhtml", `<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>A</title><script src="x.js"></script></head><body><nav epub:type="toc"><ol><li><a href="a.xhtml">A</a></li></ol></nav></body></html>`},
		{"x.js", `window.ran = true`},
	} {
		w, _ := z.Create(e[0])
		_, _ = w.Write([]byte(e[1]))
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
}

func TestContentSecurityPolicies(t *testing.T) {
	app := newApp(t, false, fstest.MapFS{
		"index.html": {Data: []byte("<!doctype html>app")}, "assets/app.js": {Data: []byte("1")},
	})
	root := app.sc.Roots()[0]
	scriptedEPUB(t, filepath.Join(root.Path, "scripted.epub"))
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}
	ada := app.setupAdmin()
	var list struct{ Items []bookSummary }
	ada.json("GET", "/api/books", nil, 200, &list)
	if len(list.Items) != 1 {
		t.Fatalf("books: %+v", list.Items)
	}
	pub := "/api/books/" + list.Items[0].ID + "/pub/"

	for _, path := range []string{pub + "a.xhtml", pub + "x.js", pub + "manifest.json", "/api/info", "/api/none", "/opds"} {
		res, _ := ada.do("GET", path, nil)
		csp := res.Header.Get("Content-Security-Policy")
		if !strings.Contains(csp, "default-src 'none'") || !strings.HasSuffix(csp, "; sandbox") || strings.Contains(csp, "script-src") {
			t.Errorf("%s: policy %q", path, csp)
		}
		if res.Header.Get("X-Content-Type-Options") != "nosniff" || res.Header.Get("X-Frame-Options") != "DENY" {
			t.Errorf("%s: headers %v", path, res.Header)
		}
	}
	res, body := ada.do("GET", pub+"a.xhtml", nil)
	if res.StatusCode != 200 || !strings.HasPrefix(res.Header.Get("Content-Type"), "application/xhtml+xml") || !bytes.Contains(body, []byte("<nav")) {
		t.Errorf("chapter: %d %s", res.StatusCode, res.Header.Get("Content-Type"))
	}
	if res, _ := ada.do("GET", pub+"x.js", nil); res.StatusCode != 200 || !strings.HasPrefix(res.Header.Get("Content-Type"), "text/plain") {
		t.Errorf("a book's script is served as %q", res.Header.Get("Content-Type"))
	}
	for _, path := range []string{"/", "/read/x", "/assets/app.js"} {
		res, _ := ada.do("GET", path, nil)
		csp := res.Header.Get("Content-Security-Policy")
		if !strings.Contains(csp, "script-src 'self' 'wasm-unsafe-eval';") || !strings.Contains(csp, "frame-ancestors 'self'") {
			t.Errorf("%s: policy %q", path, csp)
		}
	}
	// A folder of the web app isn't listed.
	if _, body := ada.do("GET", "/assets/", nil); bytes.Contains(body, []byte("app.js")) {
		t.Errorf("/assets/ lists its files: %s", body)
	}
}

func TestSessionCookie(t *testing.T) {
	https, _ := url.Parse("https://books.example.com")
	for _, public := range []*url.URL{nil, https} {
		app := newAppWithUploadDir(t, false, nil, "", func(o *Options) { o.PublicURL = public })
		res, _ := app.web().do("POST", "/api/setup", map[string]any{"username": "ada", "password": pw, "client": "web"})
		c := res.Cookies()[0]
		if !c.HttpOnly || c.SameSite != http.SameSiteLaxMode || c.Secure != (public != nil) {
			t.Errorf("public URL %v: cookie %+v", public, c)
		}
	}
}

func TestPublicRoutesRefuseOtherSites(t *testing.T) {
	app := newApp(t, false, nil)
	for _, path := range []string{"/api/setup", "/api/auth/login", "/api/auth/join", "/api/auth/register"} {
		for _, header := range [][2]string{{"Sec-Fetch-Site", "cross-site"}, {"Origin", "https://elsewhere.example"}} {
			req, _ := http.NewRequest("POST", app.srv.URL+path, strings.NewReader(`{"username":"eve","password":"a long password"}`))
			req.Header.Set(header[0], header[1])
			res, err := http.DefaultClient.Do(req)
			if err != nil {
				t.Fatal(err)
			}
			res.Body.Close()
			if res.StatusCode != http.StatusForbidden {
				t.Errorf("%s with %s: %d, want 403", path, header[0], res.StatusCode)
			}
		}
	}
	if n, _ := app.st.UserCount(context.Background()); n != 0 {
		t.Fatalf("%d accounts were made", n)
	}
	app.setupAdmin() // the app's own requests, and devices, still pass
}

func TestGuessesSentTogetherAreCounted(t *testing.T) {
	app := newApp(t, false, nil)
	app.setupAdmin()
	var mu sync.Mutex
	codes := map[int]int{}
	var wg sync.WaitGroup
	for range 30 {
		wg.Go(func() {
			c := &client{app: app}
			res, _ := c.do("POST", "/api/auth/login", map[string]any{"username": "ada", "password": "a wrong password"})
			mu.Lock()
			codes[res.StatusCode]++
			mu.Unlock()
		})
	}
	wg.Wait()
	if codes[401] != 5 || codes[429] != 25 {
		t.Fatalf("answers %v, want 5 of 401 and 25 of 429", codes)
	}
}

func TestSetupStaysCheapAfterwards(t *testing.T) {
	a := &api{passwords: newPasswordQueue()}
	// Nothing can hash while every place in the queue is taken.
	for range cap(a.passwords.waiting) {
		a.passwords.waiting <- struct{}{}
	}
	if _, err := a.passwords.enter(context.Background()); err != errBusy {
		t.Fatalf("a full queue answered %v", err)
	}

	app := newApp(t, false, nil)
	app.setupAdmin()
	c := app.web()
	c.json("POST", "/api/setup", map[string]any{"username": "eve", "password": pw, "client": "web"}, 409, nil)
}

func TestRegistrationIsLimited(t *testing.T) {
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) { o.AllowRegistration = true })
	app.setupAdmin()
	for i, want := range []int{201, 201, 201, 201, 201, 429} {
		c := app.web()
		c.json("POST", "/api/auth/register", map[string]any{"username": "reader" + string(rune('a'+i)), "password": pw, "client": "web"}, want, nil)
	}
	users, err := app.st.Users(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	for _, u := range users {
		if u.IsAdmin != (u.Username == "ada") {
			t.Errorf("%s: admin %v", u.Username, u.IsAdmin)
		}
	}
}

func TestLimitKeyGroupsIPv6(t *testing.T) {
	if limitKey("2001:db8:1:2::1") != limitKey("2001:db8:1:2:ffff::9") {
		t.Error("addresses of one /64 are counted apart")
	}
	if limitKey("2001:db8:1:2::1") == limitKey("2001:db8:1:3::1") || limitKey("192.0.2.1") == limitKey("192.0.2.2") {
		t.Error("different clients are counted together")
	}
	if netip.MustParseAddr("192.0.2.1").String() != limitKey("::ffff:192.0.2.1") {
		t.Error("a mapped IPv4 address is counted apart")
	}
}

// claimedPNG is a PNG whose header claims a size its data doesn't have.
func claimedPNG(width, height uint32) []byte {
	chunk := func(name string, data []byte) []byte {
		out := binary.BigEndian.AppendUint32(nil, uint32(len(data)))
		body := append([]byte(name), data...)
		return binary.BigEndian.AppendUint32(append(out, body...), crc32.ChecksumIEEE(body))
	}
	header := binary.BigEndian.AppendUint32(binary.BigEndian.AppendUint32(nil, width), height)
	png := append([]byte("\x89PNG\r\n\x1a\n"), chunk("IHDR", append(header, 8, 2, 0, 0, 0))...)
	return append(append(png, chunk("IDAT", []byte{0x78, 0x9c})...), chunk("IEND", nil)...)
}

func TestHugePageIsRefusedNotDecoded(t *testing.T) {
	app := newApp(t, false, nil)
	root := app.sc.Roots()[0]
	f, err := os.Create(filepath.Join(root.Path, "huge.cbz"))
	if err != nil {
		t.Fatal(err)
	}
	z := zip.NewWriter(f)
	w, _ := z.Create("1.png")
	_, _ = w.Write(claimedPNG(60000, 60000))
	z.Close()
	f.Close()
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}
	ada := app.setupAdmin()
	id := onlyBook(t, app)
	res, body := ada.do("GET", "/api/books/"+id+"/pages/0?w=800", nil)
	if res.StatusCode != http.StatusUnprocessableEntity || !bytes.Contains(body, []byte("100 megapixels")) {
		t.Fatalf("%d %s", res.StatusCode, body)
	}
}

func onlyBook(t *testing.T, app *testApp) string {
	t.Helper()
	res, err := app.st.ListBooks(context.Background(), store.ListOptions{UserID: 1})
	if err != nil || len(res.Books) != 1 {
		t.Fatalf("books %d, %v", len(res.Books), err)
	}
	return res.Books[0].ID
}
