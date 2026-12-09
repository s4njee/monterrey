// OPDS supports reader clients without the application's cookie or device flow.
package httpapi

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/store"
)

const opdsTokenPrefix = "opds_"

// Clients can fetch many covers and pages in parallel with the same Basic
// credentials. Cache successful checks briefly, bound expensive Argon2 work,
// and always re-read the user so disabling it or changing its password takes
// effect immediately. Keys are process-keyed digests, not credentials.
type opdsAuthState struct {
	key    [32]byte
	checks chan struct{}
	mu     sync.Mutex
	valid  map[[32]byte]opdsPasswordCheck
}

type opdsPasswordCheck struct {
	passwordHash string
	expires      time.Time
}

func newOPDSAuth() *opdsAuthState {
	s := &opdsAuthState{checks: make(chan struct{}, 2), valid: make(map[[32]byte]opdsPasswordCheck)}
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

func opdsUnauthorized(w http.ResponseWriter) {
	w.Header().Add("WWW-Authenticate", `Basic realm="Monterrey OPDS", charset="UTF-8"`)
	w.Header().Add("WWW-Authenticate", `Bearer realm="Monterrey OPDS"`)
	writeError(w, http.StatusUnauthorized, "sign in to the catalog")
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
			opdsUnauthorized(w)
		}
		if u != nil {
			next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), userKey, u)))
		}
	})
}

func (a *api) opdsTokenUser(w http.ResponseWriter, r *http.Request, username, secret string) *store.User {
	if len(secret) != 43 && (len(secret) != len(opdsTokenPrefix)+43 || !strings.HasPrefix(secret, opdsTokenPrefix)) {
		opdsUnauthorized(w)
		return nil
	}
	u, token, err := a.Store.Authenticate(r.Context(), auth.HashSecret(secret))
	if err != nil {
		if errors.Is(err, store.ErrNotFound) {
			opdsUnauthorized(w)
		} else {
			a.internal(w, r, err)
		}
		return nil
	}
	_, _, viaBasic := r.BasicAuth()
	if u.Disabled || token.Kind != "device" || token.Scope != "" && token.Scope != "opds" ||
		viaBasic && (token.Scope != "opds" || !strings.EqualFold(username, u.Username)) {
		opdsUnauthorized(w)
		return nil
	}
	return u
}

func (a *api) opdsBasicUser(w http.ResponseWriter, r *http.Request, username, password string) *store.User {
	if auth.ValidateUsername(username) != nil || len(password) == 0 || len(password) > 1024 {
		opdsUnauthorized(w)
		return nil
	}
	// Normalize equivalent Basic header encodings without retaining the password.
	key := a.opdsAuth.digest(strings.ToLower(username) + ":" + password)
	u, err := a.Store.UserByName(r.Context(), username)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		a.internal(w, r, err)
		return nil
	}
	if u != nil && !u.Disabled && a.opdsAuth.checked(key, u.PasswordHash) {
		return u
	}
	select {
	case a.opdsAuth.checks <- struct{}{}:
		defer func() { <-a.opdsAuth.checks }()
	case <-r.Context().Done():
		return nil
	}
	if u != nil && !u.Disabled && a.opdsAuth.checked(key, u.PasswordHash) {
		return u
	}
	ip := a.clientIP(r)
	account := ip + "|" + strings.ToLower(username)
	for _, check := range []struct {
		lim *auth.Limiter
		key string
	}{{a.ipLimit, ip}, {a.userLimit, account}} {
		if ok, wait := check.lim.Allowed(check.key); !ok {
			w.Header().Set("Retry-After", strconv.Itoa(int(wait.Seconds())+1))
			writeError(w, http.StatusTooManyRequests, "too many sign-in attempts")
			return nil
		}
	}
	if u == nil || u.Disabled {
		auth.VerifyAgainstNothing(password)
	} else if auth.VerifyPassword(password, u.PasswordHash) {
		a.opdsAuth.remember(key, u.PasswordHash)
		a.userLimit.Reset(account)
		return u
	}
	a.ipLimit.Fail(ip)
	a.userLimit.Fail(account)
	opdsUnauthorized(w)
	return nil
}

func (a *api) createOPDSToken(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Name string `json:"name"`
	}
	if !readJSON(w, r, &body) {
		return
	}
	body.Name = strings.TrimSpace(body.Name)
	if body.Name == "" || utf8.RuneCountInString(body.Name) > 64 || strings.ContainsFunc(body.Name, unicode.IsControl) {
		writeError(w, http.StatusBadRequest, "name must contain 1 to 64 characters without control codes")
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
