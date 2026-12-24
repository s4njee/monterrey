// OPDS supports reader clients without the application's cookie or device flow.
package httpapi

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/rwpm"
	"monterrey/server/internal/store"
)

const opdsTokenPrefix = "opds_"

// Clients can fetch many covers and pages in parallel with the same Basic
// credentials. Cache successful checks briefly, bound expensive Argon2 work,
// and always re-read the user so disabling it or changing its password takes
// effect immediately. Keys are process-keyed digests, not credentials.
type opdsAuthState struct {
	key   [32]byte
	mu    sync.Mutex
	valid map[[32]byte]opdsPasswordCheck
	// checking has the credentials being checked now.
	checking map[[32]byte]*opdsChecking
}

type opdsChecking struct {
	turn chan struct{}
	uses int
}

type opdsPasswordCheck struct {
	passwordHash string
	expires      time.Time
}

func newOPDSAuth() *opdsAuthState {
	s := &opdsAuthState{valid: map[[32]byte]opdsPasswordCheck{}, checking: map[[32]byte]*opdsChecking{}}
	_, _ = rand.Read(s.key[:])
	return s
}

func (s *opdsAuthState) digest(header string) (out [32]byte) {
	h := hmac.New(sha256.New, s.key[:])
	h.Write([]byte(header))
	h.Sum(out[:0])
	return out
}

func (s *opdsAuthState) checked(key [32]byte, hash string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	value := s.valid[key]
	return value.passwordHash == hash && value.expires.After(time.Now())
}

func (s *opdsAuthState) remember(key [32]byte, hash string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := time.Now()
	if len(s.valid) >= 256 {
		for k, v := range s.valid {
			if !v.expires.After(now) {
				delete(s.valid, k)
			}
		}
	}
	if len(s.valid) < 256 {
		s.valid[key] = opdsPasswordCheck{hash, now.Add(time.Minute)}
	}
}

// one waits until nobody else is checking the same credentials.
func (s *opdsAuthState) one(ctx context.Context, key [32]byte) (unlock func(), err error) {
	s.mu.Lock()
	c := s.checking[key]
	if c == nil {
		c = &opdsChecking{turn: make(chan struct{}, 1)}
		s.checking[key] = c
	}
	c.uses++
	s.mu.Unlock()
	leave := func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		if c.uses--; c.uses == 0 {
			delete(s.checking, key)
		}
	}
	select {
	case c.turn <- struct{}{}:
		return func() { <-c.turn; leave() }, nil
	case <-ctx.Done():
		leave()
		return nil, ctx.Err()
	}
}

const opdsAuthType = "application/opds-authentication+json"

// opdsAuthDocument is the OPDS Authentication 1.0 document. Its error is for clients
// that show the server's own message.
func (a *api) opdsAuthDocument(r *http.Request, problem string) (string, []byte) {
	base := rwpm.RequestBase(r)
	if a.PublicURL != nil {
		base = strings.TrimSuffix(a.PublicURL.String(), "/")
	}
	id := base + "/opds/auth"
	doc := map[string]any{
		"id": id, "title": "Monterrey",
		"description": "Sign in with your user name and password, or a catalog token as the password.",
		"links":       []opdsLink{{Rel: "start", Href: base + "/opds", Type: opdsJSON}},
		"authentication": []any{map[string]any{
			"type": "http://opds-spec.org/auth/basic", "labels": map[string]string{"login": "User name", "password": "Password or catalog token"},
		}},
	}
	if problem != "" {
		doc["error"] = problem
	}
	body, _ := json.Marshal(doc)
	return id, body
}

func (a *api) opdsAuthentication(w http.ResponseWriter, r *http.Request) {
	_, body := a.opdsAuthDocument(r, "")
	w.Header().Set("Content-Type", opdsAuthType)
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(body)
}

func (a *api) opdsUnauthorized(w http.ResponseWriter, r *http.Request) {
	id, body := a.opdsAuthDocument(r, "sign in to the catalog")
	w.Header().Set("Content-Type", opdsAuthType)
	w.Header().Add("Link", "<"+id+`>; rel="http://opds-spec.org/auth/document"; type="`+opdsAuthType+`"`)
	w.Header().Add("WWW-Authenticate", `Basic realm="Monterrey OPDS", charset="UTF-8"`)
	w.Header().Add("WWW-Authenticate", `Bearer realm="Monterrey OPDS"`)
	w.WriteHeader(http.StatusUnauthorized)
	_, _ = w.Write(body)
}

// opdsResponse keeps even covers, files, and partial responses out of shared
// caches. Their regular API handlers set their own private cache headers.
type opdsResponse struct{ http.ResponseWriter }

func (w opdsResponse) WriteHeader(status int) {
	w.Header().Set("Cache-Control", "private, no-store")
	w.ResponseWriter.WriteHeader(status)
}

func (w opdsResponse) Write(data []byte) (int, error) {
	w.Header().Set("Cache-Control", "private, no-store")
	return w.ResponseWriter.Write(data)
}

func (a *api) requireOPDS(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w = opdsResponse{w}
		w.Header().Set("Cache-Control", "private, no-store")
		w.Header().Add("Vary", "Authorization")
		header := r.Header.Get("Authorization")
		scheme, value, _ := strings.Cut(header, " ")
		username, password, basic := r.BasicAuth()
		var u *store.User
		switch {
		case strings.EqualFold(scheme, "Bearer"):
			u = a.opdsTokenUser(w, r, "", strings.TrimSpace(value))
		case basic && len(password) == len(opdsTokenPrefix)+43 && strings.HasPrefix(password, opdsTokenPrefix):
			u = a.opdsTokenUser(w, r, username, password)
		case basic:
			u = a.opdsBasicUser(w, r, username, password)
		default:
			a.opdsUnauthorized(w, r)
		}
		if u != nil {
			next.ServeHTTP(w, r.WithContext(store.Locked(context.WithValue(r.Context(), userKey, u), u.ID)))
		}
	})
}

func (a *api) opdsTokenUser(w http.ResponseWriter, r *http.Request, username, secret string) *store.User {
	if len(secret) != 43 && (len(secret) != len(opdsTokenPrefix)+43 || !strings.HasPrefix(secret, opdsTokenPrefix)) {
		a.opdsUnauthorized(w, r)
		return nil
	}
	u, token, err := a.Store.Authenticate(r.Context(), auth.HashSecret(secret))
	if err != nil {
		if errors.Is(err, store.ErrNotFound) {
			a.opdsUnauthorized(w, r)
		} else {
			a.internal(w, r, err)
		}
		return nil
	}
	_, _, viaBasic := r.BasicAuth()
	if u.Disabled || token.Kind != "device" || token.Scope != "" && token.Scope != "opds" ||
		viaBasic && (token.Scope != "opds" || !strings.EqualFold(username, u.Username)) {
		a.opdsUnauthorized(w, r)
		return nil
	}
	return u
}

func (a *api) opdsBasicUser(w http.ResponseWriter, r *http.Request, username, password string) *store.User {
	if auth.ValidateUsername(username) != nil || len(password) == 0 || len(password) > 1024 {
		a.opdsUnauthorized(w, r)
		return nil
	}
	// Normalize equivalent Basic header encodings without retaining the password.
	key := a.opdsAuth.digest(strings.ToLower(username) + ":" + password)
	u, err := a.Store.UserByName(r.Context(), username)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		a.internal(w, r, err)
		return nil
	}
	if u != nil && !u.Disabled && !u.TwoFactor && a.opdsAuth.checked(key, u.PasswordHash) {
		return u
	}
	// A client's parallel requests wait for the first one's check rather than each
	// making (and counting) its own.
	unlock, err := a.opdsAuth.one(r.Context(), key)
	if err != nil {
		return nil
	}
	defer unlock()
	if u != nil && !u.Disabled && !u.TwoFactor && a.opdsAuth.checked(key, u.PasswordHash) {
		return u
	}
	ok, answered := a.checkPassword(w, r, username, password, u)
	if answered {
		return nil
	}
	if ok && !u.TwoFactor { // a catalog can't ask for a code: those accounts use a token
		a.opdsAuth.remember(key, u.PasswordHash)
		return u
	}
	a.opdsUnauthorized(w, r)
	return nil
}

// tokenName trims a new token's name and answers the request if it won't do.
func tokenName(w http.ResponseWriter, name *string) bool {
	*name = strings.TrimSpace(*name)
	if *name == "" || utf8.RuneCountInString(*name) > 64 || strings.ContainsFunc(*name, unicode.IsControl) {
		writeError(w, http.StatusBadRequest, "name must contain 1 to 64 characters without control codes")
		return false
	}
	return true
}

func (a *api) createOPDSToken(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Name string `json:"name"`
	}
	if !readJSON(w, r, &body) || !tokenName(w, &body.Name) {
		return
	}
	secret, err := auth.NewSecret()
	if err != nil {
		a.internal(w, r, err)
		return
	}
	secret = opdsTokenPrefix + secret
	device, err := a.Store.CreateOPDSToken(r.Context(), currentUser(r).ID, auth.HashSecret(secret), body.Name)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"token": secret, "device": device})
}
