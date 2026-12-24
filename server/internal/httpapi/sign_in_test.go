package httpapi

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha1"
	"crypto/sha256"
	"encoding/base32"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/go-jose/go-jose/v4"
	"golang.org/x/oauth2"

	"monterrey/server/internal/auth"
)

type signInOptions struct {
	Password, TwoFactor bool
	RecoveryCodes       int
	SingleSignOn        string
	Identities          []struct {
		ID   int64
		Name string
	}
}

// totpNow is a code from an authenticator app, for the step this many after now's.
func totpNow(t *testing.T, secret string, after time.Duration) string {
	t.Helper()
	key, err := base32.StdEncoding.WithPadding(base32.NoPadding).DecodeString(secret)
	if err != nil {
		t.Fatal(err)
	}
	// The server takes the code before the current one until the next step begins, and a slow
	// runner needs a moment to send it: near the end of a step, wait for the next.
	if left := 30*time.Second - time.Duration(time.Now().UnixNano())%(30*time.Second); after < 0 && left < 5*time.Second {
		time.Sleep(left)
	}
	// RFC 6238 as an authenticator app works it out.
	mac := hmac.New(sha1.New, key)
	_ = binary.Write(mac, binary.BigEndian, time.Now().Add(after).Unix()/30)
	sum := mac.Sum(nil)
	return fmt.Sprintf("%06d", (binary.BigEndian.Uint32(sum[sum[19]&15:])&0x7fffffff)%1_000_000)
}

func itoa(n int) string { b, _ := json.Marshal(n); return string(b) }

// B14.3: a code from an authenticator app after the password, and recovery codes.
func TestTwoFactor(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	admin.json("POST", "/api/admin/users", map[string]any{"username": "kit", "password": pw}, 201, nil)
	kit := app.device("kit", pw)

	kit.json("POST", "/api/me/two-factor", map[string]any{"password": "not this one"}, 403, nil)
	var begun struct{ Secret, URI, QR string }
	kit.json("POST", "/api/me/two-factor", map[string]any{"password": pw}, 200, &begun)
	if !strings.Contains(begun.URI, "Cafe:kit?") || !strings.HasPrefix(begun.QR, "data:image/png;base64,") {
		t.Fatalf("begun: %+v", begun)
	}
	kit.json("POST", "/api/me/two-factor", map[string]any{"password": pw, "secret": begun.Secret, "code": "abcdef"}, 400, nil)
	var on struct{ RecoveryCodes []string }
	kit.json("POST", "/api/me/two-factor", map[string]any{"password": pw, "secret": begun.Secret, "code": totpNow(t, begun.Secret, -30*time.Second)}, 200, &on)
	var is signInOptions
	if kit.json("GET", "/api/me/sign-in", nil, 200, &is); !is.TwoFactor || !is.Password || is.RecoveryCodes != 10 || len(on.RecoveryCodes) != 10 {
		t.Fatalf("turned on: %+v, %d codes", is, len(on.RecoveryCodes))
	}
	kit.json("POST", "/api/me/two-factor", map[string]any{"password": pw}, 409, nil)

	login := func(code string, want int) {
		t.Helper()
		app.web().json("POST", "/api/auth/login", map[string]any{"username": "kit", "password": pw, "code": code}, want, nil)
	}
	login("", 428)
	app.web().json("POST", "/api/auth/login", map[string]any{"username": "kit", "password": "wrong wrong", "code": ""}, 401, nil)
	code := totpNow(t, begun.Secret, 0)
	login(code[:3]+" "+code[3:], 200)
	login(code, 403) // once
	login(strings.ToUpper(on.RecoveryCodes[3]), 200)
	login(on.RecoveryCodes[3], 403)
	if kit.json("GET", "/api/me/sign-in", nil, 200, &is); is.RecoveryCodes != 9 {
		t.Errorf("%d recovery codes left", is.RecoveryCodes)
	}

	// A catalog can't ask for a code, so a password alone doesn't open it.
	basic := func(who string) int {
		req, _ := http.NewRequest("GET", app.srv.URL+"/opds/v1", nil)
		req.SetBasicAuth(who, pw)
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		return res.StatusCode
	}
	if a, b := basic("ada"), basic("kit"); a != 200 || b != 401 {
		t.Errorf("catalog: %d without two-factor, %d with it", a, b)
	}

	// Changing the password doesn't sign this device out when it asks to stay.
	var again struct {
		Token  string
		Device struct{ Name, Platform string }
	}
	kit.json("POST", "/api/me/password?stay", map[string]any{"current": pw, "new": pw + "!"}, 200, &again)
	kit.json("GET", "/api/me", nil, 401, nil)
	if kit.token = again.Token; again.Device.Name != "Pixel Tablet" || again.Device.Platform != "android" {
		t.Errorf("the device afterwards: %+v", again)
	}
	kit.json("GET", "/api/me", nil, 200, nil)

	var fresh struct{ RecoveryCodes []string }
	kit.json("POST", "/api/me/two-factor/recovery-codes", map[string]any{"password": pw + "!"}, 428, nil)
	kit.json("POST", "/api/me/two-factor/recovery-codes", map[string]any{"password": pw + "!", "code": on.RecoveryCodes[0]}, 200, &fresh)
	kit.json("POST", "/api/me/two-factor/off", map[string]any{"password": pw + "!", "code": on.RecoveryCodes[1]}, 403, nil)
	kit.json("POST", "/api/me/two-factor/off", map[string]any{"password": pw + "!", "code": fresh.RecoveryCodes[1]}, 204, nil)
	app.device("kit", pw+"!")
}

func TestTwoFactorLimitAndAdmin(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	var u struct {
		ID        int64
		TwoFactor bool
	}
	admin.json("POST", "/api/admin/users", map[string]any{"username": "kit", "password": pw}, 201, &u)
	secret := auth.NewTOTPSecret()
	if err := app.st.SetSecondFactor(t.Context(), u.ID, secret, 0, nil); err != nil {
		t.Fatal(err)
	}
	c := app.web()
	for range 10 {
		c.json("POST", "/api/auth/login", map[string]any{"username": "kit", "password": pw, "code": "zzzzzz"}, 403, nil)
	}
	// Even the right code waits, from any address.
	c.json("POST", "/api/auth/login", map[string]any{"username": "kit", "password": pw, "code": totpNow(t, secret, 0)}, 429, nil)

	path := "/api/admin/users/" + itoa(int(u.ID))
	admin.json("PATCH", path, map[string]any{"twoFactor": true}, 400, nil)
	admin.json("PATCH", path, map[string]any{"twoFactor": false}, 200, &u)
	if u.TwoFactor {
		t.Error("still on after an admin turned it off")
	}
	app.device("kit", pw)
}

// fakeProvider is an OpenID Connect provider where whoever is signed in always agrees.
type fakeProvider struct {
	*httptest.Server
	claims    map[string]any    // who is signed in there
	userinfo  map[string]any    // what's only told at the userinfo endpoint
	nonce     string            // replaces the nonce asked for
	challenge map[string]string // by code
	nonces    map[string]string
	methods   []string
}

func newFakeProvider(t *testing.T) *fakeProvider {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	signer, err := jose.NewSigner(jose.SigningKey{Algorithm: jose.RS256, Key: jose.JSONWebKey{Key: key, KeyID: "k"}}, nil)
	if err != nil {
		t.Fatal(err)
	}
	p := &fakeProvider{challenge: map[string]string{}, nonces: map[string]string{}, methods: []string{"client_secret_basic", "client_secret_post"}}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /.well-known/openid-configuration", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]any{"issuer": p.URL, "authorization_endpoint": p.URL + "/authorize", "token_endpoint": p.URL + "/token",
			"jwks_uri": p.URL + "/keys", "userinfo_endpoint": p.URL + "/userinfo", "id_token_signing_alg_values_supported": []string{"RS256"},
			"token_endpoint_auth_methods_supported": p.methods})
	})
	mux.HandleFunc("GET /keys", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, jose.JSONWebKeySet{Keys: []jose.JSONWebKey{{Key: &key.PublicKey, KeyID: "k", Algorithm: "RS256", Use: "sig"}}})
	})
	mux.HandleFunc("GET /userinfo", func(w http.ResponseWriter, r *http.Request) { writeJSON(w, 200, p.userinfo) })
	mux.HandleFunc("GET /authorize", func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		back := url.Values{"state": {q.Get("state")}}
		if p.claims == nil {
			back.Set("error", "access_denied")
		} else {
			code := oauth2.GenerateVerifier()
			p.challenge[code], p.nonces[code] = q.Get("code_challenge"), q.Get("nonce")
			back.Set("code", code)
		}
		if q.Get("client_id") != "cafe" || q.Get("code_challenge_method") != "S256" || !strings.Contains(q.Get("scope"), "openid") {
			t.Errorf("authorize: %v", q)
		}
		http.Redirect(w, r, q.Get("redirect_uri")+"?"+back.Encode(), http.StatusFound)
	})
	mux.HandleFunc("POST /token", func(w http.ResponseWriter, r *http.Request) {
		id, secret, basic := r.BasicAuth()
		if !basic {
			id, secret = r.FormValue("client_id"), r.FormValue("client_secret")
		}
		code := r.FormValue("code")
		if want := len(p.methods) == 0 || p.methods[0] == "client_secret_basic"; id != "cafe" || secret != "s3cret" || basic != want ||
			p.challenge[code] == "" || oauth2.S256ChallengeFromVerifier(r.FormValue("code_verifier")) != p.challenge[code] {
			writeJSON(w, 400, map[string]any{"error": "invalid_grant"})
			return
		}
		delete(p.challenge, code)
		claims := map[string]any{"iss": p.URL, "aud": "cafe", "iat": time.Now().Unix(), "exp": time.Now().Add(time.Minute).Unix(), "nonce": p.nonces[code]}
		if p.nonce != "" {
			claims["nonce"] = p.nonce
		}
		for k, v := range p.claims {
			claims[k] = v
		}
		data, _ := json.Marshal(claims)
		signed, err := signer.Sign(data)
		if err != nil {
			t.Error(err)
		}
		token, _ := signed.CompactSerialize()
		writeJSON(w, 200, map[string]any{"access_token": "a", "token_type": "Bearer", "id_token": token})
	})
	p.Server = httptest.NewServer(mux)
	t.Cleanup(p.Close)
	return p
}

func ssoApp(t *testing.T, create bool) (*testApp, *fakeProvider, *client) {
	p := newFakeProvider(t)
	public := &url.URL{}
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) {
		o.PublicURL = public
		o.SingleSignOn = &SingleSignOn{Issuer: p.URL, ClientID: "cafe", ClientSecret: "s3cret", Name: "Authentik", CreateReaders: create}
	})
	u, _ := url.Parse(app.srv.URL)
	*public = *u
	return app, p, app.setupAdmin()
}

// follow opens a page and goes where it leads, as far as an address this server doesn't
// have or its own pages, and returns that address.
func (c *client) follow(path string) *url.URL {
	c.app.t.Helper()
	h := *c.http
	h.CheckRedirect = func(req *http.Request, _ []*http.Request) error {
		if strings.HasPrefix(req.URL.String(), c.app.srv.URL+"/api/auth/oidc") || req.URL.Path == "/authorize" {
			return nil
		}
		return http.ErrUseLastResponse
	}
	to, err := url.Parse(path)
	if err == nil && to.Host == "" {
		to, err = url.Parse(c.app.srv.URL + path)
	}
	if err != nil {
		c.app.t.Fatal(err)
	}
	res, err := h.Get(to.String())
	if err != nil {
		c.app.t.Fatal(err)
	}
	res.Body.Close()
	if at, err := res.Location(); err == nil {
		return at
	}
	return res.Request.URL
}

// problem reads why a sign-in failed, as the page it led to does.
func (c *client) problem(at *url.URL) string {
	c.app.t.Helper()
	var out struct{ Error string }
	c.json("POST", "/api/auth/oidc/finish", map[string]any{"code": at.Query().Get("sso") + at.Query().Get("code")}, 403, &out)
	return out.Error
}

// B14.3: signing in with an OpenID Connect provider, on the web.
func TestSingleSignOn(t *testing.T) {
	app, p, admin := ssoApp(t, false)
	var info struct{ SingleSignOn string }
	if app.web().json("GET", "/api/info", nil, 200, &info); info.SingleSignOn != "Authentik" {
		t.Errorf("info: %+v", info)
	}
	p.claims = map[string]any{"sub": "42", "preferred_username": "ada.l", "email": "ada@example.com"}

	// Nobody here yet, and the same name isn't enough.
	c := app.web()
	at := c.follow("/api/auth/oidc")
	if at.Path != "/" || !strings.Contains(c.problem(at), "Nobody here uses that Authentik account") {
		t.Fatalf("came to %s", at)
	}
	if got := c.problem(at); got != ssoTryAgain { // told once
		t.Errorf("again: %q", got)
	}
	c.json("GET", "/api/me", nil, 401, nil)

	// Connect it, with the password.
	admin.json("POST", "/api/me/identities", map[string]any{"password": "wrong wrong"}, 403, nil)
	var to struct{ URL string }
	admin.json("POST", "/api/me/identities", map[string]any{"password": pw}, 200, &to)
	if at := admin.follow(to.URL); at.Path != "/admin" || at.RawQuery != "" {
		t.Fatalf("connecting came to %s: %s", at, admin.problem(at))
	}
	var is signInOptions
	if admin.json("GET", "/api/me/sign-in", nil, 200, &is); len(is.Identities) != 1 || is.Identities[0].Name != "ada.l" {
		t.Fatalf("connected: %+v", is)
	}
	if at := c.follow("/api/auth/oidc"); at.Path != "/" || at.RawQuery != "" {
		t.Fatalf("signing in came to %s", at)
	}
	var me struct{ User struct{ Username string } }
	if c.json("GET", "/api/me", nil, 200, &me); me.User.Username != "ada" {
		t.Errorf("signed in as %q", me.User.Username)
	}

	// It can't be someone else's too.
	admin.json("POST", "/api/admin/users", map[string]any{"username": "kit", "password": pw}, 201, nil)
	kit := app.web()
	kit.json("POST", "/api/auth/login", map[string]any{"username": "kit", "password": pw}, 200, nil)
	kit.json("POST", "/api/me/identities", map[string]any{"password": pw}, 200, &to)
	if at := kit.follow(to.URL); at.Path != "/admin" || !strings.Contains(kit.problem(at), "connected to another reader") {
		t.Errorf("connecting twice came to %s", at)
	}
	// Nor connected in a browser that isn't signed in as the one who asked.
	p.claims = map[string]any{"sub": "43"}
	kit.json("POST", "/api/me/identities", map[string]any{"password": pw}, 200, &to)
	kit.json("POST", "/api/auth/login", map[string]any{"username": "ada", "password": pw}, 200, nil)
	if at := kit.follow(to.URL); kit.problem(at) != ssoTryAgain {
		t.Errorf("connecting as another came to %s", at)
	}

	// Going back without the cookie, or with an answer to another question.
	p.claims = map[string]any{"sub": "42"}
	if at := app.web().follow("/api/auth/oidc/callback?code=x&state=y"); app.web().problem(at) != ssoTryAgain {
		t.Errorf("no cookie: %s", at)
	}
	p.nonce = "another"
	if at := app.web().follow("/api/auth/oidc"); app.web().problem(at) != ssoNoAnswer {
		t.Errorf("another nonce: %s", at)
	}
	p.nonce, p.claims = "", nil
	if at := app.web().follow("/api/auth/oidc"); app.web().problem(at) != ssoCancelled {
		t.Errorf("cancelled: %s", at)
	}

	admin.json("DELETE", "/api/me/identities/"+itoa(int(is.Identities[0].ID)), nil, 204, nil)
	p.claims = map[string]any{"sub": "42"}
	if at := app.web().follow("/api/auth/oidc"); !strings.Contains(app.web().problem(at), "Nobody here") {
		t.Errorf("after disconnecting: %s", at)
	}
}

func TestSingleSignOnMakesReaders(t *testing.T) {
	app, p, admin := ssoApp(t, true)
	p.methods = []string{"client_secret_post"}
	p.claims = map[string]any{"sub": "7"} // as Authelia: the rest is at the userinfo endpoint
	p.userinfo = map[string]any{"sub": "7", "preferred_username": "kit@example.com"}
	kit := app.web()
	if at := kit.follow("/api/auth/oidc"); at.Path != "/" || at.RawQuery != "" {
		t.Fatalf("came to %s: %s", at, kit.problem(at))
	}
	var is signInOptions
	kit.json("GET", "/api/me/sign-in", nil, 200, &is)
	if is.Password || len(is.Identities) != 1 {
		t.Fatalf("made: %+v", is)
	}
	kit.json("DELETE", "/api/me/identities/"+itoa(int(is.Identities[0].ID)), nil, 409, nil) // their only way in
	kit.json("POST", "/api/me/two-factor", map[string]any{}, 409, nil)
	var users []struct {
		ID                 int64
		Username           string
		IsAdmin, Invited   bool
		CanUpload, CanEdit bool
	}
	admin.json("GET", "/api/admin/users", nil, 200, &users)
	if len(users) != 2 || users[1].Username != "kit" || users[1].IsAdmin || users[1].Invited || users[1].CanUpload || users[1].CanEdit {
		t.Errorf("users: %+v", users)
	}
	app.web().json("POST", "/api/auth/login", map[string]any{"username": "kit", "password": ""}, 401, nil)

	// A name that's taken isn't taken over.
	p.claims, p.userinfo = map[string]any{"sub": "8", "preferred_username": "ADA"}, nil
	c := app.web()
	if at := c.follow("/api/auth/oidc"); !strings.Contains(c.problem(at), "a reader called ADA here already") {
		t.Errorf("came to %s", at)
	}
	admin.json("PATCH", "/api/admin/users/"+itoa(int(users[1].ID)), map[string]any{"disabled": true}, 200, nil)
	p.claims = map[string]any{"sub": "7"}
	if at := c.follow("/api/auth/oidc"); !strings.Contains(c.problem(at), "turned off") {
		t.Errorf("came to %s", at)
	}
}

// The app and the desktop sign in through the system's browser.
func TestSingleSignOnOnDevices(t *testing.T) {
	app, p, _ := ssoApp(t, true)
	p.claims = map[string]any{"sub": "7", "preferred_username": "kit"}
	verifier := oauth2.GenerateVerifier()
	sum := sha256.Sum256([]byte(verifier))
	challenge := base64.RawURLEncoding.EncodeToString(sum[:])
	start := func(redirect string) string {
		return "/api/auth/oidc?" + url.Values{"redirect": {redirect}, "challenge": {challenge}}.Encode()
	}
	finish := func(at *url.URL, verifier string, want int) *client {
		t.Helper()
		var res struct {
			Token  string
			Device struct{ Name string }
		}
		c := &client{app: app}
		c.json("POST", "/api/auth/oidc/finish", map[string]any{"code": at.Query().Get("code"), "verifier": verifier, "deviceName": "Pixel", "platform": "android"}, want, &res)
		if c.token = res.Token; want == 200 && res.Device.Name != "Pixel" {
			t.Errorf("device: %+v", res)
		}
		return c
	}
	for _, redirect := range []string{appRedirect, "http://127.0.0.1:49152/signed-in"} {
		browser := app.web()
		at := browser.follow(start(redirect))
		if !strings.HasPrefix(at.String(), redirect+"?code=") {
			t.Fatalf("came to %s", at)
		}
		browser.json("GET", "/api/me", nil, 401, nil) // the browser isn't signed in
		finish(at, verifier, 200).json("GET", "/api/me", nil, 200, nil)
		finish(at, verifier, 403) // once
		finish(app.web().follow(start(redirect)), oauth2.GenerateVerifier(), 403)
	}
	for _, redirect := range []string{"https://example.com/", "http://127.0.0.1/", "http://127.0.0.1:80@example.com/", "http://127.0.0.1.example.com:80/", "http://localhost:80/x", "dev.monterrey.monterrey://other"} {
		app.web().json("GET", start(redirect), nil, 400, nil)
	}
	// A failure is told in the app.
	p.claims = nil
	if at := app.web().follow(start(appRedirect)); app.web().problem(at) != ssoCancelled {
		t.Errorf("came to %s", at)
	}
	p.Close()
}

func TestReaderName(t *testing.T) {
	for want, from := range map[string][]string{
		"kit": {"kit@example.com"}, "Ada.Lovelace": {"", "", "Ada Lovelace"}, "ada": {"é", "ada"}, "": {"x", "", "日本"},
	} {
		if got := readerName(from); got != want {
			t.Errorf("%q: got %q, want %q", from, got, want)
		}
	}
}
