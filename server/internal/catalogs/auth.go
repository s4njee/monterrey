package catalogs

import (
	"crypto/md5"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/url"
	"slices"
	"strings"
	"sync"
)

// Signing in to a catalog: Basic, Digest (Calibre's default), tokens, and OPDS
// Authentication 1.0, as the desktop does (desktop/core/src/opds/auth.rs). A password is
// sent only once the catalog has asked for one, in the safest way it offers.

const authDocument = "application/opds-authentication+json"

// SignIn is a name and password, or a token.
type SignIn struct{ User, Password, Token string }

// How a catalog's secret signs in (store.Catalog.SignIn).
const (
	WithPassword = "password"
	WithToken    = "token"
	WithOAuth    = "oauth" // the secret is a grant
)

// signer signs requests to one origin, and remembers how it asked last time.
type signer struct {
	origin string
	SignIn
	mu     sync.Mutex
	basic  bool
	digest *digest
}

type digest struct {
	realm, nonce, opaque, algorithm string
	qop                             bool
	count                           int
}

func origin(u *url.URL) string {
	port := u.Port()
	if port == "" {
		port = map[string]string{"http": "80", "https": "443"}[u.Scheme]
	}
	return u.Scheme + "://" + strings.ToLower(u.Hostname()) + ":" + port
}

// header is the Authorization header for a GET of u, or "" before the catalog has asked.
func (s *signer) header(u *url.URL) string {
	if s.Token != "" {
		return "Bearer " + s.Token
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	switch {
	case s.basic:
		return "Basic " + base64.StdEncoding.EncodeToString([]byte(s.User+":"+s.Password))
	case s.digest != nil:
		s.digest.count++
		return s.digest.answer(s.User, s.Password, "GET", u.RequestURI(), rand.Text())
	}
	return ""
}

func (s *signer) known() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.Token != "" || s.basic || s.digest != nil
}

func (s *signer) useBasic() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.basic, s.digest = true, nil
}

// answer says whether to try once more after a refusal: the catalog asks in a way not
// tried yet, or the number it gave for Digest has run out. retried is set when this
// request was already tried again.
func (s *signer) answer(asked []challenge, retried bool) bool {
	next, basic := bestDigest(asked), offersBasic(asked)
	if s.Token != "" || (next == nil && !basic) {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	switch {
	case !s.basic && s.digest == nil:
	case s.basic && next == nil:
		return false
	case s.digest != nil && next != nil && s.digest.nonce == next.nonce:
		return false
	case retried:
		return false
	}
	s.basic, s.digest = next == nil, next
	return true
}

func (d *digest) answer(user, password, method, uri, cnonce string) string {
	name, session := strings.CutSuffix(strings.ToUpper(d.algorithm), "-SESS")
	hash := func(parts ...string) string {
		text := []byte(strings.Join(parts, ":"))
		if name == "SHA-256" {
			sum := sha256.Sum256(text)
			return hex.EncodeToString(sum[:])
		}
		sum := md5.Sum(text)
		return hex.EncodeToString(sum[:])
	}
	secret := hash(user, d.realm, password)
	if session {
		secret = hash(secret, d.nonce, cnonce)
	}
	request, count := hash(method, uri), fmt.Sprintf("%08x", d.count)
	response := hash(secret, d.nonce, request) // RFC 2069's older form
	if d.qop {
		response = hash(secret, d.nonce, count, cnonce, "auth", request)
	}
	quote := func(s string) string { return `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(s) + `"` }
	out := fmt.Sprintf(`Digest username=%s, realm=%s, nonce=%s, uri="%s", response="%s"`, quote(user), quote(d.realm), quote(d.nonce), uri, response)
	if d.algorithm != "" {
		out += ", algorithm=" + d.algorithm
	}
	if d.opaque != "" {
		out += ", opaque=" + quote(d.opaque)
	}
	if d.qop {
		out += ", qop=auth, nc=" + count
	}
	if d.qop || session {
		out += ", cnonce=" + quote(cnonce)
	}
	return out
}

// challenge is one way of signing in from a WWW-Authenticate header.
type challenge struct {
	scheme string
	params map[string]string
}

// challenges reads one header, which may hold several separated by commas.
func challenges(header string) []challenge {
	var out []challenge
	rest := header
	for {
		rest = strings.TrimLeft(rest, ", \t")
		end := strings.IndexAny(rest, " \t,=")
		if end < 0 {
			end = len(rest)
		}
		if end == 0 {
			return out
		}
		word := strings.ToLower(rest[:end])
		rest = strings.TrimLeft(rest[end:], " \t")
		// "name=value" belongs to the challenge before it; a word alone starts another.
		if !strings.HasPrefix(rest, "=") || len(out) == 0 {
			out = append(out, challenge{word, map[string]string{}})
			rest = strings.TrimPrefix(rest, "=")
			continue
		}
		var value string
		value, rest = parameter(strings.TrimLeft(rest[1:], " \t"))
		out[len(out)-1].params[word] = value
	}
}

func parameter(s string) (value, rest string) {
	if !strings.HasPrefix(s, `"`) {
		if end := strings.IndexAny(s, ", \t"); end >= 0 {
			return s[:end], s[end:]
		}
		return s, ""
	}
	var b strings.Builder
	for i := 1; i < len(s); i++ {
		switch s[i] {
		case '"':
			return b.String(), s[i+1:]
		case '\\':
			i++
			if i == len(s) {
				return b.String(), ""
			}
		}
		b.WriteByte(s[i])
	}
	return b.String(), ""
}

func offersBasic(asked []challenge) bool {
	return slices.ContainsFunc(asked, func(c challenge) bool { return c.scheme == "basic" })
}

func bestDigest(asked []challenge) *digest {
	for _, wanted := range []string{"SHA-256", "MD5"} {
		for _, c := range asked {
			name := strings.TrimSuffix(strings.ToUpper(c.params["algorithm"]), "-SESS")
			if c.scheme != "digest" || (name != wanted && (name != "" || wanted != "MD5")) {
				continue
			}
			qop, has := c.params["qop"]
			auth := slices.ContainsFunc(strings.Split(qop, ","), func(q string) bool { return strings.EqualFold(strings.TrimSpace(q), "auth") })
			if auth || !has {
				return &digest{realm: c.params["realm"], nonce: c.params["nonce"], opaque: c.params["opaque"], algorithm: c.params["algorithm"], qop: auth}
			}
		}
	}
	return nil
}

// Ask is what a sign-in form shows, from an authentication document when there is one.
type Ask struct {
	Title         string `json:"title,omitempty"`
	Description   string `json:"description,omitempty"`
	LoginLabel    string `json:"loginLabel,omitempty"`
	PasswordLabel string `json:"passwordLabel,omitempty"`
	Password      bool   `json:"password"` // a name and password can sign in here
	Token         bool   `json:"token"`    // the catalog takes a token

	basic                 bool
	authenticate, refresh string // OAuth with a name and password (RFC 6749, 4.3)
}

func newAsk(asked []challenge, document []byte, at *url.URL) *Ask {
	ask := &Ask{}
	ask.read(document, at)
	if bestDigest(asked) != nil || offersBasic(asked) {
		ask.Password = true
	}
	if slices.ContainsFunc(asked, func(c challenge) bool { return c.scheme == "bearer" }) {
		ask.Token = true
	}
	if !ask.Password && !ask.Token {
		ask.Password, ask.Token = true, true // it didn't say how
	}
	return ask
}

func (a *Ask) read(document []byte, at *url.URL) {
	var in struct {
		Title          text `json:"title"`
		Description    text `json:"description"`
		Authentication []struct {
			Type   text       `json:"type"`
			Links  []jsonLink `json:"links"`
			Labels struct {
				Login    text `json:"login"`
				Password text `json:"password"`
			} `json:"labels"`
		} `json:"authentication"`
	}
	if json.Unmarshal(document, &in) != nil || in.Authentication == nil {
		return
	}
	a.Title, a.Description = shorten(string(in.Title), 200), shorten(string(in.Description), 1000)
	for _, flow := range in.Authentication {
		links := jsonSection{Links: flow.Links}
		switch flow.Type {
		case "http://opds-spec.org/auth/basic":
			a.basic, a.Password = true, true
		case "http://opds-spec.org/auth/oauth/password":
			address := resolve(at, links.linkTo("authenticate"))
			if address == "" {
				continue
			}
			a.Password = true
			a.authenticate, a.refresh = address, resolve(at, links.linkTo("refresh"))
		case "http://opds-spec.org/auth/oauth/implicit":
			// Signing in on a web page isn't supported, but a token made there is.
			a.Token = true
			continue
		default:
			continue
		}
		if a.LoginLabel == "" {
			a.LoginLabel = shorten(string(flow.Labels.Login), 60)
		}
		if a.PasswordLabel == "" {
			a.PasswordLabel = shorten(string(flow.Labels.Password), 60)
		}
	}
}

// documentLink finds the sign-in document in a Link header.
func documentLink(header string, at *url.URL) string {
	for _, link := range strings.Split(strings.ReplaceAll(header, ", <", ",<"), ",<") {
		address, params, ok := strings.Cut(strings.TrimPrefix(strings.TrimSpace(link), "<"), ">")
		if ok && (strings.Contains(params, "http://opds-spec.org/auth/document") || strings.Contains(params, authDocument)) {
			return resolve(at, address)
		}
	}
	return ""
}

// grant is an OAuth sign-in as it's stored. The password itself isn't kept.
type grant struct {
	Access     string `json:"access"`
	Refresh    string `json:"refresh,omitempty"`
	RefreshURL string `json:"refreshUrl,omitempty"`
}
