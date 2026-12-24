package catalogs

import (
	"cmp"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"

	"monterrey/server/internal/store"
)

const (
	maxFeed     = 8 << 20
	maxImage    = 4 << 20
	maxPage     = 64 << 20
	maxDocument = 64 << 10
	// MaxBook is the largest file taken from a catalog: comics can be large.
	MaxBook = 1 << 30

	maxRedirects = 5
	feedTimeout  = 45 * time.Second
	bookTimeout  = 30 * time.Minute

	acceptFeed = "application/atom+xml;profile=opds-catalog, application/atom+xml;q=0.9, application/opds+json;q=0.8, application/json;q=0.7, application/xml;q=0.6, */*;q=0.1"
)

// Failure is why a catalog couldn't be read. Its text has no address in it, since that
// can hold a key.
type Failure struct {
	Reason string
	Status int  // the catalog's own answer, if it gave one
	Ask    *Ask // how to sign in, when it wants that
	// Offline is a catalog that can't be reached.
	Offline bool
	cause   error
}

func (f *Failure) Error() string { return f.Reason }
func (f *Failure) Unwrap() error { return f.cause }

// Missing is a page or file the catalog doesn't have.
func (f *Failure) Missing() bool {
	return f.Status == http.StatusNotFound || f.Status == http.StatusGone
}

var (
	errAddress = errors.New("enter the catalog's address, such as https://example.org/opds")
	// ErrLink is a link this server didn't give out, or gave out before the catalog's
	// address changed.
	ErrLink = errors.New("this link has expired; open the catalog again")
)

func offline(err error) *Failure {
	var u *url.Error
	if errors.As(err, &u) {
		err = u.Err // without the address
	}
	return &Failure{Reason: "the catalog couldn't be reached; try again later", Offline: true, cause: err}
}

func invalid(reason string) *Failure { return &Failure{Reason: reason} }

// Client asks catalogs for their pages, covers and books. Readers name them by sealed
// links, so they can't make the server fetch an address no catalog offered.
type Client struct {
	// SaveGrant keeps an OAuth token that replaced an old one.
	SaveGrant func(ctx context.Context, id, old, secret string)

	own, outside http.RoundTripper

	mu        sync.Mutex
	signers   map[string]*signer
	templates map[string]string // search templates by their description's address
}

// New returns a client. transport is for tests; nil uses the network.
func New(transport http.RoundTripper) *Client {
	c := &Client{own: transport, outside: transport, signers: map[string]*signer{}, templates: map[string]string{}}
	if transport == nil {
		c.own = network(nil)
		c.outside = outside{direct: network(publicOnly), proxied: c.own}
	}
	return c
}

func network(control func(network, address string, c syscall.RawConn) error) *http.Transport {
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.DialContext = (&net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second, Control: control}).DialContext
	t.ResponseHeaderTimeout = time.Minute
	return t
}

// outside reaches addresses a catalog linked to. Through a proxy the server can't see
// where a name leads, so only names and addresses that are plainly local are refused.
type outside struct{ direct, proxied http.RoundTripper }

func (o outside) RoundTrip(r *http.Request) (*http.Response, error) {
	if proxy, err := http.ProxyFromEnvironment(r); err != nil || proxy == nil {
		return o.direct.RoundTrip(r)
	}
	if localHost(r.URL.Hostname()) {
		return nil, errInside
	}
	return o.proxied.RoundTrip(r)
}

var errInside = errors.New("the catalog linked to an address on this server's own network")

// publicOnly keeps a feed from using this server to reach its own network: only the
// address an admin typed may be on it.
func publicOnly(_, address string, _ syscall.RawConn) error {
	at, err := netip.ParseAddrPort(address)
	if err != nil {
		return err
	}
	if local(at.Addr()) {
		return errInside
	}
	return nil
}

var sharedRange = netip.MustParsePrefix("100.64.0.0/10")

func local(a netip.Addr) bool {
	a = a.Unmap()
	return !a.IsGlobalUnicast() || a.IsPrivate() || sharedRange.Contains(a)
}

// localHost is a name or address on the server's own network. A name without a dot is
// one there, such as another container's.
func localHost(host string) bool {
	if a, err := netip.ParseAddr(host); err == nil {
		return local(a)
	}
	return !strings.Contains(host, ".") || strings.HasSuffix(host, ".local")
}

// Address checks an address an admin typed. Plain http is only for the local network;
// without a scheme, local hosts get http.
func Address(typed string) (*url.URL, error) {
	typed = strings.TrimSpace(typed)
	if typed == "" || len(typed) > 2000 || strings.ContainsFunc(typed, unicode.IsSpace) {
		return nil, errAddress
	}
	explicit := strings.Contains(typed, "://")
	if !explicit {
		typed = "https://" + typed
	}
	u, err := url.Parse(typed)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" {
		return nil, errAddress
	}
	if u.User != nil {
		return nil, errors.New("enter the user name and password in their own fields, not in the address")
	}
	near := localHost(u.Hostname())
	if u.Scheme == "http" && !near {
		return nil, errors.New("use an https address for a catalog outside your local network")
	}
	if !explicit && near {
		u.Scheme = "http"
	}
	u.Fragment = ""
	if u.Path == "" {
		u.Path = "/"
	}
	return u, nil
}

// ---- Sealed links ---------------------------------------------------------------------

func sealer(c *store.Catalog) cipher.AEAD {
	block, err := aes.NewCipher(c.Seal)
	if err == nil {
		if aead, err := cipher.NewGCM(block); err == nil {
			return aead
		}
	}
	panic(err) // the seal is 32 bytes (store.NewSeal)
}

// seal encrypts a link, the same way each time so a browser can cache covers by it.
func seal(c *store.Catalog, link string) string {
	if link == "" {
		return ""
	}
	mac := hmac.New(sha256.New, c.Seal)
	mac.Write([]byte(link))
	aead := sealer(c)
	nonce := mac.Sum(nil)[:aead.NonceSize()]
	return base64.RawURLEncoding.EncodeToString(aead.Seal(nonce, nonce, []byte(link), nil))
}

func unseal(c *store.Catalog, sealed string) (string, error) {
	data, err := base64.RawURLEncoding.DecodeString(sealed)
	aead := sealer(c)
	if err != nil || len(data) < aead.NonceSize() {
		return "", ErrLink
	}
	link, err := aead.Open(nil, data[:aead.NonceSize()], data[aead.NonceSize():], nil)
	if err != nil {
		return "", ErrLink
	}
	return string(link), nil
}

func unsealURL(c *store.Catalog, sealed string) (*url.URL, error) {
	link, err := unseal(c, sealed)
	if err != nil {
		return nil, err
	}
	u, err := url.Parse(link)
	if err != nil {
		return nil, ErrLink
	}
	return u, nil
}

// hide seals a feed's links, and takes the parts of the address that may be a key out of
// its text.
func hide(c *store.Catalog, f *Feed) {
	var keys []string
	if u, err := url.Parse(c.URL); err == nil {
		parts := strings.Split(u.Path, "/")
		for _, values := range u.Query() {
			parts = append(parts, values...)
		}
		for _, p := range parts {
			if len(p) >= 12 {
				keys = append(keys, p, "…")
			}
		}
	}
	scrub := strings.NewReplacer(keys...)
	link := func(s *string) { *s = seal(c, *s) }
	words := func(texts ...*string) {
		for _, s := range texts {
			*s = scrub.Replace(*s)
		}
	}
	links := func(list []Link) {
		for i := range list {
			link(&list[i].Href)
			words(&list[i].Title, &list[i].About)
		}
	}
	entries := func(list []Entry) {
		for i := range list {
			e := &list[i]
			words(&e.ID, &e.Title, &e.Summary)
			for j := range e.Authors {
				words(&e.Authors[j])
			}
			link(&e.Cover)
			link(&e.Open)
			links(e.Related)
			for j := range e.Formats {
				link(&e.Formats[j].Href)
				words(&e.Formats[j].Label)
			}
			for j := range e.OtherFormats {
				words(&e.OtherFormats[j])
			}
			if e.Pages != nil {
				e.Pages.At = e.Pages.resume()
				link(&e.Pages.Href)
			}
		}
	}
	for _, s := range []*string{&f.URL, &f.Next, &f.Previous, &f.Search} {
		link(s)
	}
	words(&f.Title)
	links(f.Navigation)
	entries(f.Entries)
	for i := range f.Groups {
		words(&f.Groups[i].Title)
		link(&f.Groups[i].Href)
		links(f.Groups[i].Navigation)
		entries(f.Groups[i].Entries)
	}
	for i := range f.Facets {
		words(&f.Facets[i].Title)
		links(f.Facets[i].Links)
	}
}

// ---- Asking a catalog -------------------------------------------------------------------

// Page loads the page a sealed link names, or the first page for "". home is whether it
// is the first page.
func (cl *Client) Page(ctx context.Context, c *store.Catalog, link string) (f *Feed, home bool, err error) {
	target := c.URL
	if link != "" {
		if target, err = unseal(c, link); err != nil {
			return nil, false, err
		}
	}
	f, err = cl.show(ctx, c, target)
	return f, target == c.URL, err
}

func (cl *Client) show(ctx context.Context, c *store.Catalog, target string) (*Feed, error) {
	u, err := url.Parse(target)
	if err != nil {
		return nil, invalid("the catalog has a link that can't be used")
	}
	var feed *Feed
	err = cl.signedIn(ctx, c, func(s *signer) error {
		feed, err = cl.load(ctx, c, u, s)
		return err
	})
	if err != nil {
		return nil, err
	}
	feed.Search = cmp.Or(feed.Search, c.Search)
	hide(c, feed)
	return feed, nil
}

// Search looks for q with a page's sealed search link.
func (cl *Client) Search(ctx context.Context, c *store.Catalog, q, link string) (*Feed, error) {
	target := c.Search
	if link != "" {
		var err error
		if target, err = unseal(c, link); err != nil {
			return nil, err
		}
	}
	if target == "" {
		return nil, invalid("this catalog doesn't offer search")
	}
	if !strings.Contains(target, "{") {
		found, err := cl.description(ctx, c, target)
		if err != nil && (c.Search == "" || c.Search == target) {
			return nil, err
		}
		target = cmp.Or(found, c.Search)
	}
	filled := fill(target, q)
	if filled == "" {
		return nil, invalid("the catalog has a search link that can't be used")
	}
	return cl.show(ctx, c, filled)
}

// description reads the address template of an OpenSearch description.
func (cl *Client) description(ctx context.Context, c *store.Catalog, address string) (string, error) {
	cl.mu.Lock()
	known := cl.templates[address]
	cl.mu.Unlock()
	if known != "" {
		return known, nil
	}
	u, err := url.Parse(address)
	if err != nil {
		return "", ErrLink
	}
	err = cl.signedIn(ctx, c, func(s *signer) error {
		data, res, err := cl.read(ctx, c, u, s, "application/opensearchdescription+xml, application/xml;q=0.9", maxFeed)
		if err != nil {
			return err
		}
		if known = template(res.at, searchTemplate(data)); known == "" {
			return invalid("the catalog's search description can't be read")
		}
		return nil
	})
	if err != nil {
		return "", err
	}
	cl.mu.Lock()
	defer cl.mu.Unlock()
	if len(cl.templates) > 100 {
		clear(cl.templates)
	}
	cl.templates[address] = known
	return known, nil
}

// Image loads a cover by its sealed link.
func (cl *Client) Image(ctx context.Context, c *store.Catalog, link string) (data []byte, err error) {
	u, err := unsealURL(c, link)
	if err != nil {
		return nil, err
	}
	err = cl.signedIn(ctx, c, func(s *signer) error {
		data, _, err = cl.read(ctx, c, u, s, "image/*", maxImage)
		return err
	})
	return data, err
}

// resume is the page a comic started elsewhere goes on from. The desktop has the same rule
// (desktop/core/src/opds/stream.rs).
func (p *Pages) resume() *uint64 {
	if p.LastRead == nil || *p.LastRead == 0 || *p.LastRead >= p.Count {
		return nil
	}
	at := *p.LastRead
	if !strings.Contains(p.Href, "chapterId=") {
		at-- // Kavita counts pages read; others say which page, from 1
	}
	return &at
}

// PageImage loads one page of a comic, counted from 0, by the sealed link to its pages.
func (cl *Client) PageImage(ctx context.Context, c *store.Catalog, link string, n int) (data []byte, err error) {
	template, err := unseal(c, link)
	if err != nil {
		return nil, err
	}
	if !strings.Contains(template, "{pageNumber}") {
		return nil, ErrLink
	}
	u, err := url.Parse(strings.NewReplacer("{pageNumber}", strconv.Itoa(n), "{maxWidth}", "2400").Replace(template))
	if err != nil {
		return nil, ErrLink
	}
	// Kavita moves the reader's place with every page it sends, also the ones fetched ahead.
	if u.Query().Has("chapterId") {
		u.RawQuery += "&saveProgress=false"
	}
	err = cl.signedIn(ctx, c, func(s *signer) error {
		data, _, err = cl.read(ctx, c, u, s, "image/*", maxPage)
		return err
	})
	return data, err
}

// File is a book being downloaded. Its Body ends with an error past MaxBook.
type File struct {
	Body io.ReadCloser
	Size int64  // -1 when the catalog didn't say
	Name string // what the catalog calls it, or ""
}

// Open starts downloading a book by its sealed link. Closing Body ends it.
func (cl *Client) Open(ctx context.Context, c *store.Catalog, link string) (*File, error) {
	u, err := unsealURL(c, link)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, bookTimeout)
	var file *File
	err = cl.signedIn(ctx, c, func(s *signer) error {
		res, err := cl.get(ctx, c, u, s, "*/*")
		if err != nil {
			return err
		}
		if res.ContentLength > MaxBook {
			res.Body.Close()
			return errTooLarge
		}
		_, params, _ := mime.ParseMediaType(res.Header.Get("Content-Disposition"))
		file = &File{Body: &book{ReadCloser: res.Body, left: MaxBook, cancel: cancel}, Size: res.ContentLength, Name: params["filename"]}
		return nil
	})
	if err != nil {
		cancel()
		return nil, err
	}
	return file, nil
}

var errTooLarge = invalid("this is larger than Cafe downloads from a catalog")

type book struct {
	io.ReadCloser
	left   int64
	cancel func()
}

func (b *book) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	if b.left -= int64(n); b.left < 0 {
		return 0, errTooLarge
	}
	if err != nil && !errors.Is(err, io.EOF) {
		err = offline(err)
	}
	return n, err
}

func (b *book) Close() error {
	defer b.cancel()
	return b.ReadCloser.Close()
}

// Connect loads a page with a sign-in someone typed, or none, and sets how c signs in.
// It swaps the password for a token when the catalog works that way.
func (cl *Client) Connect(ctx context.Context, c *store.Catalog, typed *SignIn, link string) (*Feed, error) {
	target := c.URL
	if link != "" {
		if sealed, err := unseal(c, link); err == nil {
			target = sealed
		}
	}
	at, err := url.Parse(target)
	if err != nil {
		return nil, errAddress
	}
	first, err := url.Parse(c.URL)
	if err != nil {
		return nil, errAddress
	}
	c.Username, c.SignIn, c.Secret = "", "", ""
	if typed == nil {
		return cl.load(ctx, c, at, nil)
	}
	feed, err := cl.load(ctx, c, at, &signer{origin: origin(first), SignIn: *typed})
	if err == nil {
		c.Username, c.SignIn, c.Secret = typed.User, WithPassword, typed.Password
		if typed.Token != "" {
			c.SignIn, c.Secret = WithToken, typed.Token
		}
		return feed, nil
	}
	var refused *Failure
	if !errors.As(err, &refused) || refused.Ask == nil || refused.Ask.authenticate == "" || refused.Ask.basic || typed.Token != "" {
		return nil, err
	}
	g, failure := cl.exchange(ctx, c, refused.Ask.authenticate, url.Values{"grant_type": {"password"}, "username": {typed.User}, "password": {typed.Password}})
	if failure != nil {
		if failure.Status == 400 || failure.Status == 401 || failure.Status == 403 {
			return nil, err
		}
		return nil, failure
	}
	g.RefreshURL = cmp.Or(refused.Ask.refresh, refused.Ask.authenticate)
	feed, err = cl.load(ctx, c, at, &signer{origin: origin(first), SignIn: SignIn{Token: g.Access}})
	if err != nil {
		return nil, err
	}
	secret, _ := json.Marshal(g)
	c.Username, c.SignIn, c.Secret = typed.User, WithOAuth, string(secret)
	return feed, nil
}

// signedIn runs ask with the catalog's sign-in, and once more with a new token when an
// OAuth one has run out.
func (cl *Client) signedIn(ctx context.Context, c *store.Catalog, ask func(*signer) error) error {
	s := cl.signer(c)
	err := ask(s)
	var refused *Failure
	if c.SignIn != WithOAuth || !errors.As(err, &refused) || refused.Ask == nil {
		return err
	}
	var g grant
	if json.Unmarshal([]byte(c.Secret), &g) != nil || g.Refresh == "" || g.RefreshURL == "" {
		return err
	}
	fresh, failure := cl.exchange(ctx, c, g.RefreshURL, url.Values{"grant_type": {"refresh_token"}, "refresh_token": {g.Refresh}})
	if failure != nil {
		return err
	}
	g.Access, g.Refresh = fresh.Access, cmp.Or(fresh.Refresh, g.Refresh)
	secret, _ := json.Marshal(g)
	if cl.SaveGrant != nil {
		cl.SaveGrant(ctx, c.ID, c.Secret, string(secret))
	}
	c.Secret = string(secret)
	return ask(cl.signer(c))
}

func (cl *Client) signer(c *store.Catalog) *signer {
	u, err := url.Parse(c.URL)
	if err != nil || c.SignIn == "" {
		return nil
	}
	in := SignIn{User: c.Username, Password: c.Secret}
	switch c.SignIn {
	case WithToken:
		in = SignIn{Token: c.Secret}
	case WithOAuth:
		var g grant
		_ = json.Unmarshal([]byte(c.Secret), &g)
		in = SignIn{Token: g.Access}
	}
	cl.mu.Lock()
	defer cl.mu.Unlock()
	s := cl.signers[c.ID]
	if s == nil || s.SignIn != in || s.origin != origin(u) {
		s = &signer{origin: origin(u), SignIn: in}
		cl.signers[c.ID] = s
	}
	return s
}

// Forget drops what's remembered about a catalog that was removed.
func (cl *Client) Forget(id string) {
	cl.mu.Lock()
	defer cl.mu.Unlock()
	delete(cl.signers, id)
}

// ---- Fetching ---------------------------------------------------------------------------

func (cl *Client) load(ctx context.Context, c *store.Catalog, u *url.URL, s *signer) (*Feed, error) {
	data, res, err := cl.read(ctx, c, u, s, acceptFeed, maxFeed)
	if err != nil {
		return nil, err
	}
	feed, err := parse(data, res.mime, res.at)
	if err != nil {
		return nil, invalid("this address isn't an OPDS catalog; check it, or ask whoever runs the catalog for its OPDS address")
	}
	return feed, nil
}

type answered struct {
	at   *url.URL // after redirects
	mime string
}

func (cl *Client) read(ctx context.Context, c *store.Catalog, u *url.URL, s *signer, accept string, limit int64) ([]byte, answered, error) {
	ctx, cancel := context.WithTimeout(ctx, feedTimeout)
	defer cancel()
	res, err := cl.get(ctx, c, u, s, accept)
	if err != nil {
		return nil, answered{}, err
	}
	defer res.Body.Close()
	data, err := io.ReadAll(io.LimitReader(res.Body, limit+1))
	if err != nil {
		return nil, answered{}, offline(err)
	}
	if int64(len(data)) > limit {
		return nil, answered{}, errTooLarge
	}
	return data, answered{res.Request.URL, strings.ToLower(res.Header.Get("Content-Type"))}, nil
}

// transport is the network a request may use: the catalog's own host may be on the local
// one, other addresses it links to may not.
func (cl *Client) transport(c *store.Catalog, u *url.URL) http.RoundTripper {
	own, err := url.Parse(c.URL)
	if err == nil && strings.EqualFold(own.Hostname(), u.Hostname()) && (own.Port() == u.Port() || u.Port() == "") {
		return cl.own
	}
	return cl.outside
}

// get asks for u, following redirects. The sign-in goes only to the catalog's own origin.
func (cl *Client) get(ctx context.Context, c *store.Catalog, u *url.URL, s *signer, accept string) (*http.Response, error) {
	retried, signed := false, false
	var described *Ask // what the first refusal said; the one after a wrong password may say less
	for redirects := 0; ; {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
		if err != nil {
			return nil, invalid("the catalog has a link that can't be used")
		}
		req.Header.Set("Accept", accept)
		req.Header.Set("User-Agent", "Cafe (self-hosted reader)")
		at := s
		if s != nil && s.origin != origin(u) {
			at = nil
		}
		if at != nil {
			if header := at.header(u); header != "" {
				req.Header.Set("Authorization", header)
			}
		}
		res, err := cl.transport(c, u).RoundTrip(req)
		if err != nil {
			return nil, offline(err)
		}
		switch status := res.StatusCode; {
		case slices.Contains([]int{301, 302, 303, 307, 308}, status):
			res.Body.Close()
			if redirects++; redirects > maxRedirects {
				return nil, invalid("the catalog redirected too many times")
			}
			next, err := u.Parse(res.Header.Get("Location"))
			if err != nil || res.Header.Get("Location") == "" || !follows(u, next) {
				return nil, invalid("the catalog sent the request to an address Cafe won't follow")
			}
			u, retried = next, false
		case status == http.StatusUnauthorized || status == http.StatusForbidden:
			asked, ask := cl.refusal(ctx, c, res)
			if status == http.StatusUnauthorized && at != nil && at.answer(asked, retried) {
				retried, described = true, ask
				continue
			}
			if described != nil && ask.Title == "" {
				ask = described
			}
			return nil, &Failure{Reason: "the catalog wants a sign-in", Status: status, Ask: ask}
		case status < 200 || status > 299:
			res.Body.Close()
			f := &Failure{Reason: fmt.Sprintf("the catalog answered with an error (%d); try again later", status), Status: status}
			if f.Missing() {
				f.Reason = "the catalog doesn't have this any more"
			}
			return nil, f
		case at != nil && !signed && !at.known():
			// A page anyone can see may have more on it for someone signed in.
			res.Body.Close()
			signed = true
			at.useBasic()
		default:
			return res, nil
		}
	}
}

func follows(from, to *url.URL) bool {
	return to.Host != "" && (to.Scheme == "https" || (to.Scheme == "http" && (from.Scheme == "http" || localHost(to.Hostname()))))
}

// refusal reads how a catalog wants to be signed in to, and closes res.
func (cl *Client) refusal(ctx context.Context, c *store.Catalog, res *http.Response) ([]challenge, *Ask) {
	defer res.Body.Close()
	var asked []challenge
	for _, header := range res.Header.Values("WWW-Authenticate") {
		asked = append(asked, challenges(header)...)
	}
	at := res.Request.URL
	var document []byte
	if strings.HasPrefix(strings.ToLower(res.Header.Get("Content-Type")), authDocument) {
		document, _ = io.ReadAll(io.LimitReader(res.Body, maxDocument))
	} else {
		for _, header := range res.Header.Values("Link") {
			u, err := url.Parse(documentLink(header, at))
			if err != nil || !secure(u) {
				continue
			}
			req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
			if err != nil {
				continue
			}
			req.Header.Set("Accept", authDocument)
			if answer, err := cl.transport(c, u).RoundTrip(req); err == nil {
				if answer.StatusCode == http.StatusOK {
					document, _ = io.ReadAll(io.LimitReader(answer.Body, maxDocument))
				}
				answer.Body.Close()
				at = u
				break
			}
		}
	}
	ask := newAsk(asked, document, at)
	if len(asked) == 0 && ask.basic { // some offer Basic only in their document
		asked = append(asked, challenge{scheme: "basic"})
	}
	return asked, ask
}

// secure is an address a catalog's sign-in may point to.
func secure(u *url.URL) bool {
	return u.Host != "" && (u.Scheme == "https" || (u.Scheme == "http" && localHost(u.Hostname())))
}

// exchange gets an OAuth token for a password or a refresh token (RFC 6749).
func (cl *Client) exchange(ctx context.Context, c *store.Catalog, address string, form url.Values) (*grant, *Failure) {
	unusable := invalid("the catalog's sign-in didn't answer in a way Cafe can use")
	u, err := url.Parse(address)
	if err != nil || !secure(u) {
		return nil, unusable
	}
	ctx, cancel := context.WithTimeout(ctx, feedTimeout)
	defer cancel()
	// OPDS gives every reading app the same client name.
	form.Set("client_id", "http://opds-spec.org/auth/client")
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, u.String(), strings.NewReader(form.Encode()))
	if err != nil {
		return nil, unusable
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("Accept", "application/json")
	res, err := cl.transport(c, u).RoundTrip(req)
	if err != nil {
		return nil, offline(err)
	}
	defer res.Body.Close()
	if res.StatusCode < 200 || res.StatusCode > 299 {
		return nil, &Failure{Reason: unusable.Reason, Status: res.StatusCode}
	}
	var token struct {
		Access  string `json:"access_token"`
		Refresh string `json:"refresh_token"`
	}
	if json.NewDecoder(io.LimitReader(res.Body, maxDocument)).Decode(&token) != nil || token.Access == "" {
		return nil, unusable
	}
	return &grant{Access: token.Access, Refresh: token.Refresh}, nil
}

// fill puts q in a search template: OpenSearch's {searchTerms} or OPDS 2's {?query}. It
// returns "" when there's no place for it.
func fill(template, q string) string {
	q = strings.ReplaceAll(url.QueryEscape(q), "+", "%20")
	filled := false
	var out strings.Builder
	rest := braces.Replace(template)
	for {
		before, after, ok := strings.Cut(rest, "{")
		out.WriteString(before)
		name, tail, closed := strings.Cut(after, "}")
		if !ok || !closed {
			break
		}
		rest = tail
		if names, form := strings.CutPrefix(name, "?"); form { // RFC 6570: {?query,page}
			for n := range strings.SplitSeq(names, ",") {
				if n = strings.TrimSpace(n); slices.Contains([]string{"query", "q", "searchTerms", "title"}, n) {
					separator := "?"
					if strings.Contains(out.String(), "?") {
						separator = "&"
					}
					out.WriteString(separator + n + "=" + q)
					filled = true
				}
			}
			continue
		}
		switch name {
		case "searchTerms", "query":
			out.WriteString(q)
			filled = true
		case "startPage", "startIndex":
			out.WriteString("1")
		case "count":
			out.WriteString("25")
		} // an optional one ({language?}) is left empty
	}
	if !filled {
		return ""
	}
	return out.String()
}
