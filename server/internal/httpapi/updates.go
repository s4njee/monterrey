package httpapi

import (
	"context"
	"fmt"
	"net/http"
	"strings"

	"monterrey/server/internal/release"
)

// Newer releases of the server (B1.8), and clients too old for this one (B1.9).

type updateStatus struct {
	// Check is whether the server asks once a day; Fixed when MONTERREY_UPDATE_CHECK=false
	// decided that.
	Check bool `json:"check"`
	Fixed bool `json:"fixed,omitempty"`
	// Newer is a release newer than this server.
	Newer *release.Release `json:"newer"`
}

func (a *api) updateStatus(ctx context.Context) (*updateStatus, error) {
	if a.Updates == nil {
		return nil, nil
	}
	on, err := a.Updates.On(ctx)
	if err != nil {
		return nil, err
	}
	out := &updateStatus{Check: on, Fixed: a.Updates.Off}
	found, err := a.Updates.Latest(ctx)
	if err != nil {
		return nil, err
	}
	if on && found != nil && release.Newer(found.Version, Version) {
		out.Newer = found
	}
	return out, nil
}

// adminSetUpdates turns the daily check for a newer release on or off.
func (a *api) adminSetUpdates(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Check bool `json:"check"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if a.Updates == nil || a.Updates.Off {
		writeError(w, http.StatusConflict, "MONTERREY_UPDATE_CHECK turned this off for the server")
		return
	}
	if err := a.Updates.Set(r.Context(), req.Check); err != nil {
		a.internal(w, r, err)
		return
	}
	st, err := a.updateStatus(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, st)
}

// clientHeader carries a client's name and version: "app/1.2.3" or "desktop/1.2.3".
const clientHeader = "X-Monterrey-Client"

// OldestApp and OldestDesktop are the oldest versions that work with this server. Raise one
// when a change here breaks what older ones do, and put it under "Breaking changes" in the
// release's notes.
var (
	OldestApp     = "1.0.0"
	OldestDesktop = "1.0.0"
)

// refuseOldClients answers 426 to a client that says it's too old. Clients from before the
// header, browsers and scripts say nothing and are let through, and so is /api/info, which
// says what this server is.
func refuseOldClients(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		name, version, _ := strings.Cut(r.Header.Get(clientHeader), "/")
		what, oldest := "", ""
		switch name {
		case "app":
			what, oldest = "app", OldestApp
		case "desktop":
			what, oldest = "desktop app", OldestDesktop
		}
		if what == "" || r.URL.Path == "/api/info" || !strings.HasPrefix(r.URL.Path, "/api/") || !release.TooOld(version, oldest) {
			next.ServeHTTP(w, r)
			return
		}
		writeJSON(w, http.StatusUpgradeRequired, map[string]string{
			"error":  fmt.Sprintf("This server needs version %s of the %s or later. Please update it.", oldest, what),
			"oldest": oldest,
		})
	})
}
