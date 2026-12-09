package httpapi

import (
	"context"
	"errors"
	"fmt"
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
func (a *api) requireUser(next http.Handler, adminOnly bool) http.Handler {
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
		if tok.Scope != "" {
			writeError(w, http.StatusForbidden, "This token can only read the OPDS catalog")
			return
		}
		if viaCookie && r.Method != http.MethodGet && r.Method != http.MethodHead && r.Header.Get(csrfHeader) == "" {
			writeError(w, http.StatusForbidden, "missing "+csrfHeader+" header")
			return
		}
		if adminOnly && !u.IsAdmin {
			writeError(w, http.StatusForbidden, "admin only")
			return
		}
		ctx := context.WithValue(context.WithValue(r.Context(), userKey, u), tokenKey, tok)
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
	expires := time.Now().Add(a.SessionTTL)
	exp := expires.Unix()
	if _, err := a.Store.CreateToken(r.Context(), u.ID, "session", auth.HashSecret(secret), browserName(r.UserAgent()), "web", &exp); err != nil {
		a.internal(w, r, err)
		return
	}
	a.setCookie(w, r, secret, expires)
	writeJSON(w, status, loginResponse{User: u})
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
	hash, err := auth.HashPassword(req.Password)
	if err != nil {
		a.internal(w, r, err)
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
	ip := a.clientIP(r)
	key := ip + "|" + strings.ToLower(req.Username)
	for _, c := range []struct {
		lim *auth.Limiter
		key string
	}{{a.ipLimit, ip}, {a.userLimit, key}} {
		if ok, wait := c.lim.Allowed(c.key); !ok {
			w.Header().Set("Retry-After", strconv.Itoa(int(wait.Seconds())+1))
			writeError(w, http.StatusTooManyRequests, fmt.Sprintf("too many attempts; try again in %d seconds", int(wait.Seconds())+1))
			return
		}
	}
	u, err := a.Store.UserByName(r.Context(), req.Username)
	switch {
	case errors.Is(err, store.ErrNotFound):
		auth.VerifyAgainstNothing(req.Password)
	case err != nil:
		a.internal(w, r, err)
		return
	}
	if u == nil || u.Disabled || !auth.VerifyPassword(req.Password, u.PasswordHash) {
		a.ipLimit.Fail(ip)
		a.userLimit.Fail(key)
		writeError(w, http.StatusUnauthorized, "wrong username or password")
		return
	}
	a.userLimit.Reset(key)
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
	hash, err := auth.HashPassword(req.Password)
	if err != nil {
		a.internal(w, r, err)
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
	key := a.clientIP(r) + "|" + strings.ToLower(u.Username)
	if ok, wait := a.userLimit.Allowed(key); !ok {
		w.Header().Set("Retry-After", strconv.Itoa(int(wait.Seconds())+1))
		writeError(w, http.StatusTooManyRequests, fmt.Sprintf("too many attempts; try again in %d seconds", int(wait.Seconds())+1))
		return
	}
	if !auth.VerifyPassword(req.Current, u.PasswordHash) {
		a.userLimit.Fail(key)
		writeError(w, http.StatusForbidden, "current password is wrong")
		return
	}
	a.userLimit.Reset(key)
	if err := auth.ValidateCredentials(u.Username, req.New); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	hash, err := auth.HashPassword(req.New)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	// Revokes every token, including this one; the client signs in again.
	if err := a.Store.SetPassword(r.Context(), u.ID, hash); err != nil {
		a.internal(w, r, err)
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
