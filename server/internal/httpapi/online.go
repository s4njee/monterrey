package httpapi

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"time"

	"monterrey/server/internal/notices"
	"monterrey/server/internal/sources"
	"monterrey/server/internal/store"
)

// Where the server goes online for an admin: sources of books' details (B10.10), and
// notices of new books (B10.14). Each is off until it's turned on.

type sourceInfo struct {
	sources.Source
	Enabled bool `json:"enabled"`
	HasKey  bool `json:"hasKey"`
}

func (a *api) sourceInfo(ctx context.Context, s sources.Source) (sourceInfo, string, error) {
	on, err := a.Store.Setting(ctx, "source."+s.Name)
	if err != nil {
		return sourceInfo{}, "", err
	}
	key, err := a.Store.Setting(ctx, "source."+s.Name+".key")
	return sourceInfo{Source: s, Enabled: on == "on", HasKey: key != ""}, key, err
}

func (a *api) adminSources(w http.ResponseWriter, r *http.Request) {
	out := []sourceInfo{}
	for _, s := range sources.All {
		info, _, err := a.sourceInfo(r.Context(), s)
		if err != nil {
			a.internal(w, r, err)
			return
		}
		out = append(out, info)
	}
	writeJSON(w, http.StatusOK, out)
}

func (a *api) adminSetSource(w http.ResponseWriter, r *http.Request) {
	s := sources.Find(r.PathValue("name"))
	if s == nil {
		writeError(w, http.StatusNotFound, "not found")
		return
	}
	var req struct {
		Enabled bool    `json:"enabled"`
		Key     *string `json:"key"` // omitted: keep the one there is
	}
	if !readJSON(w, r, &req) {
		return
	}
	info, _, err := a.sourceInfo(r.Context(), *s)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	set := map[string]string{"source." + s.Name: ""}
	if req.Key != nil {
		key := strings.TrimSpace(*req.Key)
		if len(key) > 200 {
			writeError(w, http.StatusBadRequest, "that key is too long")
			return
		}
		set["source."+s.Name+".key"], info.HasKey = key, key != ""
	}
	if req.Enabled {
		if s.NeedsKey && !info.HasKey {
			writeError(w, http.StatusBadRequest, s.Title+" needs your key first")
			return
		}
		set["source."+s.Name] = "on"
	}
	if err := a.Store.SetSettings(r.Context(), set); err != nil {
		a.internal(w, r, err)
		return
	}
	a.adminSources(w, r)
}

// openSource finds a source that's turned on. Nothing is sent to one that isn't.
func (a *api) openSource(w http.ResponseWriter, r *http.Request, name string) (*sources.Source, string, bool) {
	s := sources.Find(name)
	if s == nil {
		writeError(w, http.StatusNotFound, "not found")
		return nil, "", false
	}
	info, key, err := a.sourceInfo(r.Context(), *s)
	if err != nil {
		a.internal(w, r, err)
		return nil, "", false
	}
	if !info.Enabled {
		writeError(w, http.StatusForbidden, s.Title+" is turned off")
		return nil, "", false
	}
	return s, key, true
}

func (a *api) sourceFailed(w http.ResponseWriter, s *sources.Source, err error) {
	switch {
	case errors.Is(err, sources.ErrUnknown):
		writeError(w, http.StatusNotFound, s.Title+" has nothing by that id")
	case errors.Is(err, sources.ErrRefused):
		writeError(w, http.StatusBadGateway, s.Title+" refused the request; check your key")
	default:
		a.log.Warn("source not read", "source", s.Name, "err", err)
		writeError(w, http.StatusBadGateway, s.Title+" couldn't be read right now")
	}
}

func (a *api) adminSearchSource(w http.ResponseWriter, r *http.Request) {
	s, key, ok := a.openSource(w, r, r.PathValue("name"))
	if !ok {
		return
	}
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if q == "" || len(q) > 300 {
		writeError(w, http.StatusBadRequest, "type what to look for, in at most 300 characters")
		return
	}
	found, err := a.sources.Search(r.Context(), s, key, q)
	if err != nil {
		a.sourceFailed(w, s, err)
		return
	}
	writeJSON(w, http.StatusOK, found)
}

func (a *api) adminSourceMatch(w http.ResponseWriter, r *http.Request) {
	s, key, ok := a.openSource(w, r, r.PathValue("name"))
	if !ok {
		return
	}
	m, err := a.sources.Match(r.Context(), s, key, r.PathValue("id"))
	if err != nil {
		a.sourceFailed(w, s, err)
		return
	}
	writeJSON(w, http.StatusOK, m)
}

// sourceCover fetches a match's cover through the server, so the admin's browser never
// goes to the source.
func (a *api) sourceCover(w http.ResponseWriter, r *http.Request, name, id string) ([]byte, bool) {
	s, key, ok := a.openSource(w, r, name)
	if !ok {
		return nil, false
	}
	m, err := a.sources.Match(r.Context(), s, key, id)
	var data []byte
	if err == nil {
		data, err = a.sources.Cover(r.Context(), m)
	}
	if err != nil {
		a.sourceFailed(w, s, err)
		return nil, false
	}
	return data, true
}

func (a *api) adminSourceCover(w http.ResponseWriter, r *http.Request) {
	data, ok := a.sourceCover(w, r, r.PathValue("name"), r.PathValue("id"))
	if !ok {
		return
	}
	kind := http.DetectContentType(data)
	if kind != "image/jpeg" && kind != "image/png" && kind != "image/webp" && kind != "image/gif" {
		writeError(w, http.StatusBadGateway, "the source's cover isn't a picture")
		return
	}
	w.Header().Set("Content-Type", kind)
	w.Header().Set("Cache-Control", "private, max-age=3600")
	_, _ = w.Write(data)
}

// --- notices ------------------------------------------------------------------------------

func (a *api) noticeTarget(ctx context.Context) (t notices.Target, err error) {
	if t.Webhook, err = a.Store.Setting(ctx, "notices.webhook"); err == nil {
		t.Ntfy, err = a.Store.Setting(ctx, "notices.ntfy")
	}
	return t, err
}

// booksArrived is told by the scanner what a scan or an upload added.
func (a *api) booksArrived(added []store.AddedBook) {
	t, err := a.noticeTarget(a.Background)
	if err != nil || t == (notices.Target{}) {
		return
	}
	books := make([]notices.Book, len(added))
	for i, b := range added {
		books[i] = notices.Book{ID: b.ID, Title: b.Title, Series: b.Series, Library: b.Library}
	}
	a.notices.Add(a.Background, books)
}

func (a *api) adminNotices(w http.ResponseWriter, r *http.Request) {
	t, err := a.noticeTarget(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"webhook": t.Webhook, "ntfy": t.Ntfy})
}

func (a *api) adminSetNotices(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Webhook string `json:"webhook"`
		Ntfy    string `json:"ntfy"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	req.Webhook, req.Ntfy = strings.TrimSpace(req.Webhook), strings.TrimSpace(req.Ntfy)
	if req.Webhook != "" && !notices.ValidAddress(req.Webhook, false) || req.Ntfy != "" && !notices.ValidAddress(req.Ntfy, true) {
		writeError(w, http.StatusBadRequest, "give a full address, such as https://ntfy.sh/your-topic")
		return
	}
	if err := a.Store.SetSettings(r.Context(), map[string]string{"notices.webhook": req.Webhook, "notices.ntfy": req.Ntfy}); err != nil {
		a.internal(w, r, err)
		return
	}
	a.adminNotices(w, r)
}

func (a *api) adminTestNotices(w http.ResponseWriter, r *http.Request) {
	t, err := a.noticeTarget(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if t == (notices.Target{}) {
		writeError(w, http.StatusBadRequest, "save an address first")
		return
	}
	if err := a.notices.Send(r.Context(), t, []notices.Book{{Title: "This is a test: new books will be listed here", Library: "your library"}}); err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func newNotices(a *api, client *http.Client) *notices.Sender {
	return &notices.Sender{Target: a.noticeTarget, Client: client, Wait: 30 * time.Second,
		Failed: func(err error) { a.log.Warn("notice not sent", "err", err) }}
}
