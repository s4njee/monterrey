package httpapi

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"testing/fstest"
	"time"

	"monterrey/server/internal/store"
)

type catalogTestClient struct {
	app                        *testApp
	username, password, bearer string
}

func (c catalogTestClient) get(path string, want int, headers ...string) (*http.Response, []byte) {
	t := c.app.t
	t.Helper()
	req, err := http.NewRequest("GET", c.app.srv.URL+path, nil)
	if err != nil {
		t.Fatal(err)
	}
	if c.bearer != "" {
		req.Header.Set("Authorization", "Bearer "+c.bearer)
	}
	if c.username != "" {
		req.SetBasicAuth(c.username, c.password)
	}
	for i := 0; i < len(headers); i += 2 {
		req.Header.Set(headers[i], headers[i+1])
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(res.Body)
	res.Body.Close()
	if err != nil {
		t.Fatal(err)
	}
	if res.StatusCode != want {
		t.Fatalf("GET %s: status %d, want %d: %.500s", path, res.StatusCode, want, body)
	}
	if !strings.Contains(res.Header.Get("Cache-Control"), "no-store") && strings.HasPrefix(path, "/opds") {
		t.Fatalf("catalog response cache control: %q", res.Header.Get("Cache-Control"))
	}
	return res, body
}

type parsedAtomLink struct {
	Rel       string `xml:"rel,attr"`
	Href      string `xml:"href,attr"`
	Type      string `xml:"type,attr"`
	PageCount int    `xml:"http://vaemendis.net/opds-pse/ns count,attr"`
}

type parsedAtomEntry struct {
	ID    string           `xml:"id"`
	Title string           `xml:"title"`
	Links []parsedAtomLink `xml:"link"`
}

type parsedAtom struct {
	XMLName xml.Name          `xml:"http://www.w3.org/2005/Atom feed"`
	Title   string            `xml:"title"`
	Links   []parsedAtomLink  `xml:"link"`
	Entries []parsedAtomEntry `xml:"entry"`
}

func atomLink(t *testing.T, links []parsedAtomLink, rel string) parsedAtomLink {
	t.Helper()
	for _, link := range links {
		if link.Rel == rel {
			return link
		}
	}
	t.Fatalf("no %s link in %+v", rel, links)
	return parsedAtomLink{}
}

func parseAtom(t *testing.T, body []byte) parsedAtom {
	t.Helper()
	var feed parsedAtom
	if err := xml.Unmarshal(body, &feed); err != nil {
		t.Fatalf("cannot parse Atom: %v, %.600s", err, body)
	}
	return feed
}

type parsedCatalog struct {
	Metadata struct {
		Title                      string
		NumberOfItems, CurrentPage int
	}
	Navigation, Links []opdsLink
	Publications      []opdsJSONPublication
}

func parseCatalog(t *testing.T, body []byte) parsedCatalog {
	t.Helper()
	var feed parsedCatalog
	if err := json.Unmarshal(body, &feed); err != nil {
		t.Fatal(err)
	}
	return feed
}

func catalogComic(t *testing.T, path, series, title, number string) {
	t.Helper()
	var data bytes.Buffer
	archive := zip.NewWriter(&data)
	for _, name := range []string{"10.png", "2.png"} {
		w, err := archive.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		width := 420
		if name == "10.png" {
			width = 630
		}
		if err := png.Encode(w, image.NewGray(image.Rect(0, 0, width, 600))); err != nil {
			t.Fatal(err)
		}
	}
	w, err := archive.Create("ComicInfo.xml")
	if err != nil {
		t.Fatal(err)
	}
	var doc struct {
		XMLName               xml.Name `xml:"ComicInfo"`
		Series, Title, Number string
	}
	doc.Series, doc.Title, doc.Number = series, title, number
	if err := xml.NewEncoder(w).Encode(doc); err != nil {
		t.Fatal(err)
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestOPDSNavigationSearchAndComicStreaming(t *testing.T) {
	// Build the catalog from synthetic fixtures, not an existing library.
	uploads := t.TempDir()
	app := newAppWithUploadDir(t, false, fstest.MapFS{"index.html": {Data: []byte("SPA")}}, uploads)
	admin := app.setupAdmin()
	roots := app.sc.Roots()
	open, closed := roots[0], roots[1]
	catalogComic(t, filepath.Join(open.Path, "issue-10.cbz"), "Café & Stories", "Late issue", "10")
	catalogComic(t, filepath.Join(open.Path, "issue-2.cbz"), "Café & Stories", "Early issue", "2")
	catalogComic(t, filepath.Join(closed.Path, "secret.cbz"), "Private Series", "Unlisted issue", "1")
	fixtures := filepath.Join("testdata", "opds")
	for _, fixture := range []string{"epub3.epub", "field-guide.pdf", "ordinary.cbr"} {
		data, err := os.ReadFile(filepath.Join(fixtures, fixture))
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(open.Path, fixture), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for _, root := range roots {
		if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
			t.Fatal(err)
		}
	}
	admin.json("POST", "/api/admin/users", map[string]any{"username": "reader", "password": pw, "libraryIds": []int64{open.ID}}, 201, nil)
	reader := app.device("reader", pw)
	basic := catalogTestClient{app: app, username: "reader", password: pw}
	bearer := catalogTestClient{app: app, bearer: reader.token}
	anon := catalogTestClient{app: app}

	res, _ := anon.get("/opds", 401)
	if !strings.Contains(strings.Join(res.Header.Values("WWW-Authenticate"), ","), "Basic") ||
		!strings.Contains(strings.Join(res.Header.Values("WWW-Authenticate"), ","), "Bearer") {
		t.Fatalf("auth challenges missing: %v", res.Header)
	}
	res, body := basic.get("/opds", 200, "Accept", "application/opds+json;q=0.2, application/atom+xml;q=1")
	if res.Header.Get("Content-Type") != opdsAtomNav {
		t.Fatalf("Atom media type: %v", res.Header)
	}
	root := parseAtom(t, body)
	if root.Title != "Monterrey" || len(root.Entries) != 9 {
		t.Fatalf("wrong root: %+v", root)
	}
	start := atomLink(t, root.Links, "start")
	basic.get(start.Href, 200)
	res, body = bearer.get("/opds", 200, "Accept", "application/opds+json")
	jsonRoot := parseCatalog(t, body)
	if res.Header.Get("Content-Type") != opdsJSON || len(jsonRoot.Navigation) != 9 {
		t.Fatalf("wrong JSON root: %s", body)
	}
	next := bearer.getNavigation(jsonRoot, "Libraries")
	_, body = bearer.get(next.Href, 200)
	lib := parseCatalog(t, body)
	if len(lib.Navigation) != 1 || lib.Navigation[0].Title != open.Name {
		t.Fatalf("library visibility: %s", body)
	}
	listPath := lib.Navigation[0].Href
	_, body = bearer.get(listPath, 200)
	if pubs := parseCatalog(t, body).Publications; len(pubs) != 5 {
		t.Fatalf("wrong publications: %s", body)
	}
	bearer.get(fmt.Sprintf("/opds/v2/library?id=%d", closed.ID), 404)

	_, body = basic.get("/opds/v1/series", 200)
	series := parseAtom(t, body)
	var seriesLink string
	for _, entry := range series.Entries {
		if entry.Title == "Private Series" {
			t.Fatal("private series leaked")
		}
		if entry.Title == "Café & Stories" {
			seriesLink = entry.Links[0].Href
		}
	}
	if seriesLink == "" {
		t.Fatalf("series link missing: %+v", series)
	}
	_, body = basic.get(seriesLink, 200)
	issues := parseAtom(t, body).Entries
	if len(issues) != 2 || !strings.Contains(issues[0].Title, "Early issue") || !strings.Contains(issues[1].Title, "Late issue") {
		t.Fatalf("issues not in number order: %+v", issues)
	}
	bookID := strings.TrimPrefix(issues[0].ID, "urn:monterrey:book:")
	group := "Read & share / 秋"
	reader.json("PUT", "/api/books/"+bookID+"/collection", map[string]any{"name": group, "updatedAt": time.Now().UnixMilli()}, 200, nil)
	_, body = bearer.get("/opds/v2/collections", 200)
	folder := parseCatalog(t, body)
	if len(folder.Navigation) != 1 || folder.Navigation[0].Title != group {
		t.Fatalf("collection missing: %s", body)
	}
	_, body = bearer.get(folder.Navigation[0].Href, 200)
	if saved := parseCatalog(t, body); len(saved.Publications) != 1 || saved.Metadata.Title != group {
		t.Fatalf("collection feed: %s", body)
	}
	_, body = catalogTestClient{app: app, username: "ada", password: pw}.get("/opds/v2/collections", 200)
	if empty := parseCatalog(t, body); empty.Metadata.NumberOfItems != 0 || len(empty.Navigation) != 1 || empty.Navigation[0].Rel != "start" {
		t.Fatal("collection visible to another account")
	}

	_, body = basic.get(atomLink(t, root.Links, "search").Href, 200)
	var searchDoc struct {
		XMLName xml.Name      `xml:"http://a9.com/-/spec/opensearch/1.1/ OpenSearchDescription"`
		URL     opdsSearchURL `xml:"Url"`
	}
	if err := xml.Unmarshal(body, &searchDoc); err != nil {
		t.Fatal(err)
	}
	href := strings.ReplaceAll(searchDoc.URL.Template, "{searchTerms}", url.QueryEscape("EPUB 3"))
	_, body = basic.get(href, 200)
	books := parseAtom(t, body).Entries
	if len(books) != 1 || !strings.Contains(books[0].Title, "EPUB") {
		t.Fatalf("search results: %+v", books)
	}
	jsonSearch := findOPDSLink(t, jsonRoot.Links, "search")
	if !jsonSearch.Templated || !strings.HasSuffix(jsonSearch.Href, "{?query}") {
		t.Fatal("OPDS 2 search template missing")
	}
	_, body = bearer.get(strings.TrimSuffix(jsonSearch.Href, "{?query}")+"?query="+url.QueryEscape("Field Guide"), 200)
	pdfs := parseCatalog(t, body).Publications
	if len(pdfs) != 1 || pdfs[0].Links[0].Type != "application/pdf" {
		t.Fatalf("PDF search: %s", body)
	}
	res, part := bearer.get(pdfs[0].Links[0].Href, 206, "Range", "bytes=0-7")
	if !bytes.HasPrefix(part, []byte("%PDF-")) || len(part) != 8 || res.Header.Get("Content-Range") == "" {
		t.Fatalf("PDF range response: %v", res.Header)
	}
	_, body = basic.get(atomLink(t, books[0].Links, opdsAcq).Href, 200)
	if !bytes.HasPrefix(body, []byte("PK")) {
		t.Fatal("EPUB download was not a ZIP")
	}

	asset := atomLink(t, issues[0].Links, opdsAcq)
	_, body = basic.get(asset.Href, 200)
	if !bytes.HasPrefix(body, []byte("PK")) {
		t.Fatal("CBZ download was not a ZIP")
	}
	cover := atomLink(t, issues[0].Links, opdsThumb)
	basic.get(cover.Href, 200)
	pse := atomLink(t, issues[0].Links, opdsPSE)
	if pse.PageCount != 2 || pse.Type != "image/jpeg" {
		t.Fatalf("invalid PSE link: %+v", pse)
	}
	page := func(n, width string) string {
		return strings.NewReplacer("{pageNumber}", n, "{maxWidth}", width).Replace(pse.Href)
	}
	res, body = basic.get(page("0", "350"), 200)
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(body))
	if err != nil || cfg.Width > 350 || cfg.Height != cfg.Width*600/420 || res.Header.Get("Content-Type") != "image/jpeg" {
		t.Fatalf("first PSE page is not a width-limited JPEG in natural order: %+v, %v", cfg, err)
	}
	_, body = bearer.get(page("1", ""), 200)
	cfg, err = jpeg.DecodeConfig(bytes.NewReader(body))
	if err != nil || cfg.Width != 630 {
		t.Fatalf("second page dimensions: %+v, %v", cfg, err)
	}
	basic.get(page("2", ""), 404)
	basic.get(page("-1", ""), 404)
	basic.get(page("0", "0"), 400)
	basic.get(page("0", "1"), 200)
	anon.get(page("0", "100"), 401)
	anon.get(cover.Href, 401)
	anon.get(asset.Href, 401)

	checkedCBR := false
	for _, pub := range parseCatalogBody(t, bearer, listPath).Publications {
		if pub.Links[0].Type == "application/vnd.comicbook-rar" {
			stream := findOPDSLink(t, pub.Links, opdsPSE)
			if !stream.Templated || stream.Properties == nil || stream.Properties.NumberOfItems == 0 {
				t.Fatal("CBR does not advertise PSE")
			}
			bearer.get(strings.NewReplacer("{pageNumber}", "0", "{maxWidth}", "320").Replace(stream.Href), 200)
			res, body = bearer.get(pub.Links[0].Href, 200)
			if !bytes.HasPrefix(body, []byte("Rar!")) || res.Header.Get("Content-Type") != pub.Links[0].Type {
				t.Fatal("CBR acquisition did not return the archive")
			}
			checkedCBR = true
		}
	}
	if !checkedCBR {
		t.Fatal("CBR acquisition link missing")
	}

	all := catalogTestClient{app: app, username: "ada", password: pw}
	_, body = all.get("/opds/v1/search?q=Private", 200)
	hidden := parseAtom(t, body).Entries
	if len(hidden) != 1 {
		t.Fatal("private fixture not available to admin")
	}
	for _, link := range hidden[0].Links {
		if link.Rel == opdsAcq || link.Rel == opdsThumb {
			basic.get(link.Href, 404)
		}
		if link.Rel == opdsPSE {
			basic.get(strings.NewReplacer("{pageNumber}", "0", "{maxWidth}", "300").Replace(link.Href), 404)
		}
	}
	_, body = basic.get("/opds/v1/search?q=Private", 200)
	if len(parseAtom(t, body).Entries) != 0 {
		t.Fatal("private title leaked through search")
	}
	bearer.get("/opds/v2/recent", 200)
	bearer.get("/opds/v2/all?page=999999999", 400)
	bearer.get("/opds/v2/unknown", 404)
}

func (c catalogTestClient) getNavigation(feed parsedCatalog, title string) opdsLink {
	c.app.t.Helper()
	for _, link := range feed.Navigation {
		if link.Title == title {
			return link
		}
	}
	c.app.t.Fatalf("no %s navigation link", title)
	return opdsLink{}
}

func findOPDSLink(t *testing.T, links []opdsLink, rel string) opdsLink {
	t.Helper()
	for _, link := range links {
		if link.Rel == rel {
			return link
		}
	}
	t.Fatalf("no %s link: %+v", rel, links)
	return opdsLink{}
}

func parseCatalogBody(t *testing.T, c catalogTestClient, path string) parsedCatalog {
	t.Helper()
	_, body := c.get(path, 200)
	return parseCatalog(t, body)
}

func TestOPDSCatalogTokensAndPasswordChanges(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	admin.json("POST", "/api/admin/users", map[string]any{"username": "reader", "password": pw}, 201, nil)
	account := app.device("reader", pw)
	// An ordinary web session alone does not authorize an OPDS request, and
	// token creation requires CSRF protection for that session.
	admin.json("GET", "/opds", nil, 401, nil)
	admin.csrf = false
	admin.json("POST", "/api/me/opds-tokens", map[string]any{"name": "Tablet"}, 403, nil)
	admin.csrf = true
	account.json("POST", "/api/me/opds-tokens", map[string]any{"name": "   "}, 400, nil)
	var created struct {
		Token  string
		Device store.Token
	}
	account.json("POST", "/api/me/opds-tokens", map[string]any{"name": "  Tablet  "}, 201, &created)
	if !strings.HasPrefix(created.Token, opdsTokenPrefix) || created.Device.Scope != "opds" || created.Device.Name != "Tablet" {
		t.Fatal("catalog token was not issued")
	}
	var devices []store.Token
	account.json("GET", "/api/me/devices", nil, 200, &devices)
	if !slices.ContainsFunc(devices, func(d store.Token) bool { return d.ID == created.Device.ID && d.Scope == "opds" }) {
		t.Fatal("catalog token not shown amongst revocable devices")
	}
	var stored string
	if err := app.st.DB.QueryRow("SELECT token_hash FROM tokens WHERE id = ?", created.Device.ID).Scan(&stored); err != nil || stored == created.Token {
		t.Fatal("secret was not stored as a hash")
	}
	catalogTestClient{app: app, username: "READER", password: created.Token}.get("/opds/v1/", 200)
	catalogTestClient{app: app, bearer: created.Token}.get("/opds/v2/", 200)
	catalogTestClient{app: app, username: "ada", password: created.Token}.get("/opds", 401)
	catalogTestClient{app: app, username: "reader", password: account.token}.get("/opds", 401)
	scoped := &client{app: app, token: created.Token}
	scoped.json("GET", "/api/books", nil, 403, nil)
	scoped.json("POST", "/api/me/opds-tokens", map[string]any{"name": "Can't issue another"}, 403, nil)
	scoped.json("POST", "/api/admin/scan", nil, 403, nil)
	account.json("DELETE", fmt.Sprintf("/api/me/devices/%d", created.Device.ID), nil, 204, nil)
	catalogTestClient{app: app, bearer: created.Token}.get("/opds", 401)

	basic := catalogTestClient{app: app, username: "reader", password: pw}
	basic.get("/opds", 200)
	basic.get("/opds", 200) // exercise the successful Basic cache
	account.json("POST", "/api/me/password", map[string]any{"current": pw, "new": "a newer password"}, 204, nil)
	basic.get("/opds", 401)
	res, _ := catalogTestClient{app: app, username: "reader", password: "a newer password"}.get("/opds", 200)
	if res.Header.Get("Set-Cookie") != "" {
		t.Fatal("Basic created a web session")
	}
	for i := 0; i < 5; i++ {
		catalogTestClient{app: app, username: "absent", password: "bad password"}.get("/opds", 401)
	}
	res, _ = catalogTestClient{app: app, username: "absent", password: "bad password"}.get("/opds", 429)
	if res.Header.Get("Retry-After") == "" {
		t.Fatal("Basic authentication was not rate limited")
	}
}

func TestOPDSPaginationAndRecent(t *testing.T) {
	app := newApp(t, false, nil)
	ctx := context.Background()
	app.setupAdmin()
	root := app.sc.Roots()[0]
	for i := 0; i < 53; i++ {
		_, err := app.st.SaveBook(ctx, &store.Book{LibraryID: root.ID, RelPath: fmt.Sprintf("Volume-%02d.epub", i),
			Format: "epub", Fingerprint: fmt.Sprintf("%032x", i), Title: fmt.Sprintf("Volume %02d", i), SortTitle: fmt.Sprintf("volume %02d", i)})
		if err != nil {
			t.Fatal(err)
		}
	}
	if _, err := app.st.DB.Exec(`UPDATE books SET added_at = ? WHERE title = 'Volume 52'`, int64(1)<<40); err != nil {
		t.Fatal(err)
	}
	recent := catalogTestClient{app: app, bearer: app.device("ada", pw).token}
	feed := parseCatalogBody(t, recent, "/opds/v2/recent")
	if feed.Metadata.NumberOfItems != 53 || len(feed.Publications) != 50 || feed.Publications[0].Metadata["title"] != "Volume 52" {
		t.Fatal("recent order or page size is wrong")
	}
	next := findOPDSLink(t, feed.Links, "next")
	page := parseCatalogBody(t, recent, next.Href)
	if page.Metadata.CurrentPage != 2 || len(page.Publications) != 3 || findOPDSLink(t, page.Links, "previous").Href != "/opds/v2/recent" {
		t.Fatalf("pagination links wrong: %+v", page)
	}
	_, body := recent.get("/opds/v1/search?q=Volume&page=2", 200)
	atom := parseAtom(t, body)
	if atomLink(t, atom.Links, "previous").Href != "/opds/v1/search?q=Volume" || len(atom.Entries) != 3 {
		t.Fatalf("Atom search pagination wrong: %+v", atom)
	}
}

func TestOPDSShelvesListsAndMarks(t *testing.T) {
	app, admin, ids := comicApp(t, "")
	client := catalogTestClient{app: app, username: "ada", password: pw}
	started, finished, wanted := ids["Bleach Vol. 1"], ids["Naruto Vol. 1"], ids["Naruto Vol. 2"]
	ctx := context.Background()
	me, err := app.st.UserByName(ctx, "ada")
	if err != nil {
		t.Fatal(err)
	}
	book, err := app.st.BookForUser(ctx, me.ID, started)
	if err != nil {
		t.Fatal(err)
	}
	pages := len(book.Pages)
	admin.json("PUT", "/api/books/"+started+"/state", map[string]any{"status": "reading"}, 200, nil)
	admin.json("PUT", "/api/books/"+finished+"/state", map[string]any{"status": "finished"}, 200, nil)
	admin.json("PUT", "/api/books/"+wanted+"/state", map[string]any{"status": "want"}, 200, nil)
	if _, err := app.st.DB.Exec(`UPDATE user_books SET total_progression = 0.4, last_opened_at = 1700000000 WHERE book_id = ?`, started); err != nil {
		t.Fatal(err)
	}
	var list listDetail
	admin.json("POST", "/api/lists", map[string]any{"name": "Z to A", "entries": []map[string]any{{"bookId": wanted}, {"bookId": started}}}, 201, &list)

	titles := func(path string) (out []string) {
		_, body := client.get(path, 200)
		for _, e := range parseAtom(t, body).Entries {
			out = append(out, e.Title)
		}
		return out
	}
	for path, want := range map[string][]string{
		"/opds/v1/reading":                       {"Bleach Vol. 1"},
		"/opds/v1/finished":                      {"Naruto Vol. 1"},
		"/opds/v1/want":                          {"Naruto Vol. 2"},
		"/opds/v1/lists":                         {"Z to A"},
		"/opds/v1/lists?id=" + list.ID:           {"Naruto Vol. 2", "Bleach Vol. 1"},
		"/opds/v1/reading?marks=1":               {"◔ Bleach Vol. 1"},
		"/opds/v1/finished?marks=1":              {"⬤ Naruto Vol. 1"},
		"/opds/v1/want?marks=1":                  {"Naruto Vol. 2"},
		"/opds/v1/search?marks=1&q=Bleach+Vol+1": {"◔ Bleach Vol. 1"},
	} {
		if got := titles(path); !slices.Equal(got, want) {
			t.Errorf("%s = %q, want %q", path, got, want)
		}
	}

	// Marks stay on from page to page, and a comic's stream says where you are.
	_, body := client.get("/opds/v1/?marks=1", 200)
	for _, e := range parseAtom(t, body).Entries {
		if !strings.Contains(e.Links[0].Href, "marks=1") {
			t.Errorf("%s loses the marks: %s", e.Title, e.Links[0].Href)
		}
	}
	_, body = client.get("/opds/v1/search.xml?marks=1", 200)
	if !strings.Contains(string(body), "/opds/v1/search?marks=1&amp;q={searchTerms}") {
		t.Errorf("search template = %s", body)
	}
	_, body = client.get("/opds/v1/reading", 200)
	if want := fmt.Sprintf(`pse:lastRead="%d" pse:lastReadDate="2023-11-14T22:13:20Z"`, (pages*4+9)/10); !strings.Contains(string(body), want) {
		t.Errorf("no %s in %s", want, body)
	}
	_, body = client.get("/opds/v1/want", 200)
	if strings.Contains(string(body), "lastRead") {
		t.Error("an unread comic has a last page read")
	}

	// Shelves of shelves show a small cover each.
	for _, section := range []string{"series", "lists"} {
		_, body = client.get("/opds/v1/"+section, 200)
		cover := atomLink(t, parseAtom(t, body).Entries[0].Links, opdsThumb)
		client.get(cover.Href, 200)
	}

	// Someone else's private list stays private, and the new shelves are each reader's own.
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bob", "password": pw}, 201, nil)
	client.username = "bob"
	client.get("/opds/v1/lists?id="+list.ID, 404)
	if got := titles("/opds/v1/finished"); len(got) != 0 {
		t.Errorf("bob has finished %q", got)
	}
}

func TestOPDSAuthenticationDocument(t *testing.T) {
	app := newApp(t, false, nil)
	app.setupAdmin()
	anon := catalogTestClient{app: app}
	res, body := anon.get("/opds/v2/", 401)
	if res.Header.Get("Content-Type") != opdsAuthType || !strings.Contains(res.Header.Get("Link"), "<"+app.srv.URL+"/opds/auth>") {
		t.Fatalf("headers = %v", res.Header)
	}
	_, public := anon.get("/opds/auth", 200)
	for _, data := range [][]byte{body, public} {
		var doc struct {
			ID, Title      string
			Authentication []struct{ Type string }
		}
		if err := json.Unmarshal(data, &doc); err != nil || doc.ID != app.srv.URL+"/opds/auth" || doc.Title == "" ||
			len(doc.Authentication) != 1 || doc.Authentication[0].Type != "http://opds-spec.org/auth/basic" {
			t.Fatalf("document = %s (%v)", data, err)
		}
	}
}
