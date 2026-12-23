package httpapi

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/store"
)

// Invites (B11.7, B14.2): links that work once, where a new reader chooses a name and a
// password, or a reader an admin made chooses a password.

const (
	inviteDays    = 14 // unless an admin says otherwise
	maxInviteDays = 90
)

// newInvite makes an invite's secret. It goes after the link's #, which browsers don't
// send, so it isn't in any server's log.
func newInvite(days int) (link, hash string, expires int64, err error) {
	secret, err := auth.NewSecret()
	if err != nil {
		return "", "", 0, err
	}
	return "/join#" + secret, auth.HashSecret(secret), time.Now().AddDate(0, 0, days).Unix(), nil
}

// invite makes a link where a reader chooses their password.
func (a *api) invite(ctx context.Context, userID int64, days int) (link string, expires int64, err error) {
	link, hash, expires, err := newInvite(days)
	if err != nil {
		return "", 0, err
	}
	return link, expires, a.Store.SetInvite(ctx, userID, hash, expires)
}

// inviteLength reads how many days an invite should last; 0 is the usual.
func inviteLength(w http.ResponseWriter, days int) (int, bool) {
	if days < 0 || days > maxInviteDays {
		writeError(w, http.StatusBadRequest, fmt.Sprintf("an invite can last 1 to %d days", maxInviteDays))
		return 0, false
	}
	if days == 0 {
		days = inviteDays
	}
	return days, true
}

func (a *api) adminInvite(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	var req struct {
		Days int `json:"days"`
	}
	if r.ContentLength != 0 && !readJSON(w, r, &req) {
		return
	}
	days, ok := inviteLength(w, req.Days)
	if !ok {
		return
	}
	if _, err := a.Store.User(r.Context(), id); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	link, expires, err := a.invite(r.Context(), id, days)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"invite": link, "expiresAt": expires})
}

// adminInvites lists the invites for new readers nobody has used yet.
func (a *api) adminInvites(w http.ResponseWriter, r *http.Request) {
	list, err := a.Store.Invites(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, list)
}

// adminAddInvite makes a link that adds a reader. It is shown this once.
func (a *api) adminAddInvite(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Note string `json:"note"`
		Days int    `json:"days"`
		accessRequest
	}
	if !readJSON(w, r, &req) {
		return
	}
	req.Note = strings.TrimSpace(req.Note)
	if len(req.Note) > 200 {
		writeError(w, http.StatusBadRequest, "the note must be 200 bytes or shorter")
		return
	}
	days, ok := inviteLength(w, req.Days)
	access := store.ReaderAccess()
	if !ok || !a.apply(w, r, req.accessRequest, &access) {
		return
	}
	link, hash, expires, err := newInvite(days)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	v, err := a.Store.AddInvite(r.Context(), hash, req.Note, access, expires)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, struct {
		*store.Invite
		Link string `json:"invite"`
	}{v, link})
}

func (a *api) adminRemoveInvite(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	if err := a.Store.RemoveInvite(r.Context(), id); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// join tells whose invite a link is, and with a password, sets it and signs them in. An
// invite for a new reader has no username, and takes the one they choose.
func (a *api) join(w http.ResponseWriter, r *http.Request) {
	var req struct {
		loginRequest
		Invite string `json:"invite"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	ip := limitKey(a.clientIP(r))
	if ok, wait := a.ipLimit.Allowed(ip); !ok {
		w.Header().Set("Retry-After", strconv.Itoa(int(wait.Seconds())+1))
		writeError(w, http.StatusTooManyRequests, fmt.Sprintf("too many attempts; try again in %d seconds", int(wait.Seconds())+1))
		return
	}
	refuse := func(err error) {
		if !errors.Is(err, store.ErrNotFound) {
			a.internal(w, r, err)
			return
		}
		a.ipLimit.Fail(ip)
		writeError(w, http.StatusNotFound, "This invite has expired or was used already. Ask for another.")
	}
	hash := auth.HashSecret(req.Invite)
	v, err := a.Store.Invited(r.Context(), hash)
	if err != nil {
		refuse(err)
		return
	}
	if req.Password == "" {
		writeJSON(w, http.StatusOK, map[string]any{"username": v.Username, "new": v.UserID == 0})
		return
	}
	username := v.Username
	if v.UserID == 0 {
		username = strings.TrimSpace(req.Username)
	}
	if err := auth.ValidateCredentials(username, req.Password); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if v.UserID != 0 {
		// A link alone doesn't get past two-factor sign-in that was turned on since.
		if u, err := a.Store.User(r.Context(), v.UserID); err != nil {
			refuse(err)
			return
		} else if u.TwoFactor {
			writeError(w, http.StatusConflict, "Your account asks for a code from an authenticator app. Sign in, or ask an admin to turn that off.")
			return
		}
	}
	password, ok := a.hashPassword(w, r, req.Password)
	if !ok {
		return
	}
	u, err := a.Store.UseInvite(r.Context(), hash, username, password)
	if errors.Is(err, store.ErrConflict) {
		writeError(w, http.StatusConflict, "That name is taken. Choose another.")
		return
	}
	if err != nil {
		refuse(err)
		return
	}
	a.log.Info("a reader joined with an invite", "username", u.Username)
	a.issue(w, r, u, req.loginRequest, http.StatusOK)
}
