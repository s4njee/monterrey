package httpapi

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"mime"
	"net/http"
	"path"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/kavita"
	"monterrey/server/internal/library"
	"monterrey/server/internal/rwpm"
	"monterrey/server/internal/store"
)

// Moving from Kavita (backlog B11.7). An admin sends a copy of Kavita's database in
// parts, like a book; it is matched to the files here and shown first, and written only
// when they say so.

// inviteLasts is how long a link to choose a password works.
const inviteLasts = 14 * 24 * time.Hour

// moveReader is what to do with one of Kavita's readers.
type moveReader struct {
	User   int64  `json:"user,omitempty"`   // someone who is here already
	Create string `json:"create,omitempty"` // a new reader's name
	Skip   bool   `json:"skip,omitempty"`
}

type movedReader struct {
	ID    int        `json:"id"` // Kavita's
	Name  string     `json:"name"`
	Admin bool       `json:"admin"`
	To    moveReader `json:"to"`
	// Adds is what is new here. NotHere counts the places in books that aren't.
	Adds    store.ImportCounts `json:"adds"`
	NotHere int                `json:"notHere"`
	// Notice is something to know about them; Problem is why they can't be moved.
	Notice  string `json:"notice,omitempty"`
	Problem string `json:"problem,omitempty"`
	// Invite is the path of the link where a new reader chooses a password.
	Invite string `json:"invite,omitempty"`

	user int64 // who they became
}

func (a *api) adminKavita(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Upload  string                `json:"upload"`
		Readers map[string]moveReader `json:"readers"` // by Kavita's id; the rest are suggested
		Write   bool                  `json:"write"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	user := currentUser(r).ID
	file, release, err := a.Scanner.DatabaseUpload(user, req.Upload)
	if a.uploadErrors(w, r, err) {
		return
	}
	defer release()
	ctx := r.Context()
	data, err := kavita.Read(ctx, file)
	if errors.Is(err, kavita.ErrNotKavita) {
		writeError(w, http.StatusUnprocessableEntity, err.Error())
		return
	} else if err != nil {
		a.internal(w, r, err)
		return
	}
	m, err := a.newMove(ctx, data)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	readers, err := m.readers(ctx, req.Readers)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	for _, out := range readers {
		if out.Problem != "" && req.Write && !out.To.Skip {
			writeError(w, http.StatusBadRequest, out.Name+": "+out.Problem)
			return
		}
	}
	for i, out := range readers {
		if out.To.Skip || out.Problem != "" {
			continue
		}
		if err := m.move(ctx, data.Readers[i], out, req.Write); err != nil {
			a.internal(w, r, err)
			return
		}
		if req.Write {
			// One at a time: if a later one fails, trying again finds this one.
			if err := m.rememberMoved(ctx, out.Name, out.user); err != nil {
				a.internal(w, r, err)
				return
			}
		}
	}
	if req.Write {
		a.log.Info("moved from Kavita", "readers", len(readers), "files", m.files, "matched", m.files-len(m.missing))
		// The database holds everyone's email and password digests, so it isn't kept.
		release()
		if err := a.Scanner.CancelUpload(user, req.Upload); err != nil {
			a.log.Warn("Kavita's database not removed", "err", err)
		}
	}
	const most = 500
	writeJSON(w, http.StatusOK, map[string]any{"readers": readers, "files": m.files, "matched": m.files - len(m.missing),
		"missing": m.missing[:min(len(m.missing), most)], "written": req.Write})
}

type move struct {
	*api
	data    *kavita.Data
	matches map[string][]kavita.Book
	missing []string
	files   int
	parts   map[int][]kavita.Part // by chapter
	// libraries are where each of Kavita's libraries' files are here.
	libraries map[int][]int64
}

func (a *api) newMove(ctx context.Context, data *kavita.Data) (*move, error) {
	refs, err := a.Store.FileRefs(ctx)
	if err != nil {
		return nil, err
	}
	books := make([]kavita.Book, 0, len(refs))
	for _, f := range refs {
		root, ok := a.Scanner.Root(f.LibraryID)
		if !ok {
			continue
		}
		books = append(books, kavita.Book{ID: f.ID, Path: path.Join(filepath.ToSlash(root.Path), f.RelPath), Library: f.LibraryID, Bytes: f.Size, Pages: f.Pages, Format: f.Format})
	}
	m := &move{api: a, data: data, parts: map[int][]kavita.Part{}, libraries: map[int][]int64{}}
	m.matches, m.missing = data.Match(books)
	m.files = len(m.matches) + len(m.missing)
	for _, c := range data.Chapters {
		m.parts[c.ID] = c.Parts(m.matches)
		for _, p := range m.parts[c.ID] {
			if !slices.Contains(m.libraries[c.Library], p.Library) {
				m.libraries[c.Library] = append(m.libraries[c.Library], p.Library)
			}
		}
	}
	return m, nil
}

// movedKey is the setting that keeps who Kavita's readers became, by their names there in
// lower case. A name can change on the way ("ben quill" is benquill here), and moving
// again must find the same people.
const movedKey = "kavita.readers"

// movedTo is one of them. The time tells a deleted reader from a later one with their id.
type movedTo struct {
	User    int64 `json:"user"`
	Created int64 `json:"created"`
}

func (m *move) moved(ctx context.Context) (map[string]movedTo, error) {
	before := map[string]movedTo{}
	saved, err := m.Store.Setting(ctx, movedKey)
	if err != nil || saved == "" {
		return before, err
	}
	return before, json.Unmarshal([]byte(saved), &before)
}

func (m *move) rememberMoved(ctx context.Context, name string, id int64) error {
	before, err := m.moved(ctx)
	if err != nil {
		return err
	}
	users, err := m.Store.Users(ctx)
	if err != nil {
		return err
	}
	for _, u := range users {
		if u.ID == id {
			before[strings.ToLower(name)] = movedTo{u.ID, u.CreatedAt}
		}
	}
	data, err := json.Marshal(before)
	if err != nil {
		return err
	}
	return m.Store.SetSettings(ctx, map[string]string{movedKey: string(data)})
}

// readers says where each of Kavita's readers goes: where the admin chose, else where they
// went before, else to the reader here of the same name, else to a new one.
func (m *move) readers(ctx context.Context, chosen map[string]moveReader) ([]*movedReader, error) {
	users, err := m.Store.Users(ctx)
	if err != nil {
		return nil, err
	}
	before, err := m.moved(ctx)
	if err != nil {
		return nil, err
	}
	here := func(id int64) bool {
		return slices.ContainsFunc(users, func(u store.User) bool { return u.ID == id })
	}
	went := map[string]int64{} // theirs already, whoever else has the name now
	theirs := map[int64]bool{}
	for _, k := range m.data.Readers {
		b := before[strings.ToLower(k.Name)]
		if slices.ContainsFunc(users, func(u store.User) bool { return u.ID == b.User && u.CreatedAt == b.Created }) {
			went[k.Name], theirs[b.User] = b.User, true
		}
	}
	out := []*movedReader{}
	taken := []string{}
	used := map[int64]string{}
	for _, k := range m.data.Readers {
		to, ok := chosen[strconv.Itoa(k.ID)]
		if !ok {
			to.User = went[k.Name]
			for _, u := range users {
				if to.User == 0 && !theirs[u.ID] && strings.EqualFold(u.Username, k.Name) {
					to.User = u.ID
				}
			}
			if to.User == 0 {
				if to.Create, err = m.Store.FreeName(ctx, k.Name, taken); err != nil {
					return nil, err
				}
			}
		}
		r := &movedReader{ID: k.ID, Name: k.Name, Admin: k.Admin, To: to}
		out = append(out, r)
		switch {
		case to.Skip:
			continue
		case to.User != 0:
			if !here(to.User) {
				r.Problem = "that reader is no longer here"
			} else if other := used[to.User]; other != "" {
				r.Problem = "two readers can't move to one; " + other + " goes there too"
			}
			used[to.User] = k.Name
			continue
		}
		if err := auth.ValidateUsername(to.Create); err != nil {
			r.Problem = err.Error()
		} else if slices.ContainsFunc(append(taken, usernames(users)...), func(n string) bool { return strings.EqualFold(n, to.Create) }) {
			r.Problem = "the username " + to.Create + " is taken"
		}
		taken = append(taken, to.Create)
		if limited, libs := m.librariesOf(k); limited && len(libs) == 0 {
			r.Problem = "none of the libraries they can see in Kavita is here"
		}
		if k.AgeLimited {
			r.Notice = "Kavita limits them by age rating, which Cafe can't do yet. Choose their libraries in Admin."
		} else if k.Admin {
			r.Notice = "They will be a reader here, not an admin."
		}
	}
	return out, nil
}

func usernames(users []store.User) []string {
	out := make([]string, len(users))
	for i, u := range users {
		out[i] = u.Username
	}
	return out
}

// librariesOf are the libraries here that hold what a reader could see in Kavita.
// limited is false for one who could see all of it.
func (m *move) librariesOf(k *kavita.Reader) (limited bool, libs []int64) {
	if k.Admin || len(k.Libraries) >= len(m.data.Libraries) {
		return false, nil
	}
	for _, id := range k.Libraries {
		for _, lib := range m.libraries[id] {
			if !slices.Contains(libs, lib) {
				libs = append(libs, lib)
			}
		}
	}
	return true, libs
}

func (m *move) move(ctx context.Context, k *kavita.Reader, out *movedReader, write bool) error {
	x, err := m.stateOf(ctx, k, out)
	if err != nil {
		return err
	}
	to := out.To.User
	if to == 0 && write {
		_, libs := m.librariesOf(k)
		// An empty password digest matches no password: the invite is the only way in.
		u, err := m.Store.CreateUserIn(ctx, out.To.Create, "", false, libs)
		if err != nil {
			return err
		}
		to = u.ID
		if out.Invite, _, err = m.invite(ctx, to); err != nil {
			return err
		}
	}
	out.user = to
	out.Adds, err = m.Store.ImportReading(ctx, to, *x, write)
	return err
}

// stateOf turns what Kavita keeps for a reader into what is kept here.
func (m *move) stateOf(ctx context.Context, k *kavita.Reader, out *movedReader) (*store.Imported, error) {
	x := &store.Imported{From: "Kavita"}
	finished := map[string]bool{}
	begun := map[string]bool{}
	for _, p := range k.Progress {
		parts := m.parts[p.Chapter]
		if len(parts) == 0 {
			out.NotHere++
		}
		for i, part := range parts {
			if p.Page <= part.First && i > 0 {
				break // not reached yet
			}
			b, err := m.Store.Book(ctx, part.ID)
			if errors.Is(err, store.ErrNotFound) {
				continue
			} else if err != nil {
				return nil, err
			}
			done := p.Page >= part.First+part.Pages
			locator, total := placeAt(b, p.Page-part.First, part.Pages, done)
			if locator == nil {
				continue
			}
			place, _ := json.Marshal(locator)
			begun[b.ID] = true
			finished[b.ID] = finished[b.ID] || done
			x.Places = append(x.Places, store.ImportedPlace{BookID: b.ID, Locator: place, Total: total, Finished: done,
				Started: p.Started, Moved: p.Moved, ReadingID: fmt.Sprintf("kavita-%d-%d-%d", k.ID, p.Chapter, i)})
		}
	}
	booksOf := func(series int) (ids []string) {
		if s := m.data.Series[series]; s != nil {
			for _, c := range s.Chapters {
				for _, p := range m.parts[c] {
					if !slices.Contains(ids, p.ID) {
						ids = append(ids, p.ID)
					}
				}
			}
		}
		return ids
	}
	for _, series := range k.Want {
		for _, id := range booksOf(series) {
			if !begun[id] {
				x.Want = append(x.Want, id)
			}
		}
	}
	item := func(book, kind, id string, at int64, value map[string]any) {
		value["deleted"] = false
		raw, _ := json.Marshal(value)
		x.Items = append(x.Items, store.SyncItem{BookID: book, Kind: kind, ID: id, UpdatedAt: at, Value: raw})
	}
	review := func(book string, stars int, text string, at int64) {
		item(book, "review", "", at, map[string]any{"rating": stars, "text": cut(text, 50000)})
	}
	for _, r := range k.Ratings {
		for _, p := range m.parts[r.ID] {
			review(p.ID, r.Stars, r.Review, r.At)
		}
	}
	// Kavita rates whole series. The books of it they finished get the rating, or the
	// first book when there are none; what they wrote goes with the first of them.
	for _, r := range k.SeriesRatings {
		ids := booksOf(r.ID)
		read := slices.DeleteFunc(slices.Clone(ids), func(id string) bool { return !finished[id] })
		if len(read) == 0 {
			read = ids[:min(1, len(ids))]
		}
		for i, id := range read {
			text := ""
			if i == 0 {
				text = r.Review
			}
			if r.Stars > 0 || text != "" {
				review(id, r.Stars, text, r.At)
			}
		}
	}
	for _, c := range k.Collections {
		name := strings.Join(strings.Fields(c.Title), " ")
		if runes := []rune(name); len(runes) > 80 {
			name = strings.TrimSpace(string(runes[:80]))
		}
		if !validCollection(name) {
			continue
		}
		for _, series := range c.Series {
			for _, id := range booksOf(series) {
				b, err := m.Store.Book(ctx, id)
				if err != nil {
					return nil, err
				}
				item(id, "collection", name, 0, map[string]any{"book": summarize(&store.BookWithState{Book: b})})
			}
		}
	}
	if err := m.notesOf(ctx, k, item); err != nil {
		return nil, err
	}
	for _, l := range k.Lists {
		sum := sha256.Sum256(fmt.Appendf(nil, "kavita:%d:%d:%d", k.ID, l.ID, l.Created))
		list := store.ReadingList{ID: hex.EncodeToString(sum[:])[:20], Name: cut(l.Title, 200), Description: cut(l.Summary, 2000), Shared: l.Shared}
		seen := map[string]bool{}
		for _, id := range l.Chapters {
			c := m.data.Chapters[id]
			if c == nil {
				continue
			}
			if len(m.parts[id]) == 0 { // a gap, as in any imported list
				list.Entries = append(list.Entries, store.ListEntry{Series: m.data.Series[c.Series].Name, Number: c.Number})
			}
			for _, p := range m.parts[id] {
				if !seen[p.ID] {
					seen[p.ID] = true
					list.Entries = append(list.Entries, store.ListEntry{BookID: p.ID})
				}
			}
		}
		x.Lists = append(x.Lists, list)
	}
	return x, nil
}

// notesOf turns Kavita's bookmarks into bookmarks and its annotations into highlights.
func (m *move) notesOf(ctx context.Context, k *kavita.Reader, item func(book, kind, id string, at int64, value map[string]any)) error {
	for _, n := range k.Notes {
		for i, part := range m.parts[n.Chapter] {
			if n.Page < part.First || n.Page >= part.First+part.Pages {
				continue
			}
			b, err := m.Store.Book(ctx, part.ID)
			if err != nil {
				return err
			}
			locator, _ := placeAt(b, n.Page-part.First, part.Pages, false)
			if locator == nil {
				continue
			}
			id := fmt.Sprintf("kavita-%d-%s-%d", k.ID, n.ID, i)
			if n.Text == "" {
				item(b.ID, "mark", id, n.At, map[string]any{"kind": "bookmark", "locator": locator, "note": cut(n.Comment, 16000), "createdAt": n.At})
				continue
			}
			if b.Format != "epub" {
				continue
			}
			if locator, err = m.quoteIn(ctx, b, locator, n.Text); err != nil {
				return err
			}
			item(b.ID, "highlight", id, n.At, map[string]any{"locator": locator, "color": "paper", "note": cut(n.Comment, 16000)})
		}
	}
	return nil
}

// quoteIn adds a highlight's text to a locator, and puts it where the book has it.
func (m *move) quoteIn(ctx context.Context, b *store.Book, locator map[string]any, text string) (map[string]any, error) {
	text = rwpm.NormalizeText(cut(text, 16000))
	quote := map[string]any{"highlight": text}
	locator["text"] = quote
	href, _ := locator["href"].(string)
	// A passage holds a page or so; the first words find a longer quotation.
	p, ok, err := m.Store.PassageOf(ctx, b.ID, href, cut(text, 200))
	if err != nil || !ok {
		return locator, err
	}
	at := strings.Index(p.Body, cut(text, 200))
	before, after := []rune(p.Body[:at]), ""
	if end := at + len(text); end <= len(p.Body) && p.Body[at:end] == text {
		if rest := []rune(p.Body[end:]); len(rest) > 0 {
			after = string(rest[:min(40, len(rest))])
		}
	}
	quote["before"], quote["after"] = string(before[max(0, len(before)-40):]), after
	first, total := 0, max(b.PageCount, 1)
	for _, s := range b.Spine {
		if s.Href == p.Href {
			break
		}
		first += s.Positions
	}
	progression := min(1, p.Start+p.Span*float64(at)/float64(max(len(p.Body), 1)))
	position := first + min(int(progression*float64(p.Positions)), max(p.Positions-1, 0)) + 1
	locator["href"] = p.Href
	locator["locations"] = map[string]any{"progression": progression, "position": position,
		"totalProgression": min(1, (float64(first)+progression*float64(p.Positions))/float64(total))}
	return locator, nil
}

// placeAt is the locator of a page counted from 0, of the pages Kavita has, and how far
// through the book it is. It is nil for a book whose pages aren't known.
func placeAt(b *store.Book, page, pages int, done bool) (map[string]any, float64) {
	// The two may count pages a little differently.
	index := func(count int) int {
		if count != pages {
			page = page * count / max(pages, 1)
		}
		if done {
			page = count - 1
		}
		return max(0, min(page, count-1))
	}
	switch {
	case b.Format == "epub":
		if len(b.Spine) == 0 || b.PageCount == 0 {
			return nil, 0
		}
		i := index(len(b.Spine))
		first := 0
		for _, s := range b.Spine[:i] {
			first += s.Positions
		}
		total, progression := float64(first)/float64(b.PageCount), 0.0
		position := first + 1
		if done {
			total, progression, position = 1, 1, b.PageCount
		}
		return map[string]any{"href": b.Spine[i].Href, "type": "application/xhtml+xml",
			"locations": map[string]any{"position": position, "progression": progression, "totalProgression": total}}, total
	case len(b.Pages) == 0:
		return nil, 0
	}
	i := index(len(b.Pages))
	total := float64(i+1) / float64(len(b.Pages))
	where := map[string]any{"position": i + 1, "progression": 0, "totalProgression": total}
	if b.Format == "pdf" {
		where["fragments"] = []string{fmt.Sprintf("page=%d", i+1)}
		return map[string]any{"href": library.PDFHref, "type": "application/pdf", "locations": where}, total
	}
	name := b.Pages[i].Name
	kind := mime.TypeByExtension(strings.ToLower(path.Ext(name)))
	if !strings.HasPrefix(kind, "image/") {
		kind = "image/png"
	}
	return map[string]any{"href": name, "type": kind, "locations": where}, total
}

// cut shortens a text to at most n bytes, between characters.
func cut(s string, n int) string {
	if len(s) <= n {
		return s
	}
	for n > 0 && s[n]&0xC0 == 0x80 {
		n--
	}
	return s[:n]
}

// --- invites ------------------------------------------------------------------------------

// invite makes a link where a reader chooses their password. The secret is after the #,
// which browsers don't send, so it isn't in any server's log.
func (a *api) invite(ctx context.Context, userID int64) (link string, expires int64, err error) {
	secret, err := auth.NewSecret()
	if err != nil {
		return "", 0, err
	}
	expires = time.Now().Add(inviteLasts).Unix()
	return "/join#" + secret, expires, a.Store.SetInvite(ctx, userID, auth.HashSecret(secret), expires)
}

func (a *api) adminInvite(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	if _, err := a.Store.User(r.Context(), id); err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	link, expires, err := a.invite(r.Context(), id)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"invite": link, "expiresAt": expires})
}

// join tells whose invite a link is, and with a password, sets it and signs them in.
func (a *api) join(w http.ResponseWriter, r *http.Request) {
	var req struct {
		loginRequest
		Invite string `json:"invite"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	ip := a.clientIP(r)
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
	u, err := a.Store.Invited(r.Context(), hash)
	if err != nil {
		refuse(err)
		return
	}
	if req.Password == "" {
		writeJSON(w, http.StatusOK, map[string]string{"username": u.Username})
		return
	}
	if err := auth.ValidateCredentials(u.Username, req.Password); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	password, err := auth.HashPassword(req.Password)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if u, err = a.Store.UseInvite(r.Context(), hash, password); err != nil {
		refuse(err)
		return
	}
	a.log.Info("a reader chose their password", "username", u.Username)
	a.issue(w, r, u, req.loginRequest, http.StatusOK)
}
