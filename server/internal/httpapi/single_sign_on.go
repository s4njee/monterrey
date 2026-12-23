package httpapi

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/coreos/go-oidc/v3/oidc"
	"golang.org/x/oauth2"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/store"
)

// Signing in with an OpenID Connect provider such as Authentik (backlog B14.3): the
// authorization code flow with PKCE. The browser goes to /api/auth/oidc, from there to the
// provider, and back to /api/auth/oidc/callback.
//
// The app and the desktop open that first address in the system's browser with a redirect
// of their own (a loopback address, or the app's scheme) and the S256 challenge of a secret
// they keep. They get a code there, and trade it and the secret for a token.

// SingleSignOn is the provider, from MONTERREY_OIDC_*. Nil means there isn't one.
type SingleSignOn struct {
	Issuer, ClientID, ClientSecret string
	Name                           string // for the button: "Sign in with Name"
	CreateReaders                  bool   // someone new at the provider becomes a reader

	mu       sync.Mutex
	provider *oidc.Provider
	failed   error // why it couldn't be reached, until retry
	retry    time.Time
}

func (s *SingleSignOn) name() string {
	if s == nil {
		return ""
	}
	return s.Name
}

const (
	flowCookie   = "monterrey_sso"
	flowPath     = "/api/auth/oidc"
	flowLasts    = 15 * time.Minute
	ticketLasts  = 2 * time.Minute
	appRedirect  = "dev.monterrey.monterrey://signed-in"
	ssoTryAgain  = "That sign-in took too long, or began in another browser. Try again."
	ssoNoAnswer  = "The sign-in service didn't answer. Try again, or ask an admin to check the server's log."
	ssoCancelled = "The sign-in was cancelled."
)

// connect reads the provider's configuration the first time it's needed, so the server
// starts, and passwords work, while the provider is down.
func (s *SingleSignOn) connect(ctx context.Context) (*oidc.Provider, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.provider == nil && time.Now().After(s.retry) {
		s.provider, s.failed = oidc.NewProvider(ctx, s.Issuer)
		s.retry = time.Now().Add(5 * time.Second)
	}
	return s.provider, s.failed
}

// ssoFlow is one trip to the provider. The browser keeps it in a signed cookie, so it
// comes back only in the browser that left, and the server keeps nothing.
type ssoFlow struct {
	State     string `json:"s"`
	Nonce     string `json:"n"`
	Verifier  string `json:"v"`
	Expires   int64  `json:"e"`
	Link      int64  `json:"l,omitempty"` // connect to this user, instead of signing in
	Redirect  string `json:"r,omitempty"` // the app's or the desktop's
	Challenge string `json:"c,omitempty"`
}

func (a *api) sealFlow(f ssoFlow) string {
	data, _ := json.Marshal(f)
	body := base64.RawURLEncoding.EncodeToString(data)
	return body + "." + a.sso.sign(body)
}

func (a *api) openFlow(r *http.Request) (f ssoFlow, ok bool) {
	c, err := r.Cookie(flowCookie)
	if err != nil {
		return f, false
	}
	body, sum, _ := strings.Cut(c.Value, ".")
	if subtle.ConstantTimeCompare([]byte(sum), []byte(a.sso.sign(body))) != 1 {
		return f, false
	}
	data, err := base64.RawURLEncoding.DecodeString(body)
	return f, err == nil && json.Unmarshal(data, &f) == nil && time.Now().Unix() < f.Expires
}

func (a *api) setFlowCookie(w http.ResponseWriter, r *http.Request, value string, maxAge int) {
	// Lax, not Strict: the way back is a link from the provider's site.
	http.SetCookie(w, &http.Cookie{Name: flowCookie, Value: value, Path: flowPath, MaxAge: maxAge,
		HttpOnly: true, Secure: a.secure(r), SameSite: http.SameSiteLaxMode})
}

// ssoState signs flows, and holds how each ended until the client asks.
type ssoState struct {
	key     [32]byte
	mu      sync.Mutex
	tickets map[string]ssoTicket
}

// ssoTicket is how a sign-in ended: with a user, or why not.
type ssoTicket struct {
	userID    int64
	problem   string
	challenge string
	expires   time.Time
}

func newSSOState() *ssoState {
	s := &ssoState{tickets: map[string]ssoTicket{}}
	_, _ = rand.Read(s.key[:])
	return s
}

func (s *ssoState) sign(body string) string {
	h := hmac.New(sha256.New, s.key[:])
	h.Write([]byte(body))
	return base64.RawURLEncoding.EncodeToString(h.Sum(nil))
}

func (s *ssoState) put(t ssoTicket) string {
	code := oauth2.GenerateVerifier() // 256 random bits
	now := time.Now()
	t.expires = now.Add(ticketLasts)
	s.mu.Lock()
	defer s.mu.Unlock()
	for k, old := range s.tickets {
		if !old.expires.After(now) {
			delete(s.tickets, k)
		}
	}
	if t.userID != 0 || len(s.tickets) < 1000 { // anyone can fail to sign in
		s.tickets[code] = t
	}
	return code
}

func (s *ssoState) take(code string) (ssoTicket, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	t, ok := s.tickets[code]
	delete(s.tickets, code)
	return t, ok && t.expires.After(time.Now())
}

// oauth is the provider's client. Every provider takes PKCE, or ignores it.
func (a *api) oauth(p *oidc.Provider) *oauth2.Config {
	endpoint := p.Endpoint()
	endpoint.AuthStyle = oauth2.AuthStyleInHeader // what the standard assumes
	var meta struct {
		Methods []string `json:"token_endpoint_auth_methods_supported"`
	}
	_ = p.Claims(&meta)
	if a.SingleSignOn.ClientSecret == "" ||
		slices.Contains(meta.Methods, "client_secret_post") && !slices.Contains(meta.Methods, "client_secret_basic") {
		endpoint.AuthStyle = oauth2.AuthStyleInParams
	}
	return &oauth2.Config{ClientID: a.SingleSignOn.ClientID, ClientSecret: a.SingleSignOn.ClientSecret, Endpoint: endpoint,
		RedirectURL: a.PublicURL.JoinPath(flowPath, "callback").String(), Scopes: []string{oidc.ScopeOpenID, "profile", "email"}}
}

// ssoContext is for talking to the provider: its keys are fetched again long after the
// request that first needed them.
func (a *api) ssoContext() (context.Context, context.CancelFunc) {
	ctx, cancel := context.WithTimeout(a.Background, 20*time.Second)
	return oidc.ClientContext(ctx, a.ssoClient), cancel
}

// leave starts a trip to the provider and returns its address.
func (a *api) leave(w http.ResponseWriter, r *http.Request, f ssoFlow) (string, error) {
	p, err := a.SingleSignOn.connect(oidc.ClientContext(a.Background, a.ssoClient))
	if err != nil {
		a.log.Error("single sign-on: the provider can't be reached", "issuer", a.SingleSignOn.Issuer, "err", err)
		return "", err
	}
	f.State, f.Nonce, f.Verifier = oauth2.GenerateVerifier(), oauth2.GenerateVerifier(), oauth2.GenerateVerifier()
	f.Expires = time.Now().Add(flowLasts).Unix()
	a.setFlowCookie(w, r, a.sealFlow(f), int(flowLasts.Seconds()))
	return a.oauth(p).AuthCodeURL(f.State, oidc.Nonce(f.Nonce), oauth2.S256ChallengeOption(f.Verifier)), nil
}

// appRedirectAllowed keeps codes on the device that asked: the app's own scheme, or a port
// of this computer's that the desktop listens on (RFC 8252).
func appRedirectAllowed(s string) bool {
	if s == appRedirect {
		return true
	}
	u, err := url.Parse(s)
	if err != nil || u.Scheme != "http" || u.Hostname() != "127.0.0.1" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return false
	}
	port, err := strconv.Atoi(u.Port())
	return err == nil && port > 0 && port < 65536
}

// ssoStart sends a browser to the provider.
func (a *api) ssoStart(w http.ResponseWriter, r *http.Request) {
	if a.SingleSignOn == nil {
		writeError(w, http.StatusNotFound, "This server has no single sign-on.")
		return
	}
	q := r.URL.Query()
	f := ssoFlow{Redirect: q.Get("redirect"), Challenge: q.Get("challenge")}
	if f.Redirect != "" && (!appRedirectAllowed(f.Redirect) || len(f.Challenge) != 43) {
		writeError(w, http.StatusBadRequest, "bad redirect or challenge")
		return
	}
	// The provider sends people back to the public address, and the cookie has to be there.
	if r.Host != a.PublicURL.Host && q.Get("moved") == "" {
		q.Set("moved", "1")
		to := a.PublicURL.JoinPath(flowPath)
		to.RawQuery = q.Encode()
		http.Redirect(w, r, to.String(), http.StatusFound)
		return
	}
	to, err := a.leave(w, r, f)
	if err != nil {
		a.arrive(w, r, f, ssoTicket{problem: ssoNoAnswer})
		return
	}
	http.Redirect(w, r, to, http.StatusFound)
}

// ssoLink starts connecting the signed-in user's account at the provider.
func (a *api) ssoLink(w http.ResponseWriter, r *http.Request) {
	var req twoFactorRequest
	if !readJSON(w, r, &req) {
		return
	}
	if a.SingleSignOn == nil {
		writeError(w, http.StatusNotFound, "This server has no single sign-on.")
		return
	}
	here := r.Host
	if o, err := url.Parse(r.Header.Get("Origin")); err == nil && o.Host != "" {
		here = o.Host // the address the browser sees, whatever a proxy makes of it
	}
	if here != a.PublicURL.Host {
		writeError(w, http.StatusConflict, "Open "+a.PublicURL.String()+" to do this: "+a.SingleSignOn.Name+" sends you back there.")
		return
	}
	u, ok := a.confirmUser(w, r, req.Password, req.Code)
	if !ok {
		return
	}
	to, err := a.leave(w, r, ssoFlow{Link: u.ID})
	if err != nil {
		writeError(w, http.StatusBadGateway, ssoNoAnswer)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"url": to})
}

// arrive ends a trip: in the app or the desktop that began it, or on the web.
func (a *api) arrive(w http.ResponseWriter, r *http.Request, f ssoFlow, t ssoTicket) {
	a.setFlowCookie(w, r, "", -1)
	if f.Redirect != "" {
		t.challenge = f.Challenge
		http.Redirect(w, r, f.Redirect+"?code="+a.sso.put(t), http.StatusSeeOther)
		return
	}
	switch {
	case t.problem != "" && f.Link != 0:
		http.Redirect(w, r, "/admin?sso="+a.sso.put(t), http.StatusSeeOther)
	case t.problem != "":
		http.Redirect(w, r, "/?sso="+a.sso.put(t), http.StatusSeeOther)
	case f.Link != 0:
		http.Redirect(w, r, "/admin", http.StatusSeeOther)
	default:
		if a.startSession(w, r, t.userID) == nil {
			http.Redirect(w, r, "/", http.StatusSeeOther)
		}
	}
}

// ssoCallback is where the provider sends the browser back to.
func (a *api) ssoCallback(w http.ResponseWriter, r *http.Request) {
	if a.SingleSignOn == nil {
		writeError(w, http.StatusNotFound, "This server has no single sign-on.")
		return
	}
	q := r.URL.Query()
	f, ok := a.openFlow(r)
	if !ok || subtle.ConstantTimeCompare([]byte(q.Get("state")), []byte(f.State)) != 1 {
		a.arrive(w, r, ssoFlow{}, ssoTicket{problem: ssoTryAgain})
		return
	}
	if e := q.Get("error"); e != "" {
		a.log.Warn("single sign-on: the provider refused", "error", limit(e, 100), "description", limit(q.Get("error_description"), 300))
		problem := a.SingleSignOn.Name + " didn't let you in here."
		if e == "access_denied" {
			problem = ssoCancelled
		}
		a.arrive(w, r, f, ssoTicket{problem: problem})
		return
	}
	who, preferred, err := a.identify(f, q.Get("code"))
	if err != nil {
		a.log.Error("single sign-on failed", "issuer", a.SingleSignOn.Issuer, "err", err)
		a.arrive(w, r, f, ssoTicket{problem: ssoNoAnswer})
		return
	}
	t, err := a.ssoUser(r, f, who, preferred)
	if err != nil {
		a.log.Error("single sign-on failed", "err", err)
		t = ssoTicket{problem: "Something went wrong on the server. Try again."}
	}
	a.arrive(w, r, f, t)
}

// identify trades the provider's code for who signed in, and checks its signature.
func (a *api) identify(f ssoFlow, code string) (who store.Identity, preferred []string, err error) {
	p, err := a.SingleSignOn.connect(oidc.ClientContext(a.Background, a.ssoClient))
	if err != nil {
		return who, nil, err
	}
	ctx, cancel := a.ssoContext()
	defer cancel()
	token, err := a.oauth(p).Exchange(ctx, code, oauth2.VerifierOption(f.Verifier))
	if err != nil {
		return who, nil, err
	}
	raw, _ := token.Extra("id_token").(string)
	id, err := p.Verifier(&oidc.Config{ClientID: a.SingleSignOn.ClientID}).Verify(ctx, raw)
	if err != nil {
		return who, nil, err
	}
	if subtle.ConstantTimeCompare([]byte(id.Nonce), []byte(f.Nonce)) != 1 {
		return who, nil, errors.New("the ID token is for another sign-in")
	}
	type profile struct {
		Username string `json:"preferred_username"`
		Email    string `json:"email"`
		Name     string `json:"name"`
	}
	var is profile
	_ = id.Claims(&is)
	if is.Username == "" && is.Email == "" && p.UserInfoEndpoint() != "" { // Authelia keeps these out of the ID token
		if info, err := p.UserInfo(ctx, oauth2.StaticTokenSource(token)); err == nil && info.Subject == id.Subject {
			_ = info.Claims(&is)
		}
	}
	mail, _, _ := strings.Cut(is.Email, "@")
	name := is.Username
	for _, n := range []string{is.Email, is.Name, id.Subject} {
		if name == "" {
			name = n
		}
	}
	return store.Identity{Issuer: id.Issuer, Subject: id.Subject, Name: limit(name, 128)}, []string{is.Username, mail, is.Name}, nil
}

// ssoUser finds or makes whom an account at the provider signs in as, or connects it.
func (a *api) ssoUser(r *http.Request, f ssoFlow, who store.Identity, preferred []string) (ssoTicket, error) {
	ctx := r.Context()
	provider := a.SingleSignOn.Name
	u, err := a.Store.UserByIdentity(ctx, who.Issuer, who.Subject)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		return ssoTicket{}, err
	}
	if f.Link != 0 {
		// Only where they're still signed in, so that nobody can be led to connect their
		// account at the provider to someone else's here.
		c, err := r.Cookie(sessionCookie)
		if err != nil {
			return ssoTicket{problem: ssoTryAgain}, nil
		}
		me, tok, err := a.Store.Authenticate(ctx, auth.HashSecret(c.Value))
		if err != nil || me.ID != f.Link || tok.Scope != "" {
			return ssoTicket{problem: ssoTryAgain}, nil
		}
		if u != nil && u.ID == me.ID {
			return ssoTicket{userID: me.ID}, nil
		}
		err = store.ErrConflict
		if u == nil {
			err = a.Store.AddIdentity(ctx, me.ID, who)
		}
		if errors.Is(err, store.ErrConflict) {
			return ssoTicket{problem: "That " + provider + " account is connected to another reader here."}, nil
		}
		if err == nil {
			a.log.Info("an account was connected for single sign-on", "username", me.Username)
		}
		return ssoTicket{userID: me.ID}, err
	}
	if u != nil {
		if u.Disabled {
			return ssoTicket{problem: "Your account here is turned off. Ask an admin."}, nil
		}
		return ssoTicket{userID: u.ID}, nil
	}
	if !a.SingleSignOn.CreateReaders {
		return ssoTicket{problem: "Nobody here uses that " + provider + " account yet. Sign in with your password, " +
			"then connect it under Account in a browser."}, nil
	}
	name := readerName(preferred)
	if name == "" {
		return ssoTicket{problem: provider + " didn't give a name that can be a username here. Ask an admin."}, nil
	}
	u, err = a.Store.CreateUserFrom(ctx, name, who)
	if errors.Is(err, store.ErrConflict) {
		return ssoTicket{problem: "There is a reader called " + name + " here already. If that's you, sign in with your " +
			"password, then connect " + provider + " under Account in a browser."}, nil
	}
	if err != nil {
		return ssoTicket{}, err
	}
	a.log.Info("a reader was made by single sign-on", "username", u.Username)
	return ssoTicket{userID: u.ID}, nil
}

// readerName is the first of these that can be made a username, or "".
func readerName(from []string) string {
	for _, s := range from {
		s, _, _ = strings.Cut(s, "@") // a username that is an address
		s = strings.Map(func(r rune) rune {
			switch {
			case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '.', r == '_', r == '-':
				return r
			case r == ' ':
				return '.'
			}
			return -1
		}, strings.TrimSpace(s))
		s = s[:min(len(s), 32)]
		if auth.ValidateUsername(s) == nil {
			return s
		}
	}
	return ""
}

// ssoFinish trades the code a trip ended with for a device's token, or for why it failed.
func (a *api) ssoFinish(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Code       string `json:"code"`
		Verifier   string `json:"verifier"`
		DeviceName string `json:"deviceName"`
		Platform   string `json:"platform"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	t, ok := a.sso.take(req.Code)
	if ok && t.problem != "" {
		writeError(w, http.StatusForbidden, t.problem)
		return
	}
	sum := sha256.Sum256([]byte(req.Verifier))
	if !ok || t.challenge == "" ||
		subtle.ConstantTimeCompare([]byte(base64.RawURLEncoding.EncodeToString(sum[:])), []byte(t.challenge)) != 1 {
		writeError(w, http.StatusForbidden, ssoTryAgain)
		return
	}
	u, err := a.Store.User(r.Context(), t.userID)
	if err != nil || u.Disabled {
		writeError(w, http.StatusForbidden, ssoTryAgain)
		return
	}
	a.issue(w, r, u, loginRequest{Client: "device", DeviceName: req.DeviceName, Platform: req.Platform}, http.StatusOK)
}
