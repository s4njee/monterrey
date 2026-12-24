package httpapi

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"regexp"
	"strings"
	"time"

	"monterrey/server/internal/store"
	"monterrey/server/internal/tracker"
)

// Finished volumes sent to a reader's list on AniList (backlog B12.8). It's off until the
// admin gives a client they registered there, a reader connects their account, and chooses
// a series.

var clientID = regexp.MustCompile(`^[0-9]{1,12}$`)

func (a *api) trackerClient(ctx context.Context) (string, error) {
	return a.Store.Setting(ctx, "tracker.anilist")
}

type trackerSettings struct {
	ClientID string `json:"clientId"` // "" when tracking is off
	// Redirect is what the client's redirect URL must be.
	Redirect string `json:"redirect"`
}

func (a *api) adminTracker(w http.ResponseWriter, r *http.Request) {
	id, err := a.trackerClient(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, trackerSettings{ClientID: id, Redirect: tracker.PinPage})
}

func (a *api) adminSetTracker(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ClientID string `json:"clientId"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	id := strings.TrimSpace(req.ClientID)
	if id != "" && !clientID.MatchString(id) {
		writeError(w, http.StatusBadRequest, "the client's ID is a number")
		return
	}
	if err := a.Store.SetSettings(r.Context(), map[string]string{"tracker.anilist": id}); err != nil {
		a.internal(w, r, err)
		return
	}
	a.adminTracker(w, r)
}

type trackerStatus struct {
	// ConnectPage is where a reader gets a token; "" when the admin hasn't set tracking up.
	ConnectPage string `json:"connectPage"`
	Name        string `json:"name"` // the reader's at AniList, "" when not connected
	ExpiresAt   int64  `json:"expiresAt"`
	// Refused is set once AniList stops taking the token. Nothing is sent until they connect again.
	Refused bool                  `json:"refused"`
	Series  []store.TrackedSeries `json:"series"`
}

func (a *api) myTracker(w http.ResponseWriter, r *http.Request) {
	id, err := a.trackerClient(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	out := trackerStatus{Series: []store.TrackedSeries{}}
	if id != "" {
		out.ConnectPage = tracker.ConnectPage(id)
	}
	t, err := a.Store.Tracker(r.Context(), currentUser(r).ID)
	if err == nil {
		out.Name, out.ExpiresAt, out.Refused = t.Name, t.ExpiresAt, t.Refused
		out.Series, err = a.Store.Tracked(r.Context(), currentUser(r).ID)
	}
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

// trackerOn says whether the admin turned tracking on, after answering when not.
func (a *api) trackerOn(w http.ResponseWriter, r *http.Request) bool {
	id, err := a.trackerClient(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return false
	}
	if id == "" {
		writeError(w, http.StatusConflict, "an admin has to set up AniList first")
	}
	return id != ""
}

func (a *api) connectTracker(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Token string `json:"token"`
	}
	if !a.trackerOn(w, r) || !readJSON(w, r, &req) {
		return
	}
	token := strings.Join(strings.Fields(req.Token), "") // copied text may be wrapped
	if token == "" || len(token) > 4096 || strings.ContainsFunc(token, func(c rune) bool { return c < '!' || c > '~' }) {
		writeError(w, http.StatusBadRequest, "paste the whole token from AniList")
		return
	}
	name, err := a.tracking.client.Who(r.Context(), token)
	if err != nil {
		a.trackerError(w, r, err)
		return
	}
	err = a.Store.SetTracker(r.Context(), currentUser(r).ID, store.Tracker{Token: token, Name: name, ExpiresAt: tracker.Expires(token)})
	if err != nil {
		a.internal(w, r, err)
		return
	}
	a.myTracker(w, r)
}

func (a *api) disconnectTracker(w http.ResponseWriter, r *http.Request) {
	if err := a.Store.RemoveTracker(r.Context(), currentUser(r).ID); err != nil {
		a.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// trackerToken is the reader's token, or "" after answering why there is none to use.
func (a *api) trackerToken(w http.ResponseWriter, r *http.Request) string {
	if !a.trackerOn(w, r) {
		return ""
	}
	t, err := a.Store.Tracker(r.Context(), currentUser(r).ID)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		a.internal(w, r, err)
		return ""
	}
	if err != nil || t.Refused {
		writeError(w, http.StatusConflict, "connect to AniList under Account first")
		return ""
	}
	return t.Token
}

func (a *api) searchTracker(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if q == "" || len(q) > 300 {
		writeError(w, http.StatusBadRequest, "give a name to look for")
		return
	}
	token := a.trackerToken(w, r)
	if token == "" {
		return
	}
	found, err := a.tracking.client.Search(r.Context(), token, q)
	if err != nil {
		a.trackerFailed(w, r, token, err)
		return
	}
	writeJSON(w, http.StatusOK, found)
}

func (a *api) trackSeries(w http.ResponseWriter, r *http.Request) {
	var req struct {
		MediaID int `json:"mediaId"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if req.MediaID <= 0 {
		writeError(w, http.StatusBadRequest, "choose what it is on AniList")
		return
	}
	s, _, ok := a.loadSeries(w, r)
	if !ok {
		return
	}
	token := a.trackerToken(w, r)
	if token == "" {
		return
	}
	m, err := a.tracking.client.Find(r.Context(), token, req.MediaID)
	if err != nil {
		a.trackerFailed(w, r, token, err)
		return
	}
	if err := a.Store.Track(r.Context(), store.TrackedSeries{UserID: currentUser(r).ID, SeriesID: s.ID, MediaID: m.ID, Title: m.Title, Page: m.Page}); err != nil {
		a.internal(w, r, err)
		return
	}
	a.tracking.soon()
	a.myTracker(w, r)
}

func (a *api) untrackSeries(w http.ResponseWriter, r *http.Request) {
	if err := a.Store.Untrack(r.Context(), currentUser(r).ID, r.PathValue("id")); err != nil {
		a.internal(w, r, err)
		return
	}
	a.myTracker(w, r)
}

// trackerFailed answers for a request with a token kept here, which may have run out.
func (a *api) trackerFailed(w http.ResponseWriter, r *http.Request, token string, err error) {
	if errors.Is(err, tracker.ErrRefused) {
		if err := a.Store.TrackerRefused(r.Context(), currentUser(r).ID, token); err != nil {
			a.internal(w, r, err)
			return
		}
	}
	a.trackerError(w, r, err)
}

func (a *api) trackerError(w http.ResponseWriter, r *http.Request, err error) {
	var busy tracker.Busy
	switch {
	case errors.Is(err, tracker.ErrRefused):
		writeError(w, http.StatusBadRequest, "AniList didn't accept the token. Get a new one there and paste all of it.")
	case errors.Is(err, tracker.ErrUnknown):
		writeError(w, http.StatusNotFound, "AniList doesn't have that manga any more")
	case errors.As(err, &busy):
		writeError(w, http.StatusBadGateway, "AniList is busy. Try again in a minute.")
	default:
		a.log.WarnContext(r.Context(), "AniList could not be asked", "err", err)
		writeError(w, http.StatusBadGateway, "AniList could not be reached. Try again later.")
	}
}

// tracking sends what's due to AniList, for everyone, a little at a time: it takes 30
// requests a minute from one address.
type tracking struct {
	store  *store.Store
	client *tracker.Client
	log    *slog.Logger
	wake   chan struct{}
	// pace is the time between two series, each of which takes two requests.
	pace time.Duration
}

func newTracking(s *store.Store, client *http.Client, log *slog.Logger) *tracking {
	return &tracking{store: s, client: tracker.New(client), log: log, wake: make(chan struct{}, 1), pace: 6 * time.Second}
}

// soon has what's due sent now rather than at the next look.
func (t *tracking) soon() {
	select {
	case t.wake <- struct{}{}:
	default:
	}
}

func (t *tracking) run(ctx context.Context) {
	const look = 30 * time.Second
	for wait := look; ; {
		select {
		case <-ctx.Done():
			return
		case <-t.wake:
			if wait > look {
				continue // AniList asked to be left alone
			}
		case <-time.After(wait):
		}
		wait = max(look, t.send(ctx))
	}
}

// send sends everything due, and says how long AniList asked to be left alone, if it did.
func (t *tracking) send(ctx context.Context) time.Duration {
	if id, err := t.store.Setting(ctx, "tracker.anilist"); err != nil || id == "" {
		return 0
	}
	due, err := t.store.TrackedDue(ctx)
	if err != nil {
		t.log.Warn("AniList: what to send could not be read", "err", err)
		return 0
	}
	refused := map[int64]bool{}
	asked := false
	for _, s := range due {
		if refused[s.UserID] {
			continue
		}
		if asked {
			select {
			case <-ctx.Done():
				return 0
			case <-time.After(t.pace):
			}
		}
		asked = true
		err := t.sendOne(ctx, &s)
		var busy tracker.Busy
		switch {
		case err == nil:
			err = t.store.TrackedSent(ctx, s)
		case ctx.Err() != nil:
			return 0
		case errors.As(err, &busy):
			return busy.Wait
		case errors.Is(err, store.ErrNotFound): // disconnected meanwhile
			err = nil
		case errors.Is(err, tracker.ErrRefused):
			refused[s.UserID], err = true, nil
		case errors.Is(err, tracker.ErrUnknown):
			err = t.store.TrackedFailed(ctx, s, "AniList doesn't have this manga any more.", 0)
		default:
			t.log.Warn("AniList: not sent, trying again in an hour", "series", s.SeriesID, "err", err)
			err = t.store.TrackedFailed(ctx, s, "AniList could not be updated. Cafe tries again within the hour.", 3600)
		}
		if err != nil {
			t.log.Warn("AniList: what was sent could not be saved", "err", err)
		}
	}
	return 0
}

func (t *tracking) sendOne(ctx context.Context, s *store.TrackedSeries) error {
	who, err := t.store.Tracker(ctx, s.UserID)
	if err != nil {
		return err
	}
	s.Volumes, s.Chapters, err = t.store.FinishedIn(ctx, s.UserID, s.SeriesID)
	if err != nil || s.Volumes == 0 && s.Chapters == 0 {
		return err
	}
	err = t.client.Update(ctx, who.Token, s.MediaID, tracker.Progress{Volumes: s.Volumes, Chapters: s.Chapters})
	if errors.Is(err, tracker.ErrRefused) {
		if err := t.store.TrackerRefused(ctx, s.UserID, who.Token); err != nil {
			return err
		}
	}
	return err
}
