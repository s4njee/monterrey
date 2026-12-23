package httpapi

import (
	"context"
	"crypto/md5"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"mime"
	"net/http"
	"net/url"
	"path"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"unicode"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/convert"
	"monterrey/server/internal/koreader"
	"monterrey/server/internal/store"
)

// KOReader's progress sync (backlog B12.2). E-readers use Cafe as their "custom sync server"
// under /kosync, in the protocol of github.com/koreader/koreader-sync-server. A place they
// send never changes the reader's own in Cafe: a book's page offers it instead.

// koreaderError answers as KOReader's own server does; it shows the message.
func koreaderError(w http.ResponseWriter, status, code int, msg string) {
	writeJSON(w, status, map[string]any{"code": code, "message": msg})
}

// requireKoreader signs in with the headers KOReader sends: the username, and the MD5 of
// the password made for it.
func (a *api) requireKoreader(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		name, key := r.Header.Get("X-Auth-User"), strings.ToLower(r.Header.Get("X-Auth-Key"))
		if auth.ValidateUsername(name) != nil || len(key) != 2*md5.Size {
			koreaderError(w, http.StatusUnauthorized, 2001, "Unauthorized")
			return
		}
		u, err := a.Store.KoreaderUser(r.Context(), name, auth.HashSecret(key))
		if errors.Is(err, store.ErrNotFound) {
			koreaderError(w, http.StatusUnauthorized, 2001, "Unauthorized")
			return
		}
		if err != nil {
			a.internal(w, r, err)
			return
		}
		next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), userKey, u)))
	})
}

func (a *api) koreaderAuth(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"authorized": "OK"})
}

func (a *api) koreaderRegister(w http.ResponseWriter, _ *http.Request) {
	koreaderError(w, http.StatusPaymentRequired, 2005, "Make a KOReader password in Cafe, under Account, and log in with it.")
}

func (a *api) koreaderHealth(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"state": "OK"})
}

var koreaderDocument = regexp.MustCompile(`^[a-zA-Z0-9_.-]{1,128}$`)

func shortText(s string, limit int) bool {
	return len(s) <= limit && strings.IndexFunc(s, unicode.IsControl) < 0
}

func (a *api) koreaderPutPlace(w http.ResponseWriter, r *http.Request) {
	// Not readJSON: newer versions of KOReader may send more.
	var req struct {
		Document   string          `json:"document"`
		Progress   json.RawMessage `json:"progress"` // a page may be a number
		Percentage float64         `json:"percentage"`
		Device     string          `json:"device"`
		DeviceID   string          `json:"device_id"`
	}
	err := json.NewDecoder(io.LimitReader(r.Body, 64<<10)).Decode(&req)
	var progress string
	if err == nil && json.Unmarshal(req.Progress, &progress) != nil {
		var page float64
		if err = json.Unmarshal(req.Progress, &page); err == nil {
			progress = strconv.FormatFloat(page, 'f', -1, 64)
		}
	}
	if err != nil || !koreaderDocument.MatchString(req.Document) || progress == "" || !shortText(progress, 4096) ||
		req.Percentage < 0 || req.Percentage > 1 || !shortText(req.Device, 200) || !shortText(req.DeviceID, 200) {
		koreaderError(w, http.StatusForbidden, 2003, "Invalid request")
		return
	}
	at, err := a.Store.PutKoreaderPlace(r.Context(), currentUser(r).ID, store.KoreaderPlace{
		Document: req.Document, Progress: progress, Percentage: req.Percentage, Device: req.Device, DeviceID: req.DeviceID,
	})
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"document": req.Document, "timestamp": at})
}

func (a *api) koreaderGetPlace(w http.ResponseWriter, r *http.Request) {
	p, err := a.Store.KoreaderPlace(r.Context(), currentUser(r).ID, r.PathValue("document"))
	if errors.Is(err, store.ErrNotFound) {
		writeJSON(w, http.StatusOK, map[string]any{})
		return
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"document": p.Document, "progress": p.Progress, "percentage": p.Percentage,
		"device": p.Device, "device_id": p.DeviceID, "timestamp": p.UpdatedAt,
	})
}

// --- in Cafe -----------------------------------------------------------------------------

type koreaderStatus struct {
	Username string             `json:"username"`
	Key      *store.KoreaderKey `json:"key"` // null while KOReader can't sign in
	// Password is given once, when it's made.
	Password string `json:"password,omitempty"`
}

func (a *api) koreaderAccount(w http.ResponseWriter, r *http.Request) {
	a.writeKoreaderAccount(w, r, "")
}

func (a *api) writeKoreaderAccount(w http.ResponseWriter, r *http.Request, password string) {
	u := currentUser(r)
	key, err := a.Store.KoreaderKey(r.Context(), u.ID)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, koreaderStatus{Username: u.Username, Key: key, Password: password})
}

// createKoreaderKey makes a password to type on an e-reader, so it's short and has no letters
// that look alike. It's random: 16 of 32 is 80 bits, too many to guess from its MD5.
func (a *api) createKoreaderKey(w http.ResponseWriter, r *http.Request) {
	const letters = "abcdefghijkmnpqrstuvwxyz23456789"
	secret := make([]byte, 16)
	if _, err := rand.Read(secret); err != nil {
		a.internal(w, r, err)
		return
	}
	for i, b := range secret {
		secret[i] = letters[int(b)%len(letters)]
	}
	sum := md5.Sum(secret)
	if err := a.Store.SetKoreaderKey(r.Context(), currentUser(r).ID, auth.HashSecret(hex.EncodeToString(sum[:]))); err != nil {
		a.internal(w, r, err)
		return
	}
	a.writeKoreaderAccount(w, r, string(secret))
}

func (a *api) removeKoreaderKey(w http.ResponseWriter, r *http.Request) {
	if err := a.Store.RemoveKoreaderKey(r.Context(), currentUser(r).ID); err != nil {
		a.internal(w, r, err)
		return
	}
	a.writeKoreaderAccount(w, r, "")
}

type koreaderPlace struct {
	Device     string         `json:"device"`
	UpdatedAt  int64          `json:"updatedAt"` // Unix milliseconds
	Percentage float64        `json:"percentage"`
	Locator    map[string]any `json:"locator"`
}

// bookKoreader is where KOReader was in this very file, as a place Cafe can open.
func (a *api) bookKoreader(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	found, file, err := a.koreaderPlaceOf(r, b)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	out := map[string]any{"place": nil}
	if found != nil {
		if locator := koreaderLocator(b, file, found); locator != nil {
			out["place"] = koreaderPlace{Device: found.Device, UpdatedAt: found.UpdatedAt * 1000, Percentage: found.Percentage, Locator: locator}
		}
	}
	writeJSON(w, http.StatusOK, out)
}

// koreaderPlaceOf looks for a place in the file the server sends, and in the original of a
// converted book. An issue of an archive of several has no file of its own.
func (a *api) koreaderPlaceOf(r *http.Request, b *store.BookWithState) (*store.KoreaderPlace, string, error) {
	if b.Part != "" || b.Format == "images" {
		return nil, "", nil
	}
	var newest *store.KoreaderPlace
	file, _, err := a.bookPath(r, b)
	if err != nil {
		return nil, "", nil // not readable now, so nothing can be matched
	}
	files := []string{file}
	if convert.GroupOf(b.RelPath) != "" {
		if root, ok := a.Scanner.Root(b.LibraryID); ok {
			files = append(files, filepath.Join(root.Path, filepath.FromSlash(b.RelPath)))
		}
	}
	for _, f := range files {
		digest, err := koreader.Digest(f)
		if err != nil {
			continue
		}
		p, err := a.Store.KoreaderPlace(r.Context(), currentUser(r).ID, digest)
		if errors.Is(err, store.ErrNotFound) {
			continue
		}
		if err != nil {
			return nil, "", err
		}
		if newest == nil || p.UpdatedAt > newest.UpdatedAt {
			newest = p
			if f != file {
				newest.Progress = "" // a place in another file: only how far is known
			}
		}
	}
	return newest, file, nil
}

func koreaderLocator(b *store.BookWithState, file string, p *store.KoreaderPlace) map[string]any {
	locator := func(href, kind string, position int, progression, total float64) map[string]any {
		return map[string]any{"href": href, "type": kind, "locations": map[string]any{
			"position": position, "progression": progression, "totalProgression": min(max(total, 0), 1)}}
	}
	if b.PageCount < 1 {
		return nil
	}
	if b.Format != "epub" {
		page, err := strconv.Atoi(p.Progress)
		if err != nil {
			page = int(math.Round(p.Percentage * float64(b.PageCount)))
		}
		page = min(max(page, 1), b.PageCount)
		total := float64(page) / float64(b.PageCount)
		if b.Format == "pdf" {
			l := locator("publication.pdf", "application/pdf", page, 0, total)
			l["locations"].(map[string]any)["fragments"] = []string{"page=" + strconv.Itoa(page)}
			return l
		}
		if page > len(b.Pages) {
			return nil
		}
		name := b.Pages[page-1].Name
		kind := mime.TypeByExtension(strings.ToLower(path.Ext(name)))
		if !strings.HasPrefix(kind, "image/") {
			kind = "image/png"
		}
		return locator(name, kind, page, 0, total)
	}
	if len(b.Spine) == 0 {
		return nil
	}
	index, progression := -1, 0.0
	if pointer, ok := koreader.ParsePointer(p.Progress); ok {
		if href, at, err := koreader.Place(file, pointer); err == nil {
			for i, s := range b.Spine {
				if name, err := url.PathUnescape(stripFragment(s.Href)); err == nil && name == href {
					index, progression = i, at
					break
				}
			}
		}
	}
	start := 0
	if index < 0 { // only how far through the book is known
		left := p.Percentage * float64(b.PageCount)
		for i, s := range b.Spine {
			index = i
			if left < float64(s.Positions) || i == len(b.Spine)-1 {
				progression = min(left/float64(max(s.Positions, 1)), 1)
				break
			}
			left -= float64(s.Positions)
		}
	}
	for _, s := range b.Spine[:index] {
		start += s.Positions
	}
	n := b.Spine[index].Positions
	return locator(b.Spine[index].Href, "application/xhtml+xml", start+1+min(int(progression*float64(n)), max(n-1, 0)), progression,
		(float64(start)+progression*float64(n))/float64(b.PageCount))
}
