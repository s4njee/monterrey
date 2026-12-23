package httpapi

import (
	"archive/zip"
	"bytes"
	"fmt"
	"image/jpeg"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"monterrey/server/internal/catalogs"
)

func smallComic(t *testing.T, shade uint8) []byte {
	t.Helper()
	var b bytes.Buffer
	z := zip.NewWriter(&b)
	for _, name := range []string{"1.jpg", "2.jpg"} {
		f, err := z.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		_, _ = f.Write(jpegOf(t, 60, 90, shade))
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

type catalogList struct {
	Catalogs         []catalogInfo
	Suggestions      []catalogSuggestion
	CanAdd, CanKeep  bool
	CanDownload      bool
	Error            string
	Title            string
	Home             bool
	Entries          []catalogs.Entry
	Search, ID, Name string
	SignIn           *catalogs.Ask
}

func TestOutsideCatalogs(t *testing.T) {
	const key = "0f2c1b6a-reader-key"
	password := "right"
	other := http.NewServeMux()
	other.HandleFunc("GET /opds/"+key, func(w http.ResponseWriter, r *http.Request) {
		if _, p, _ := r.BasicAuth(); p != password {
			w.Header().Set("WWW-Authenticate", "Basic")
			w.WriteHeader(401)
			return
		}
		_, _ = io.WriteString(w, `<feed xmlns="http://www.w3.org/2005/Atom"><title>Comics</title>
			<link rel="search" type="application/atom+xml" href="/opds/`+key+`?q={searchTerms}"/>
			<entry><id>1</id><title>Saga: One</title><link rel="http://opds-spec.org/image" href="cover" type="image/jpeg"/>
			<link rel="http://opds-spec.org/acquisition" href="book" type="application/x-cbz"/>
			<link rel="http://vaemendis.net/opds-pse/stream" href="image?chapterId=2&amp;pageNumber={pageNumber}" type="image/jpeg" xmlns:p="http://vaemendis.net/opds-pse/ns" p:count="8" p:lastRead="4"/>
			<link rel="http://opds-spec.org/acquisition" href="broken" type="application/pdf"/></entry></feed>`)
	})
	other.HandleFunc("GET /opds/cover", func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write(jpegOf(t, 900, 1200, 9)) })
	other.HandleFunc("GET /opds/book", func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write(smallComic(t, 40)) })
	other.HandleFunc("GET /opds/broken", func(w http.ResponseWriter, _ *http.Request) { _, _ = io.WriteString(w, "<html>Not a book") })
	var pages []string
	other.HandleFunc("GET /opds/image", func(w http.ResponseWriter, r *http.Request) {
		pages = append(pages, r.URL.RawQuery)
		if r.URL.Query().Get("pageNumber") == "7" {
			_, _ = io.WriteString(w, "<html>Not a page")
			return
		}
		_, _ = w.Write(jpegOf(t, 900, 1200, 9))
	})
	outside := httptest.NewServer(other)
	defer outside.Close()

	app := newAppWithUploadDir(t, false, nil, t.TempDir())
	admin := app.setupAdmin()
	var account accessUser
	admin.json("POST", "/api/admin/users", map[string]string{"username": "reader", "password": pw}, 201, &account)
	may := func(change map[string]any) {
		t.Helper()
		admin.json("PATCH", fmt.Sprintf("/api/admin/users/%d", account.ID), change, 200, nil)
	}
	reader := app.device("reader", pw)

	address := outside.URL + "/opds/" + key
	add := map[string]any{"url": address, "name": "Kavita", "user": "ada", "password": "wrong"}
	reader.json("POST", "/api/catalogs", add, 403, nil)
	var got catalogList
	admin.json("POST", "/api/catalogs", add, 403, &got)
	if got.SignIn == nil || !got.SignIn.Password {
		t.Fatalf("a refused sign-in: %+v", got)
	}
	add["password"] = "right"
	admin.json("POST", "/api/catalogs", add, 201, &got)
	admin.json("POST", "/api/catalogs", add, 409, nil)
	at := "/api/catalogs/" + got.ID

	// The reader sees the name; the address, key and user are the admin's, and no one gets the key.
	res, body := reader.do("GET", "/api/catalogs", nil)
	if res.StatusCode != 200 || !strings.Contains(string(body), "Kavita") || strings.Contains(string(body), "127.0.0.1") || strings.Contains(string(body), "ada") {
		t.Errorf("the reader's list: %s", body)
	}
	if _, body = admin.do("GET", "/api/catalogs", nil); strings.Contains(string(body), key) || strings.Contains(string(body), "right") || !strings.Contains(string(body), "127.0.0.1") {
		t.Errorf("the admin's list: %s", body)
	}
	if res, body = reader.do("GET", at+"/page", nil); res.StatusCode != 200 || strings.Contains(string(body), key) || strings.Contains(string(body), "127.0.0.1") {
		t.Fatalf("the page: %s", body)
	}
	got = catalogList{}
	reader.json("GET", at+"/page", nil, 200, &got)
	if !got.Home || got.CanKeep || got.Title != "Comics" || len(got.Entries) != 1 || len(got.Entries[0].Formats) != 2 {
		t.Fatalf("the page: %+v", got)
	}
	entry := got.Entries[0]
	reader.json("GET", at+"/search?q=saga&link="+url.QueryEscape(got.Search), nil, 200, nil)
	reader.json("GET", at+"/page?url="+url.QueryEscape(address), nil, 404, nil)

	for range 2 { // from the catalog, then from the copy
		res, body = reader.do("GET", at+"/cover?url="+entry.Cover, nil)
		if res.StatusCode != 200 || res.Header.Get("Content-Type") != "image/jpeg" || len(body) == 0 {
			t.Errorf("cover: %d", res.StatusCode)
		}
	}
	// A comic's pages, without downloading it (B13.4).
	if entry.Pages == nil || entry.Pages.Count != 8 || entry.Pages.At == nil || *entry.Pages.At != 4 {
		t.Fatalf("pages: %+v", entry.Pages)
	}
	page := func(n string) string { return at + "/pages/" + n + "?url=" + entry.Pages.Href }
	for _, w := range []string{"", "", "&w=150"} {
		res, body = reader.do("GET", page("3")+w, nil)
		img, err := jpeg.DecodeConfig(bytes.NewReader(body))
		if want := map[string]int{"": 900, "&w=150": 160}[w]; res.StatusCode != 200 || err != nil || img.Width != want {
			t.Errorf("page 4%s: %d, %d wide, %v", w, res.StatusCode, img.Width, err)
		}
	}
	if len(pages) != 1 || pages[0] != "chapterId=2&pageNumber=3&saveProgress=false" {
		t.Errorf("asked for once, leaving Kavita's place alone: %q", pages)
	}
	reader.json("GET", page("7"), nil, 502, nil)
	reader.json("GET", page("-1"), nil, 400, nil)
	reader.json("GET", at+"/pages/0?url="+entry.Cover, nil, 404, nil)

	pdf, cbz := entry.Formats[0], entry.Formats[1]
	res, body = reader.do("GET", at+"/file?"+url.Values{"url": {cbz.Href}, "kind": {"cbz"}, "title": {entry.Title}}.Encode(), nil)
	if res.StatusCode != 200 || !bytes.Equal(body, smallComic(t, 40)) || !strings.Contains(res.Header.Get("Content-Disposition"), `"Saga One.cbz"`) {
		t.Errorf("file: %d %v", res.StatusCode, res.Header)
	}
	reader.json("GET", at+"/file?"+url.Values{"url": {pdf.Href}, "kind": {"pdf"}}.Encode(), nil, 502, nil)

	// An admin keeps a book on the server. Doing it again finds the same one.
	keep := func(f catalogs.Format) catalogDownload {
		t.Helper()
		body := map[string]string{"href": f.Href, "kind": f.Kind, "title": entry.Title}
		reader.json("POST", at+"/read", body, 403, nil)
		var d catalogDownload
		admin.json("POST", at+"/read", body, 202, &d)
		waitFor(t, func() bool {
			admin.json("GET", "/api/catalog-downloads/"+d.ID, nil, 200, &d)
			return d.State != "downloading"
		})
		return d
	}
	kept := keep(cbz)
	if kept.State != "done" || kept.Book == "" || keep(cbz).Book != kept.Book {
		t.Fatalf("kept: %+v", kept)
	}
	admin.json("GET", "/api/books/"+kept.Book, nil, 200, nil)
	if d := keep(pdf); d.State != "failed" || !strings.Contains(d.Error, "readable PDF") {
		t.Errorf("not a book: %+v", d)
	}

	// What the reader is allowed counts here too (B14.2).
	book := map[string]string{"href": cbz.Href, "kind": cbz.Kind, "title": entry.Title}
	file := at + "/file?" + url.Values{"url": {cbz.Href}, "kind": {"cbz"}}.Encode()
	may(map[string]any{"canUpload": true, "canDownload": false})
	var now catalogList
	reader.json("GET", at+"/page", nil, 200, &now)
	if !now.CanKeep || now.CanDownload {
		t.Errorf("a reader who adds books but doesn't download: %+v", now)
	}
	reader.json("GET", file, nil, 403, nil)
	reader.json("GET", page("3"), nil, 200, nil) // reading goes on
	reader.json("POST", at+"/read", book, 202, nil)
	may(map[string]any{"libraryIds": []int64{app.root("Books").ID}})
	reader.json("POST", at+"/read", book, 403, nil) // they wouldn't see it
	may(map[string]any{"libraryIds": []int64{}})
	may(map[string]any{"maxAge": 13}) // a catalog's books have no age rating
	reader.json("GET", at+"/page", nil, 404, nil)
	reader.json("GET", page("3"), nil, 404, nil)
	now = catalogList{}
	if reader.json("GET", "/api/catalogs", nil, 200, &now); len(now.Catalogs) != 0 {
		t.Errorf("catalogs with an age limit: %+v", now.Catalogs)
	}
	may(map[string]any{"hideUnrated": false})
	reader.json("GET", at+"/page", nil, 200, nil)
	may(map[string]any{"maxAge": nil, "canUpload": false, "canDownload": true})

	// The password changed: the reader is told who can fix it, the admin gets the form.
	password = "newer"
	reader.json("GET", at+"/page", nil, 502, &got)
	if !strings.Contains(got.Error, "admin") {
		t.Error(got.Error)
	}
	admin.json("GET", at+"/page", nil, 403, nil)
	admin.json("POST", at+"/sign-in", map[string]string{"user": "ada", "password": "no"}, 403, nil)
	admin.json("POST", at+"/sign-in", map[string]string{"user": "ada", "password": "newer"}, 200, nil)
	reader.json("GET", at+"/page", nil, 200, nil)

	admin.json("POST", at+"/address", map[string]string{"url": outside.URL + "/missing"}, 404, nil)
	admin.json("POST", at+"/address", map[string]string{"url": address + "?new=1"}, 200, nil)
	reader.json("GET", at+"/page?url="+got.Search, nil, 404, nil) // links from before
	reader.json("PATCH", at, map[string]any{"shared": false}, 403, nil)
	admin.json("PATCH", at, map[string]any{"shared": false, "name": "Mine"}, 200, nil)
	reader.json("GET", at+"/page", nil, 404, nil)
	admin.json("GET", at+"/page", nil, 200, nil)
	admin.json("DELETE", at, nil, 200, &got)
	if len(got.Catalogs) != 0 || len(got.Suggestions) != 2 {
		t.Errorf("after removing it: %+v", got)
	}
}

func TestBookFileName(t *testing.T) {
	for _, c := range [][4]string{
		{"Emma.epub", "x", "epub", "Emma.epub"},
		{"", "What? A/B: C", "cbz", "What A B C.cbz"},
		{".epub", "..", "epub", "Book.epub"},
		{"", strings.Repeat("é", 200), "pdf", strings.Repeat("é", 100) + ".pdf"},
	} {
		if got := bookFileName(c[0], c[1], c[2]); got != c[3] {
			t.Errorf("%q, not %q", got, c[3])
		}
	}
}
