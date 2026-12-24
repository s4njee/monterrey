package httpapi

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"monterrey/server/internal/koreader"
)

func koreaderEPUB(t *testing.T, file string) {
	t.Helper()
	var data bytes.Buffer
	z := zip.NewWriter(&data)
	chapter := func(text string) string {
		return `<html xmlns="http://www.w3.org/1999/xhtml"><head><title>T</title></head><body><p>` + text + `</p><p>` + text + `</p></body></html>`
	}
	for _, f := range [][2]string{
		{"mimetype", "application/epub+zip"},
		{"META-INF/container.xml", `<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`},
		{"OEBPS/book.opf", `<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">x</dc:identifier><dc:title>E-reader book</dc:title><dc:language>en</dc:language></metadata><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/><item id="note" href="note.xhtml" media-type="application/xhtml+xml"/><item id="b" href="b%20c.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/><itemref idref="note" linear="no"/><itemref idref="b"/></spine></package>`},
		{"OEBPS/a.xhtml", chapter("alpha")}, {"OEBPS/note.xhtml", chapter("note")}, {"OEBPS/b c.xhtml", chapter("bravo")},
	} {
		w, err := z.CreateHeader(&zip.FileHeader{Name: f[0], Method: zip.Store})
		if err != nil {
			t.Fatal(err)
		}
		_, _ = w.Write([]byte(f[1]))
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(file, data.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

type koreaderClient struct {
	app       *testApp
	user, key string
}

func (c koreaderClient) do(method, path, body string, want int) map[string]any {
	c.app.t.Helper()
	req, _ := http.NewRequest(method, c.app.srv.URL+"/kosync"+path, strings.NewReader(body))
	req.Header.Set("Accept", "application/vnd.koreader.v1+json")
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("x-auth-user", c.user)
	req.Header.Set("x-auth-key", c.key)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		c.app.t.Fatal(err)
	}
	defer res.Body.Close()
	data, _ := io.ReadAll(res.Body)
	if res.StatusCode != want {
		c.app.t.Fatalf("%s %s: %d, want %d: %s", method, path, res.StatusCode, want, data)
	}
	var out map[string]any
	if err := json.Unmarshal(data, &out); err != nil {
		c.app.t.Fatalf("%s: %v", data, err)
	}
	return out
}

func TestKoreaderSync(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	root := app.sc.Roots()[0]
	epub, comic := filepath.Join(root.Path, "book.epub"), filepath.Join(root.Path, "Naruto v1.cbz")
	koreaderEPUB(t, epub)
	catalogComic(t, comic, "", "", "")
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}
	ids := map[string]string{}
	var list struct{ Items []bookSummary }
	admin.json("GET", "/api/books", nil, 200, &list)
	for _, b := range list.Items {
		ids[b.Format] = b.ID
	}

	var me struct {
		User struct{ Username string }
	}
	admin.json("GET", "/api/me", nil, 200, &me)
	reader := koreaderClient{app: app, user: me.User.Username}
	sign := func(password string) {
		sum := md5.Sum([]byte(password))
		reader.key = hex.EncodeToString(sum[:])
	}
	if reader.do("GET", "/healthcheck", "", 200)["state"] != "OK" {
		t.Fatal("healthcheck")
	}
	sign("not a password")
	reader.do("GET", "/users/auth", "", 401)
	if msg := reader.do("POST", "/users/create", `{"username":"x","password":"y"}`, 402)["message"].(string); !strings.Contains(msg, "Account") {
		t.Fatal(msg)
	}

	var account koreaderStatus
	admin.json("GET", "/api/me/koreader", nil, 200, &account)
	if account.Key != nil {
		t.Fatalf("a key before one was made: %+v", account)
	}
	admin.json("POST", "/api/me/koreader", nil, 200, &account)
	if len(account.Password) != 16 || account.Key == nil {
		t.Fatalf("%+v", account)
	}
	sign(account.Password)
	reader.do("GET", "/users/auth", "", 200)

	digest, err := koreader.Digest(epub)
	if err != nil {
		t.Fatal(err)
	}
	if got := reader.do("GET", "/syncs/progress/"+digest, "", 200); len(got) != 0 {
		t.Fatalf("a place before one was sent: %v", got)
	}
	type answer struct {
		Place *struct {
			Device     string
			UpdatedAt  int64
			Percentage float64
			Locator    struct {
				Href, Type string
				Locations  struct {
					Position                      int
					Progression, TotalProgression float64
				}
			}
		}
	}
	place := func(id string) (a answer) {
		t.Helper()
		admin.json("GET", "/api/books/"+id+"/koreader", nil, 200, &a)
		return a
	}
	if place(ids["epub"]).Place != nil {
		t.Fatal("a place before one was sent")
	}

	// The third page of the spine: the second isn't in Cafe's reading order.
	const progress = "/body/DocFragment[3]/body/p[2]/text().0"
	reader.do("PUT", "/syncs/progress", `{"document":"`+digest+`","progress":"`+progress+`","percentage":0.75,"device":"Kobo","device_id":"K1","extra":1}`, 200)
	if got := reader.do("GET", "/syncs/progress/"+digest, "", 200); got["progress"] != progress || got["device_id"] != "K1" || got["percentage"] != 0.75 || got["timestamp"].(float64) < 1 {
		t.Fatalf("%v", got)
	}
	got := place(ids["epub"]).Place
	if got == nil || got.Device != "Kobo" || !strings.HasSuffix(got.Locator.Href, "b%20c.xhtml") || got.Locator.Locations.Progression != 0.5 ||
		got.Locator.Locations.Position != 2 || got.Locator.Locations.TotalProgression != 0.75 {
		t.Fatalf("%+v", got)
	}
	// It's an offer: the reader's own place in Cafe is as it was.
	var own map[string]any
	admin.json("GET", "/api/books/"+ids["epub"]+"/progress", nil, 200, &own)
	if own["locator"] != nil || own["totalProgression"] != 0.0 {
		t.Fatalf("Cafe's place changed: %v", own)
	}
	// A path that can't be read falls back to how far through the book it is.
	reader.do("PUT", "/syncs/progress", `{"document":"`+digest+`","progress":"#elsewhere","percentage":0.25,"device":"Kobo","device_id":"K1"}`, 200)
	if got := place(ids["epub"]).Place; got.Locator.Href != "OEBPS/a.xhtml" && got.Locator.Href != "a.xhtml" || got.Locator.Locations.Progression != 0.5 {
		t.Fatalf("%+v", got)
	}

	// A comic's place is a page, which KOReader may send as a number.
	digest, err = koreader.Digest(comic)
	if err != nil {
		t.Fatal(err)
	}
	reader.do("PUT", "/syncs/progress", `{"document":"`+digest+`","progress":2,"percentage":1,"device":"Boox","device_id":"B"}`, 200)
	if got := place(ids["cbz"]).Place; got == nil || got.Locator.Href != "10.png" || got.Locator.Type != "image/png" || got.Locator.Locations.Position != 2 {
		t.Fatalf("%+v", got)
	}

	for _, bad := range []string{`{`, `{"document":"../x","progress":"1","percentage":0.1}`, `{"document":"x","progress":"1","percentage":2}`, `{"document":"x","percentage":0.2}`} {
		reader.do("PUT", "/syncs/progress", bad, 403)
	}

	// The key opens nothing else, another reader sees none of it, and turning it off ends it.
	req, _ := http.NewRequest("GET", app.srv.URL+"/api/books", nil)
	req.Header.Set("Authorization", "Bearer "+account.Password)
	if res, err := http.DefaultClient.Do(req); err != nil || res.StatusCode != 401 {
		t.Fatalf("%v %v", res, err)
	}
	admin.json("POST", "/api/admin/users", map[string]any{"username": "second", "password": "a long password"}, 201, nil)
	second := app.device("second", "a long password")
	var theirs answer
	second.json("GET", "/api/books/"+ids["epub"]+"/koreader", nil, 200, &theirs)
	if theirs.Place != nil {
		t.Fatal("another reader's place was shown")
	}
	(koreaderClient{app, "second", reader.key}).do("GET", "/users/auth", "", 401)
	admin.json("DELETE", "/api/me/koreader", nil, 200, nil)
	reader.do("GET", "/users/auth", "", 401)
}
