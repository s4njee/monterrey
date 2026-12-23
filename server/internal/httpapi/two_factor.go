package httpapi

import (
	"encoding/base64"
	"errors"
	"net/http"
	"strconv"
	"time"

	"rsc.io/qr"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/store"
)

// Codes from an authenticator app after the password (backlog B14.3). A sign-in without
// one that's needed is answered 428, so clients know to ask for it and try again.

const codeNeeded = "Enter the code from your authenticator app, or a recovery code."

// checkCode reports whether a user who proved their password may go on, or answers why
// not: their account asks for a code, and it's missing, wrong or used already.
func (a *api) checkCode(w http.ResponseWriter, r *http.Request, u *store.User, code string) bool {
	if !u.TwoFactor {
		return true
	}
	if code = auth.CleanCode(code); code == "" {
		writeError(w, http.StatusPreconditionRequired, codeNeeded)
		return false
	}
	account := strconv.FormatInt(u.ID, 10)
	if ok, wait := a.codes.Take(account); !ok {
		tooManyAttempts(w, wait)
		return false
	}
	secret, _, err := a.Store.SecondFactor(r.Context(), u.ID)
	if err != nil {
		a.internal(w, r, err)
		return false
	}
	step, ok := auth.CheckTOTP(secret, code, time.Now())
	if ok {
		ok, err = a.Store.SpendStep(r.Context(), u.ID, step)
	} else if len(code) <= maxUsername {
		if ok, err = a.Store.SpendRecoveryCode(r.Context(), u.ID, auth.HashSecret(code)); ok {
			a.log.Info("a recovery code was used", "username", u.Username)
		}
	}
	if err != nil {
		a.internal(w, r, err)
		return false
	}
	if !ok {
		writeError(w, http.StatusForbidden, "That code isn't right, or was used already. Try the next one.")
		return false
	}
	a.codes.Reset(account)
	return true
}

// confirmUser has the signed-in user prove again who they are, before something that could
// lock them out or let someone else in. ok is false when the response has been written.
func (a *api) confirmUser(w http.ResponseWriter, r *http.Request, password, code string) (u *store.User, ok bool) {
	u = currentUser(r)
	if u.PasswordHash != "" {
		right, answered := a.checkPassword(w, r, u.Username, password, u)
		if answered {
			return u, false
		}
		if !right { // 403, not 401: the session is fine
			writeError(w, http.StatusForbidden, "That password isn't right.")
			return u, false
		}
	}
	return u, a.checkCode(w, r, u, code)
}

// signInOptions tells a user how they can sign in.
func (a *api) signInOptions(w http.ResponseWriter, r *http.Request) {
	u := currentUser(r)
	_, left, err := a.Store.SecondFactor(r.Context(), u.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	identities, err := a.Store.Identities(r.Context(), u.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"password": u.PasswordHash != "", "twoFactor": u.TwoFactor, "recoveryCodes": left,
		"singleSignOn": a.SingleSignOn.name(), "identities": identities,
	})
}

type twoFactorRequest struct {
	Password string `json:"password"`
	Secret   string `json:"secret"`
	Code     string `json:"code"`
}

// setUpTwoFactor gives a new secret for an authenticator app and, asked again with that
// secret and a code from the app, turns it on and gives the recovery codes.
func (a *api) setUpTwoFactor(w http.ResponseWriter, r *http.Request) {
	var req twoFactorRequest
	if !readJSON(w, r, &req) {
		return
	}
	u := currentUser(r)
	if u.TwoFactor {
		writeError(w, http.StatusConflict, "Two-factor sign-in is on already.")
		return
	}
	if u.PasswordHash == "" {
		writeError(w, http.StatusConflict, "Your account has no password. Set up two-factor sign-in where you sign in.")
		return
	}
	if _, ok := a.confirmUser(w, r, req.Password, ""); !ok {
		return
	}
	if req.Secret == "" {
		secret := auth.NewTOTPSecret()
		uri := auth.TOTPURI("Cafe", u.Username, secret)
		code, err := qr.Encode(uri, qr.M)
		if err != nil {
			a.internal(w, r, err)
			return
		}
		code.Scale = 6
		writeJSON(w, http.StatusOK, map[string]any{"secret": secret, "uri": uri,
			"qr": "data:image/png;base64," + base64.StdEncoding.EncodeToString(code.PNG())})
		return
	}
	step, ok := auth.CheckTOTP(req.Secret, auth.CleanCode(req.Code), time.Now())
	if !ok || !auth.ValidTOTPSecret(req.Secret) {
		writeError(w, http.StatusBadRequest, "That code isn't right. Check that the time is right on your phone and on the server.")
		return
	}
	codes, digests := recoveryCodes()
	if err := a.Store.SetSecondFactor(r.Context(), u.ID, req.Secret, step, digests); err != nil {
		a.internal(w, r, err)
		return
	}
	a.log.Info("two-factor sign-in turned on", "username", u.Username)
	writeJSON(w, http.StatusOK, map[string]any{"recoveryCodes": codes})
}

func recoveryCodes() (codes, digests []string) {
	codes = auth.NewRecoveryCodes()
	for _, c := range codes {
		digests = append(digests, auth.HashSecret(auth.CleanCode(c)))
	}
	return codes, digests
}

// newRecoveryCodes replaces the user's recovery codes.
func (a *api) newRecoveryCodes(w http.ResponseWriter, r *http.Request) {
	var req twoFactorRequest
	if !readJSON(w, r, &req) {
		return
	}
	if !currentUser(r).TwoFactor {
		writeError(w, http.StatusConflict, "Two-factor sign-in is off.")
		return
	}
	u, ok := a.confirmUser(w, r, req.Password, req.Code)
	if !ok {
		return
	}
	codes, digests := recoveryCodes()
	if err := a.Store.SetRecoveryCodes(r.Context(), u.ID, digests); err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"recoveryCodes": codes})
}

func (a *api) turnOffTwoFactor(w http.ResponseWriter, r *http.Request) {
	var req twoFactorRequest
	if !readJSON(w, r, &req) {
		return
	}
	u, ok := a.confirmUser(w, r, req.Password, req.Code)
	if !ok {
		return
	}
	if err := a.Store.SetSecondFactor(r.Context(), u.ID, "", 0, nil); err != nil {
		a.internal(w, r, err)
		return
	}
	a.log.Info("two-factor sign-in turned off", "username", u.Username)
	w.WriteHeader(http.StatusNoContent)
}

// removeIdentity stops an account at the provider signing in as the user, unless they
// would have no way left to sign in.
func (a *api) removeIdentity(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	u := currentUser(r)
	if u.PasswordHash == "" {
		writeError(w, http.StatusConflict, "This is how you sign in. Ask an admin to set a password for you first.")
		return
	}
	if err := a.Store.RemoveIdentity(r.Context(), u.ID, id); errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not found")
	} else if err != nil {
		a.internal(w, r, err)
	} else {
		w.WriteHeader(http.StatusNoContent)
	}
}
