package catalogs

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strings"
	"testing"

	"monterrey/server/internal/store"
)

func TestAddress(t *testing.T) {
	for typed, want := range map[string]string{
		"https://example.org/opds":        "https://example.org/opds",
		"example.org":                     "https://example.org/",
		"192.168.1.20:5000/api/opds/key":  "http://192.168.1.20:5000/api/opds/key",
		"http://kavita:5000/api/opds/k#x": "http://kavita:5000/api/opds/k",
		"nas.local/opds":                  "http://nas.local/opds",
		"http://example.org/opds":         "",
		"https://me:pw@example.org/opds":  "",
		"ftp://example.org":               "",
		"two words":                       "",
		"":                                "",
	} {
		got := ""
		if u, err := Address(typed); err == nil {
			got = u.String()
		}
		if got != want {
			t.Errorf("%q: %q, not %q", typed, got, want)
		}
	}
}

func TestOnlyPublicAddressesAreOutside(t *testing.T) {
	for address, want := range map[string]bool{
		"127.0.0.1:80": false, "10.1.2.3:80": false, "[::1]:80": false, "[::ffff:192.168.1.1]:443": false, "169.254.169.254:80": false,
		"100.100.0.1:80": false, "0.0.0.0:80": false, "[fd00::1]:80": false, "1.1.1.1:443": true, "[2606:4700::1111]:443": true,
	} {
		if err := publicOnly("tcp", address, nil); (err == nil) != want {
			t.Errorf("%s: %v", address, err)
		}
	}
	if !local(netip.MustParseAddr("192.168.0.1")) || localHost("example.org") || !localHost("kavita") {
		t.Error("local names")
	}
}

func TestDigestExamples(t *testing.T) { // from RFC 2617 (3.5) and RFC 7616 (3.9.1)
	for _, c := range []struct{ header, password, nonce, want string }{
		{`Basic realm="x, \"y\"", Digest realm="testrealm@host.com", qop="auth,auth-int", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", opaque="5ccc069c403ebaf9f0171e9517f40e41"`, "Circle Of Life", "0a4f113b", "6629fae49393a05397450978507c4ef1"},
		{`Digest realm="http-auth@example.org", qop="auth, auth-int", algorithm=SHA-256, nonce="7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v", opaque="FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS"`, "Circle of Life", "f2/wE4q74E6zIJEtWaHKaf5wv/H5QzzpXusqGemxURZJ", "753927fa0e85d155564e2e272a28d1802ca10daf4496794697cf8db5856cb6c1"},
	} {
		d := bestDigest(challenges(c.header))
		if d == nil {
			t.Fatal(c.header)
		}
		d.count = 1
		if got := d.answer("Mufasa", c.password, "GET", "/dir/index.html", c.nonce); !strings.Contains(got, `response="`+c.want+`"`) {
			t.Error(got)
		}
	}
	if got := challenges("Negotiate"); len(got) != 1 || got[0].scheme != "negotiate" || len(challenges("")) != 0 {
		t.Error(got)
	}
}

func TestFill(t *testing.T) { // the desktop's cases (opds/tests.rs)
	for template, want := range map[string]string{
		"https://pg.org/?query={searchTerms}&start={startPage?}": "https://pg.org/?query=a%26b%20c&start=",
		"https://x.org/search{?query}":                           "https://x.org/search?query=a%26b%20c",
		"https://x.org/s?lang=en{?query,page}":                   "https://x.org/s?lang=en&query=a%26b%20c",
		"https://x.org/s?q=%7BsearchTerms%7D&n={count}":          "https://x.org/s?q=a%26b%20c&n=25",
		"https://x.org/s?page={startPage}":                       "",
	} {
		if got := fill(template, "a&b c"); got != want {
			t.Errorf("%s: %q", template, got)
		}
	}
}

const page = `<feed xmlns="http://www.w3.org/2005/Atom"><title>Books of secret-key-123456</title>
<link rel="search" type="application/opensearchdescription+xml" href="search.xml"/>
<entry><id>secret-key-123456/1</id><title>Emma</title><author><name>Austen, Jane</name></author>
<link rel="http://opds-spec.org/image" href="cover.jpg" type="image/jpeg"/>
<link rel="http://opds-spec.org/acquisition" href="book" type="application/epub+zip"/></entry></feed>`

func catalog(address string) *store.Catalog {
	return &store.Catalog{ID: "c", Name: "Test", URL: address, Seal: store.NewSeal()}
}

func TestLinksAreSealedAndTheKeyIsHidden(t *testing.T) {
	const base = "/api/opds/secret-key-123456/"
	mux := http.NewServeMux()
	mux.HandleFunc(base+"{$}", func(w http.ResponseWriter, _ *http.Request) { _, _ = io.WriteString(w, page) })
	mux.HandleFunc(base+"search.xml", func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, `<OpenSearchDescription><Url type="application/atom+xml" template="found?q={searchTerms}"/></OpenSearchDescription>`)
	})
	mux.HandleFunc(base+"found", func(w http.ResponseWriter, r *http.Request) {
		_, _ = fmt.Fprintf(w, `<feed><title>Found %s</title></feed>`, r.URL.Query().Get("q"))
	})
	mux.HandleFunc(base+"book", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Disposition", `attachment; filename="Emma.epub"`)
		_, _ = io.WriteString(w, "PK")
	})
	server := httptest.NewServer(mux)
	defer server.Close()
	ctx, cl, c := t.Context(), New(nil), catalog(server.URL+base)
	feed, home, err := cl.Page(ctx, c, "")
	if err != nil || !home {
		t.Fatal(home, err)
	}
	raw, _ := json.Marshal(feed)
	if strings.Contains(string(raw), "secret-key") || strings.Contains(string(raw), "127.0.0.1") {
		t.Errorf("readers get the address: %s", raw)
	}
	if again, _, _ := cl.Page(ctx, c, feed.URL); again == nil || again.Entries[0].Cover != feed.Entries[0].Cover {
		t.Error("the first page by its link, with the same links")
	}
	if found, err := cl.Search(ctx, c, "jane eyre", feed.Search); err != nil || found.Title != "Found jane eyre" {
		t.Error(found, err)
	}
	file, err := cl.Open(ctx, c, feed.Entries[0].Formats[0].Href)
	if err != nil {
		t.Fatal(err)
	}
	if data, _ := io.ReadAll(file.Body); string(data) != "PK" || file.Name != "Emma.epub" {
		t.Error(string(data), file.Name)
	}
	file.Body.Close()

	// A link from another catalog, a plain address and a changed link open nothing.
	other := catalog(server.URL + base)
	for _, link := range []string{seal(other, server.URL), server.URL + base, feed.URL[:len(feed.URL)-2] + "AA", "x"} {
		if _, _, err := cl.Page(ctx, c, link); !errors.Is(err, ErrLink) {
			t.Errorf("%s: %v", link, err)
		}
	}
	// Not the server's own network, unless it's the catalog.
	inside := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { t.Error("a feed's link reached another local server") }))
	defer inside.Close()
	if _, err := cl.Image(ctx, c, seal(c, inside.URL)); err == nil {
		t.Error("another local server")
	}
	server.Close()
	_, _, err = cl.Page(ctx, c, "")
	var failed *Failure
	if !errors.As(err, &failed) || !failed.Offline || strings.Contains(fmt.Sprint(err, failed.cause), "secret-key") {
		t.Error(err)
	}
}

// The password goes to the catalog only once it asks, and never anywhere else.
func TestSigningIn(t *testing.T) {
	var sent []string
	nonce := "one"
	elsewhere := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "" {
			t.Error("the password went to another host")
		}
		_, _ = io.WriteString(w, "<feed><title>Elsewhere</title></feed>")
	})
	home := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		header := r.Header.Get("Authorization")
		sent = append(sent, header)
		switch r.URL.Path {
		case "/basic":
			if user, password, _ := r.BasicAuth(); user != "ada" || password != "pw" {
				w.Header().Set("WWW-Authenticate", `Basic realm="Books"`)
				w.WriteHeader(401)
				return
			}
		case "/digest":
			if !strings.HasPrefix(header, "Digest ") || !strings.Contains(header, `nonce="`+nonce+`"`) {
				w.Header().Set("WWW-Authenticate", `Digest realm="Books", qop="auth", nonce="`+nonce+`"`)
				w.WriteHeader(401)
				return
			}
		case "/away":
			http.Redirect(w, r, "https://elsewhere.example.org/", http.StatusFound)
			return
		case "/oauth":
			if header != "Bearer new" {
				w.Header().Set("Content-Type", authDocument)
				w.WriteHeader(401)
				_, _ = io.WriteString(w, `{"title":"Library","authentication":[{"type":"http://opds-spec.org/auth/oauth/password","links":[{"rel":"authenticate","href":"/token"}],"labels":{"login":"Card"}}]}`)
				return
			}
		case "/token":
			_ = r.ParseForm()
			if r.Form.Get("password") == "pw" {
				_, _ = io.WriteString(w, `{"access_token":"old","refresh_token":"more"}`)
			} else if r.Form.Get("refresh_token") == "more" {
				_, _ = io.WriteString(w, `{"access_token":"new"}`)
			} else {
				w.WriteHeader(400)
			}
			return
		}
		_, _ = io.WriteString(w, "<feed><title>Books</title></feed>")
	})
	cl := New(roundTrip(func(r *http.Request) (*http.Response, error) {
		w := httptest.NewRecorder()
		if r.URL.Hostname() == "elsewhere.example.org" {
			elsewhere(w, r)
		} else {
			home(w, r)
		}
		res := w.Result()
		res.Request = r
		return res, nil
	}))
	ctx := t.Context()
	const site = "https://books.example.org"
	login := &SignIn{User: "ada", Password: "pw"}

	c := catalog(site + "/basic")
	var refused *Failure
	if _, err := cl.Connect(ctx, c, &SignIn{User: "ada", Password: "no"}, ""); !errors.As(err, &refused) || refused.Ask == nil || !refused.Ask.Password || refused.Ask.Token {
		t.Fatalf("%+v", refused)
	}
	sent = nil
	if _, err := cl.Connect(ctx, c, login, ""); err != nil || c.SignIn != WithPassword || len(sent) != 2 || sent[0] != "" {
		t.Error(err, c.SignIn, sent)
	}
	c.URL = site + "/away"
	if feed, _, err := cl.Page(ctx, c, ""); err != nil || feed.Title != "Elsewhere" {
		t.Error(err)
	}

	c = catalog(site + "/digest")
	if _, err := cl.Connect(ctx, c, login, ""); err != nil {
		t.Fatal(err)
	}
	for range 2 { // the second time with a nonce that has run out
		if _, _, err := cl.Page(ctx, c, ""); err != nil {
			t.Error(err)
		}
		nonce = "two"
	}
	for _, header := range sent[2:] {
		if strings.HasPrefix(header, "Basic") && strings.Contains(header, "digest") {
			t.Error("the password was sent to a catalog that uses Digest")
		}
	}

	c = catalog(site + "/oauth")
	c.SignIn, c.Secret = WithOAuth, `{"access":"old","refresh":"more","refreshUrl":"`+site+`/token"}`
	saved := ""
	cl.SaveGrant = func(_ context.Context, _, _, secret string) { saved = secret }
	if _, _, err := cl.Page(ctx, c, ""); err != nil || !strings.Contains(saved, `"access":"new"`) || !strings.Contains(saved, `"refresh":"more"`) {
		t.Error(err, saved)
	}
	if _, err := cl.Connect(ctx, c, &SignIn{Token: "new"}, ""); err != nil || c.SignIn != WithToken || c.Secret != "new" {
		t.Error(err, c)
	}
	refused = nil
	if _, err := cl.Connect(ctx, c, &SignIn{User: "ada", Password: "no"}, ""); !errors.As(err, &refused) || refused.Ask.Title != "Library" || refused.Ask.LoginLabel != "Card" {
		t.Errorf("%+v", refused)
	}
}

type roundTrip func(*http.Request) (*http.Response, error)

func (f roundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestDocumentLink(t *testing.T) {
	at, _ := url.Parse("https://example.com/opds")
	if got := documentLink(`</other>; rel="x", </auth>; rel="http://opds-spec.org/auth/document"`, at); got != "https://example.com/auth" {
		t.Error(got)
	}
}
