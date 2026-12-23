package httpapi

import (
	"maps"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/store"
)

// Private shelves (backlog B14.10): books and libraries a reader keeps out of home, lists,
// search, history and statistics until they give their PIN. The lock is about what's on
// show, for someone looking over a shoulder or handed a tablet: a private book still opens
// by its address, and devices still sync it, so no place or note is lost.

const (
	// unlockedFor is how long private shelves stay open without a request.
	unlockedFor = 30 * time.Minute
	// privateHeader set to "include" gives an app or the desktop program everything, for
	// the copy it keeps for offline use. It hides what's private itself.
	privateHeader = "X-Monterrey-Private"
)

// unlockedShelves are the sessions and devices whose private shelves are open, by token,
// and when each last asked for something. A restart locks them all.
type unlockedShelves struct {
	mu   sync.Mutex
	last map[int64]time.Time
}

// open reports whether a token's shelves are open, and keeps them so.
func (u *unlockedShelves) open(token int64, now time.Time) bool {
	u.mu.Lock()
	defer u.mu.Unlock()
	last, ok := u.last[token]
	if !ok {
		return false
	}
	if now.Sub(last) > unlockedFor {
		delete(u.last, token)
		return false
	}
	u.last[token] = now
	return true
}

func (u *unlockedShelves) set(token int64, open bool, now time.Time) {
	u.mu.Lock()
	defer u.mu.Unlock()
	for id, last := range u.last {
		if now.Sub(last) > unlockedFor {
			delete(u.last, id)
		}
	}
	if !open {
		delete(u.last, token)
		return
	}
	if u.last == nil {
		u.last = map[int64]time.Time{}
	}
	u.last[token] = now
}

// showsPrivate reports whether a request's lists hold what its reader keeps private.
func (a *api) showsPrivate(r *http.Request, tok *store.Token) bool {
	return a.unlocked.open(tok.ID, time.Now()) || ownDevice(tok) && r.Header.Get(privateHeader) == "include"
}

// ownDevice tells an app or the desktop program from a browser and from a script's token.
func ownDevice(tok *store.Token) bool { return tok.Kind == "device" && tok.Scope == "" }

type privateState struct {
	On       bool `json:"on"`
	Unlocked bool `json:"unlocked"`
	// Left out for a browser while locked.
	Books     []string `json:"books,omitempty"`
	Libraries []int64  `json:"libraries,omitempty"`
	// Those of the books asked about that are private.
	Private []string `json:"private,omitempty"`
}

func (a *api) writePrivate(w http.ResponseWriter, r *http.Request) {
	u, tok := currentUser(r), currentToken(r)
	pin, err := a.Store.PrivatePIN(r.Context(), u.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	out := privateState{On: pin != ""}
	out.Unlocked = out.On && a.unlocked.open(tok.ID, time.Now())
	if out.Unlocked || out.On && ownDevice(tok) {
		items, err := a.Store.PrivateItems(r.Context(), u.ID)
		if err != nil {
			a.internal(w, r, err)
			return
		}
		out.Books, out.Libraries = items.Books, items.Libraries
	}
	// A browser asks about the books it keeps for offline, whose ids it has anyway.
	if of := r.URL.Query().Get("of"); of != "" && out.On {
		private, err := a.Store.LockedAway(store.Locked(r.Context(), u.ID), strings.Split(of, ","))
		if err != nil {
			a.internal(w, r, err)
			return
		}
		out.Private = slices.Sorted(maps.Keys(private))
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, out)
}

func (a *api) privateShelves(w http.ResponseWriter, r *http.Request) { a.writePrivate(w, r) }

type pinRequest struct {
	PIN string `json:"pin"`
	// Password is the account's, for a forgotten PIN.
	Password string `json:"password"`
}

// checkPIN reports whether the PIN or the password given is the reader's, or answers why not.
func (a *api) checkPIN(w http.ResponseWriter, r *http.Request, req pinRequest) bool {
	u := currentUser(r)
	if req.PIN == "" && req.Password != "" {
		if u.PasswordHash == "" {
			writeError(w, http.StatusForbidden, "Your account has no password. Ask an admin to set one.")
			return false
		}
		ok, answered := a.checkPassword(w, r, u.Username, req.Password, u)
		if !ok && !answered { // 403, not 401: the session is fine
			writeError(w, http.StatusForbidden, "That password isn't right.")
		}
		return ok
	}
	hash, err := a.Store.PrivatePIN(r.Context(), u.ID)
	if err != nil {
		a.internal(w, r, err)
		return false
	}
	if hash == "" {
		writeError(w, http.StatusConflict, "Private shelves aren't turned on.")
		return false
	}
	account := strconv.FormatInt(u.ID, 10)
	if ok, wait := a.pins.Take(account); !ok {
		tooManyAttempts(w, wait)
		return false
	}
	done, err := a.passwords.enter(r.Context())
	if err != nil {
		a.pins.Return(account)
		a.passwordBusy(w, r, err)
		return false
	}
	defer done()
	if len(req.PIN) > maxPassword || !auth.VerifyPassword(req.PIN, hash) {
		writeError(w, http.StatusForbidden, "That PIN isn't right.")
		return false
	}
	a.pins.Reset(account)
	return true
}

// setPrivatePIN turns private shelves on, or changes the PIN, given the current one or the
// account's password.
func (a *api) setPrivatePIN(w http.ResponseWriter, r *http.Request) {
	var req struct {
		New string `json:"new"`
		pinRequest
	}
	if !readJSON(w, r, &req) {
		return
	}
	if n := utf8.RuneCountInString(req.New); n < 4 || n > 32 {
		writeError(w, http.StatusBadRequest, "Choose a PIN of 4 to 32 characters.")
		return
	}
	u := currentUser(r)
	current, err := a.Store.PrivatePIN(r.Context(), u.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if current != "" && !a.checkPIN(w, r, req.pinRequest) {
		return
	}
	hash, ok := a.hashPassword(w, r, req.New)
	if !ok {
		return
	}
	if err := a.Store.SetPrivatePIN(r.Context(), u.ID, hash); err != nil {
		a.internal(w, r, err)
		return
	}
	a.unlocked.set(currentToken(r).ID, true, time.Now())
	a.writePrivate(w, r)
}

func (a *api) unlockPrivate(w http.ResponseWriter, r *http.Request) {
	var req pinRequest
	if !readJSON(w, r, &req) || !a.checkPIN(w, r, req) {
		return
	}
	a.unlocked.set(currentToken(r).ID, true, time.Now())
	a.writePrivate(w, r)
}

func (a *api) lockPrivate(w http.ResponseWriter, r *http.Request) {
	a.unlocked.set(currentToken(r).ID, false, time.Now())
	a.writePrivate(w, r)
}

// turnOffPrivate shows everything again and forgets the PIN.
func (a *api) turnOffPrivate(w http.ResponseWriter, r *http.Request) {
	var req pinRequest
	if !readJSON(w, r, &req) || !a.checkPIN(w, r, req) {
		return
	}
	if err := a.Store.SetPrivatePIN(r.Context(), currentUser(r).ID, ""); err != nil {
		a.internal(w, r, err)
		return
	}
	a.unlocked.set(currentToken(r).ID, false, time.Now())
	a.writePrivate(w, r)
}

// markPrivate makes books and libraries private, or, once unlocked, shows them again.
func (a *api) markPrivate(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Private   *bool    `json:"private"`
		Books     []string `json:"books"`
		Libraries []int64  `json:"libraries"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if n := len(req.Books) + len(req.Libraries); req.Private == nil || n == 0 || n > 1000 {
		writeError(w, http.StatusBadRequest, "say whether 1 to 1000 books or libraries are private")
		return
	}
	u := currentUser(r)
	pin, err := a.Store.PrivatePIN(r.Context(), u.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if pin == "" {
		writeError(w, http.StatusConflict, "Choose a PIN for private shelves first, in your account's settings.")
		return
	}
	if !*req.Private && !a.unlocked.open(currentToken(r).ID, time.Now()) {
		writeError(w, http.StatusForbidden, "Unlock your private shelves first.")
		return
	}
	if err := a.Store.SetPrivate(r.Context(), u.ID, store.Private{Books: req.Books, Libraries: req.Libraries}, *req.Private); err != nil {
		a.internal(w, r, err)
		return
	}
	a.writePrivate(w, r)
}
