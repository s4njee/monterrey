package httpapi

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"time"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/store"
)

// Checking or hashing a password takes 64 MB and most of a processor core, by design. So
// few run at once, a limited number wait, and every attempt is counted before it is checked.

const (
	passwordSlots   = 2
	passwordWaiting = 64
	// maxPassword is the longest password accepted anywhere, in bytes.
	maxPassword = 1024
	// maxUsername bounds the names sign-in looks up and counts.
	maxUsername = 128
)

var errBusy = errors.New("the server is busy; try again in a moment")

type passwordQueue struct{ running, waiting chan struct{} }

func newPasswordQueue() *passwordQueue {
	return &passwordQueue{make(chan struct{}, passwordSlots), make(chan struct{}, passwordSlots+passwordWaiting)}
}

// enter waits for a turn. done must be called when err is nil.
func (q *passwordQueue) enter(ctx context.Context) (done func(), err error) {
	select {
	case q.waiting <- struct{}{}:
	default:
		return nil, errBusy
	}
	select {
	case q.running <- struct{}{}:
		return func() { <-q.running; <-q.waiting }, nil
	case <-ctx.Done():
		<-q.waiting
		return nil, ctx.Err()
	}
}

// hashPassword hashes a new password in turn, or answers why it can't.
func (a *api) hashPassword(w http.ResponseWriter, r *http.Request, password string) (string, bool) {
	done, err := a.passwords.enter(r.Context())
	if err != nil {
		a.passwordBusy(w, r, err)
		return "", false
	}
	defer done()
	hash, err := auth.HashPassword(password)
	if err != nil {
		a.internal(w, r, err)
		return "", false
	}
	return hash, true
}

func (a *api) passwordBusy(w http.ResponseWriter, r *http.Request, err error) {
	if r.Context().Err() == nil {
		w.Header().Set("Retry-After", "5")
		writeError(w, http.StatusServiceUnavailable, err.Error())
	}
}

func tooManyAttempts(w http.ResponseWriter, wait time.Duration) {
	seconds := int(wait.Seconds()) + 1
	w.Header().Set("Retry-After", strconv.Itoa(seconds))
	writeError(w, http.StatusTooManyRequests, fmt.Sprintf("too many attempts; try again in %d seconds", seconds))
}

// checkPassword reports whether password is u's, within the sign-in limits for the
// address and account. u is nil for a name nobody has, which takes as long to refuse.
// answered means the response has been written: too many attempts, or a busy server.
func (a *api) checkPassword(w http.ResponseWriter, r *http.Request, username, password string, u *store.User) (ok, answered bool) {
	ip := limitKey(a.clientIP(r))
	account := ip + "|" + strings.ToLower(username)
	allowed, wait := a.ipLimit.Take(ip)
	if !allowed {
		tooManyAttempts(w, wait)
		return false, true
	}
	if allowed, wait = a.userLimit.Take(account); !allowed {
		a.ipLimit.Return(ip)
		tooManyAttempts(w, wait)
		return false, true
	}
	done, err := a.passwords.enter(r.Context())
	if err != nil {
		a.ipLimit.Return(ip)
		a.userLimit.Return(account)
		a.passwordBusy(w, r, err)
		return false, true
	}
	defer done()
	if u == nil || u.Disabled || len(password) > maxPassword {
		auth.VerifyAgainstNothing(password[:min(len(password), maxPassword)])
		return false, false
	}
	if !auth.VerifyPassword(password, u.PasswordHash) {
		return false, false
	}
	a.ipLimit.Return(ip)
	a.userLimit.Reset(account)
	return true, false
}

// limitKey is what an address is counted under. One IPv6 customer has at least a /64 of
// addresses, so those count as one.
func limitKey(ip string) string {
	addr, err := netip.ParseAddr(ip)
	if err != nil {
		return ip
	}
	addr = addr.Unmap().WithZone("")
	if addr.Is6() {
		if p, err := addr.Prefix(64); err == nil {
			return p.String()
		}
	}
	return addr.String()
}

// sameSite keeps the routes that need no session to the web app's own pages, and to apps,
// which send neither of the headers it goes by.
func (a *api) sameSite(next http.Handler) http.Handler {
	guard := http.NewCrossOriginProtection()
	if a.PublicURL != nil {
		_ = guard.AddTrustedOrigin(a.PublicURL.Scheme + "://" + a.PublicURL.Host)
	}
	guard.SetDenyHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		writeError(w, http.StatusForbidden, "this request came from another site")
	}))
	return guard.Handler(next)
}
