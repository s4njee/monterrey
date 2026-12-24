package httpapi

import (
	"net/http"
	"strings"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/store"
)

// Tokens for scripts (backlog B14.5): named, revoked like a device, and either read-only or
// allowed to make changes. They act as their owner, with what the owner may do, except for
// the account itself and other people's accounts.

const apiTokenPrefix = "cafe_"

// signInOnly are the routes that need somebody signed in, so that a token that gets out can't
// be turned into a longer-lasting way in.
var signInOnly = []string{
	"/api/auth/", "/api/me/password", "/api/me/sign-in", "/api/me/two-factor", "/api/me/identities",
	"/api/me/devices", "/api/me/opds-tokens", "/api/me/api-tokens", "/api/me/private",
	"/api/me/koreader", "/api/me/tracker", "/api/admin/mail",
	"/api/admin/users", "/api/admin/invites", "/api/admin/kavita",
}

// scopeRefusal says why a token of this scope can't make the request, or "".
func scopeRefusal(scope string, r *http.Request) string {
	switch scope {
	case "":
		return ""
	case store.ScopeRead, store.ScopeWrite:
		for _, p := range signInOnly {
			if strings.HasPrefix(r.URL.Path, p) {
				return "tokens for scripts can't manage accounts; sign in instead"
			}
		}
		if scope == store.ScopeRead && r.Method != http.MethodGet && r.Method != http.MethodHead {
			return "this token can only read"
		}
		return ""
	}
	return "This token can only read the OPDS catalog"
}

func (a *api) createAPIToken(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Name string `json:"name"`
		// Access is "read" or "write".
		Access string `json:"access"`
	}
	if !readJSON(w, r, &body) || !tokenName(w, &body.Name) {
		return
	}
	if body.Access != store.ScopeRead && body.Access != store.ScopeWrite {
		writeError(w, http.StatusBadRequest, "access must be read or write")
		return
	}
	secret, err := auth.NewSecret()
	if err != nil {
		a.internal(w, r, err)
		return
	}
	secret = apiTokenPrefix + secret
	device, err := a.Store.CreateAPIToken(r.Context(), currentUser(r).ID, auth.HashSecret(secret), body.Name, body.Access)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"token": secret, "device": device})
}
