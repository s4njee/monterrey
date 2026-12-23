package httpapi

import (
	"context"
	"errors"
	"math"
	"net/http"
	"strconv"
	"strings"
	"time"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/store"
)

const (
	sessionCookie = "monterrey_session"
	// csrfHeader must accompany cookie-authenticated writes. Browsers can't send a
	// custom header cross-site without a CORS preflight, which this server never allows.
	csrfHeader = "X-Monterrey-CSRF"
)

type ctxKey int

const (
	userKey ctxKey = iota
	tokenKey
)

func currentUser(r *http.Request) *store.User {
	u, _ := r.Context().Value(userKey).(*store.User)
	return u
}
func currentToken(r *http.Request) *store.Token {
	t, _ := r.Context().Value(tokenKey).(*store.Token)
	return t
}

// requireUser authenticates by bearer token (devices) or session cookie (web).
func (a *api) requireUser(next http.Handler, access int) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		secret, viaCookie := "", false
		if h := r.Header.Get("Authorization"); strings.HasPrefix(h, "Bearer ") {
			secret = strings.TrimSpace(strings.TrimPrefix(h, "Bearer "))
		} else if c, err := r.Cookie(sessionCookie); err == nil {
			secret, viaCookie = c.Value, true
		}
		if secret == "" {
			writeError(w, http.StatusUnauthorized, "sign in required")
			return
		}
		u, tok, err := a.Store.Authenticate(r.Context(), auth.HashSecret(secret))
		if errors.Is(err, store.ErrNotFound) {
			if viaCookie {
				a.clearCookie(w, r)
			}
			writeError(w, http.StatusUnauthorized, "sign in required")
			return
		}
		if err != nil {
			a.internal(w, r, err)
			return
		}
		if refusal := scopeRefusal(tok.Scope, r); refusal != "" {
			writeError(w, http.StatusForbidden, refusal)
			return
		}
		if viaCookie && r.Method != http.MethodGet && r.Method != http.MethodHead && r.Header.Get(csrfHeader) == "" {
			writeError(w, http.StatusForbidden, "missing "+csrfHeader+" header")
			return
		}
		switch {
		case access == admin && !u.IsAdmin:
			writeError(w, http.StatusForbidden, "admin only")
			return
		case access == uploader && !u.CanUpload:
			writeError(w, http.StatusForbidden, "your account can't add books")
			return
		case access == editor && !u.CanEdit:
			writeError(w, http.StatusForbidden, "your account can't edit books' details")
			return
		}
		ctx := context.WithValue(context.WithValue(r.Context(), userKey, u), tokenKey, tok)
		if !a.showsPrivate(r, tok) {
			ctx = store.Locked(ctx, u.ID)
		}
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

func (a *api) secure(r *http.Request) bool {
	return r.TLS != nil || r.Header.Get("X-Forwarded-Proto") == "https" || (a.PublicURL != nil && a.PublicURL.Scheme == "https")
}

func (a *api) setCookie(w http.ResponseWriter, r *http.Request, secret string, expires time.Time) {
	http.SetCookie(w, &http.Cookie{
		Name: sessionCookie, Value: secret, Path: "/", Expires: expires,
		HttpOnly: true, Secure: a.secure(r), SameSite: http.SameSiteLaxMode,
	})
}

func (a *api) clearCookie(w http.ResponseWriter, r *http.Request) {
	http.SetCookie(w, &http.Cookie{Name: sessionCookie, Value: "", Path: "/", MaxAge: -1, HttpOnly: true, Secure: a.secure(r), SameSite: http.SameSiteLaxMode})
}

type loginRequest struct {
	Username string `json:"username"`
	Password string `json:"password"`
	// Client is "web" (session cookie) or "device" (bearer token in the body).
	Client     string `json:"client"`
	DeviceName string `json:"deviceName"`
	Platform   string `json:"platform"`
	// Code is from an authenticator app, or a recovery code, for accounts that ask (428).
	Code string `json:"code"`
}

type loginResponse struct {
	User   *store.User  `json:"user"`
	Token  string       `json:"token,omitempty"` // device clients only
	Device *store.Token `json:"device,omitempty"`
}

// issue creates a session (cookie) or device token for u and writes the response.
func (a *api) issue(w http.ResponseWriter, r *http.Request, u *store.User, req loginRequest, status int) {
	secret, err := auth.NewSecret()
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if req.Client == "device" {
		name := strings.TrimSpace(req.DeviceName)
		if name == "" {
			name = "Device"
		}
		tok, err := a.Store.CreateToken(r.Context(), u.ID, "device", auth.HashSecret(secret), limit(name, 64), limit(req.Platform, 32), nil)
		if err != nil {
			a.internal(w, r, err)
			return
		}
		writeJSON(w, status, loginResponse{User: u, Token: secret, Device: tok})
		return
	}
	if a.setSession(w, r, u.ID, secret) == nil {
		writeJSON(w, status, loginResponse{User: u})
	}
}

// startSession signs this browser in. An error has been answered.
func (a *api) startSession(w http.ResponseWriter, r *http.Request, userID int64) error {
	secret, err := auth.NewSecret()
	if err != nil {
		a.internal(w, r, err)
		return err
	}
	return a.setSession(w, r, userID, secret)
}

func (a *api) setSession(w http.ResponseWriter, r *http.Request, userID int64, secret string) error {
	expires := time.Now().Add(a.SessionTTL)
	exp := expires.Unix()
	if _, err := a.Store.CreateToken(r.Context(), userID, "session", auth.HashSecret(secret), browserName(r.UserAgent()), "web", &exp); err != nil {
		a.internal(w, r, err)
		return err
	}
	a.setCookie(w, r, secret, expires)
	return nil
}

func limit(s string, n int) string {
	s = strings.TrimSpace(s)
	if len(s) > n {
		return s[:n]
	}
	return s
}

func (a *api) setupStatus(w http.ResponseWriter, r *http.Request) {
	n, err := a.Store.UserCount(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"needsSetup": n == 0})
}

// setup creates the first admin. It only works while no users exist.
func (a *api) setup(w http.ResponseWriter, r *http.Request) {
	var req loginRequest
	if !readJSON(w, r, &req) {
		return
	}
	if err := auth.ValidateCredentials(req.Username, req.Password); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	// Answered before any hashing: this route stays open to everyone after setup.
	if n, err := a.Store.UserCount(r.Context()); err != nil {
		a.internal(w, r, err)
		return
	} else if n > 0 {
		writeError(w, http.StatusConflict, "setup is already complete")
		return
	}
	hash, ok := a.hashPassword(w, r, req.Password)
	if !ok {
		return
	}
	u, err := a.Store.CreateFirstAdmin(r.Context(), req.Username, hash)
	if errors.Is(err, store.ErrConflict) {
		writeError(w, http.StatusConflict, "setup is already complete")
		return
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	a.log.Info("first admin created", "username", u.Username)
	a.issue(w, r, u, req, http.StatusCreated)
}

func (a *api) login(w http.ResponseWriter, r *http.Request) {
	var req loginRequest
	if !readJSON(w, r, &req) {
		return
	}
	var u *store.User
	if len(req.Username) <= maxUsername {
		var err error
		if u, err = a.Store.UserByName(r.Context(), req.Username); err != nil && !errors.Is(err, store.ErrNotFound) {
			a.internal(w, r, err)
			return
		}
	} else {
		req.Username = req.Username[:maxUsername]
	}
	ok, answered := a.checkPassword(w, r, req.Username, req.Password, u)
	if answered {
		return
	}
	if !ok {
		writeError(w, http.StatusUnauthorized, "wrong username or password")
		return
	}
	if !a.checkCode(w, r, u, req.Code) {
		return
	}
	a.issue(w, r, u, req, http.StatusOK)
}

func (a *api) register(w http.ResponseWriter, r *http.Request) {
	if !a.AllowRegistration {
		writeError(w, http.StatusForbidden, "registration is disabled")
		return
	}
	var req loginRequest
	if !readJSON(w, r, &req) {
		return
	}
	if err := auth.ValidateCredentials(req.Username, req.Password); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	ip := limitKey(a.clientIP(r))
	if ok, wait := a.signups.Take(ip); !ok {
		tooManyAttempts(w, wait)
		return
	}
	hash, ok := a.hashPassword(w, r, req.Password)
	if !ok {
		a.signups.Return(ip)
		return
	}
	u, err := a.Store.CreateUser(r.Context(), req.Username, hash, false)
	if errors.Is(err, store.ErrConflict) {
		writeError(w, http.StatusConflict, "username is taken")
		return
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	a.issue(w, r, u, req, http.StatusCreated)
}

func (a *api) logout(w http.ResponseWriter, r *http.Request) {
	if t := currentToken(r); t != nil {
		_ = a.Store.RevokeToken(r.Context(), currentUser(r).ID, t.ID)
	}
	a.clearCookie(w, r)
	w.WriteHeader(http.StatusNoContent)
}

func (a *api) me(w http.ResponseWriter, r *http.Request) {
	u := currentUser(r)
	counts, err := a.Store.StatusCounts(r.Context(), u.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	speed, samples, err := a.Store.ReadingSpeed(r.Context(), u.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"user": u, "counts": counts,
		"readingSpeed": map[string]any{"wordsPerMinute": math.Round(speed), "samples": samples, "measured": samples >= store.MinReadingSamples}})
}

func (a *api) changePassword(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Current string `json:"current"`
		New     string `json:"new"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	u := currentUser(r)
	// Same limits as sign-in, so a stolen session can't be used to guess the password.
	// 403, not 401: the session is fine, and clients treat 401 as "signed out".
	ok, answered := a.checkPassword(w, r, u.Username, req.Current, u)
	if answered {
		return
	}
	if !ok {
		writeError(w, http.StatusForbidden, "current password is wrong")
		return
	}
	if err := auth.ValidateCredentials(u.Username, req.New); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	hash, ok := a.hashPassword(w, r, req.New)
	if !ok {
		return
	}
	// Revokes every token, including this one. With ?stay, the client gets a new one in its
	// place; others sign in again.
	if err := a.Store.SetPassword(r.Context(), u.ID, hash); err != nil {
		a.internal(w, r, err)
		return
	}
	if t := currentToken(r); t != nil && r.URL.Query().Has("stay") {
		req := loginRequest{Client: "web"}
		if t.Kind == "device" {
			req = loginRequest{Client: "device", DeviceName: t.Name, Platform: t.Platform}
		}
		a.issue(w, r, u, req, http.StatusOK)
		return
	}
	a.clearCookie(w, r)
	w.WriteHeader(http.StatusNoContent)
}

func (a *api) devices(w http.ResponseWriter, r *http.Request) {
	toks, err := a.Store.Tokens(r.Context(), currentUser(r).ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	current := currentToken(r)
	type device struct {
		store.Token
		Current bool `json:"current"`
	}
	out := make([]device, len(toks))
	for i, t := range toks {
		out[i] = device{t, current != nil && t.ID == current.ID}
	}
	writeJSON(w, http.StatusOK, out)
}

// renameDevice names a session or device, e.g. "Galaxy Tab S9" (PR-3).
func (a *api) renameDevice(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		writeError(w, http.StatusBadRequest, "bad id")
		return
	}
	var req struct {
		Name string `json:"name"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	name := strings.TrimSpace(req.Name)
	if name == "" || len(name) > 64 {
		writeError(w, http.StatusBadRequest, "name must be 1 to 64 bytes")
		return
	}
	if err := a.Store.RenameToken(r.Context(), currentUser(r).ID, id, name); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (a *api) revokeDevice(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		writeError(w, http.StatusBadRequest, "bad id")
		return
	}
	if err := a.Store.RevokeToken(r.Context(), currentUser(r).ID, id); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// browserName turns a User-Agent into "Firefox on Linux"-style text for the devices list.
func browserName(ua string) string {
	browser := "Browser"
	for _, b := range []struct{ token, name string }{
		{"Firefox/", "Firefox"}, {"Edg/", "Edge"}, {"OPR/", "Opera"}, {"Chrome/", "Chrome"}, {"Safari/", "Safari"},
	} {
		if strings.Contains(ua, b.token) {
			browser = b.name
			break
		}
	}
	for _, o := range []struct{ token, name string }{
		{"iPhone", "iPhone"}, {"iPad", "iPad"}, {"Android", "Android"}, {"Windows", "Windows"},
		{"Mac OS X", "macOS"}, {"CrOS", "ChromeOS"}, {"Linux", "Linux"},
	} {
		if strings.Contains(ua, o.token) {
			return browser + " on " + o.name
		}
	}
	return browser
}
