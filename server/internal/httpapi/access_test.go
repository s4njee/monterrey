package httpapi

import (
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/library"
)

type accessUser struct {
	ID                                       int64
	Username                                 string
	LibraryIDs                               []int64
	CanDownload, CanUpload, CanEdit, Invited bool
	MaxAge                                   *int
	HideUnrated                              bool
}

// root is the library with this name.
func (a *testApp) root(name string) library.Root {
	a.t.Helper()
	for _, r := range a.sc.Roots() { // in no order
		if r.Name == name {
			return r
		}
	}
	a.t.Fatalf("no library %q", name)
	return library.Root{}
}

func accessApp(t *testing.T) (app *testApp, admin *client, ids map[string]string, uploads int64) {
	t.Helper()
	app = newAppWithUploadDir(t, false, nil, t.TempDir())
	admin = app.setupAdmin()
	open, up := app.root("Books"), app.root("Uploads")
	catalogComic(t, filepath.Join(open.Path, "issue-1.cbz"), "Lanterns", "First", "1")
	catalogComic(t, filepath.Join(open.Path, "issue-2.cbz"), "Lanterns", "Second", "2")
	for _, name := range []string{"epub3.epub", "field-guide.pdf"} {
		data, err := os.ReadFile(filepath.Join("testdata", "opds", name))
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(open.Path, name), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	app.rescan(t)
	var all struct {
		Items []struct{ ID, Format, Title string }
	}
	admin.json("GET", "/api/books?sort=title", nil, 200, &all)
	ids = map[string]string{}
	for _, b := range all.Items {
		key := b.Format
		if strings.Contains(b.Title, "Second") {
			key = "cbz2"
		}
		ids[key] = b.ID
	}
	if len(ids) != 4 {
		t.Fatalf("books: %+v", all.Items)
	}
	return app, admin, ids, up.ID
}

// B14.2: downloading, uploading and editing are each allowed on their own.
func TestPermissions(t *testing.T) {
	app, admin, ids, uploads := accessApp(t)
	var u accessUser
	admin.json("POST", "/api/admin/users", map[string]any{"username": "kit", "password": pw}, 201, &u)
	if !u.CanDownload || u.CanUpload || u.CanEdit || u.MaxAge != nil {
		t.Fatalf("a new reader's access: %+v", u)
	}
	path := fmt.Sprintf("/api/admin/users/%d", u.ID)
	set := func(change map[string]any) { t.Helper(); admin.json("PATCH", path, change, 200, nil) }
	kit := app.device("kit", pw)
	check := func(what string, c *client, method, path string, body any, want int) {
		t.Helper()
		if res, data := c.do(method, path, body); res.StatusCode != want {
			t.Errorf("%s: %s %s: status %d, want %d: %s", what, method, path, res.StatusCode, want, data)
		}
	}
	epub, comic, pdf := "/api/books/"+ids["epub"], "/api/books/"+ids["cbz"], "/api/books/"+ids["pdf"]
	var series struct{ Items []struct{ ID string } }
	admin.json("GET", "/api/series", nil, 200, &series)
	seriesPath := "/api/series/" + url.PathEscape(series.Items[0].ID)
	files := []string{epub + "/file", comic + "/file", comic + "/file?as=cbz", pdf + "/file?as=original", "/api/books/zip?book=" + ids["epub"], seriesPath + "/file"}

	for _, f := range files {
		check("may download", kit, "GET", f, nil, 200)
	}
	set(map[string]any{"canDownload": false})
	for _, f := range files {
		check("may not download", kit, "GET", f, nil, 403)
	}
	// Reading goes on.
	for _, f := range []string{pdf + "/file", epub + "/pub/manifest.json", comic + "/pages/0", comic + "/cover"} {
		check("reads", kit, "GET", f, nil, 200)
	}
	for version, link := range map[string]string{"v1": "opds-spec.org/acquisition", "v2": "opds-spec.org/acquisition"} {
		_, feed := kit.do("GET", "/opds/"+version+"/all", nil)
		if strings.Contains(string(feed), link) || !strings.Contains(string(feed), "/page/") {
			t.Errorf("OPDS %s offers files, or no pages: %s", version, feed)
		}
	}
	check("OPDS", kit, "GET", "/opds/books/"+ids["pdf"]+"/file", nil, 403)

	upload := map[string]any{"filename": "New.epub", "size": 10, "key": "k"}
	check("may not upload", kit, "POST", "/api/admin/uploads/parts", upload, 403)
	check("may not upload", kit, "POST", "/api/admin/uploads?filename=New.epub", nil, 403)
	set(map[string]any{"canUpload": true})
	check("may upload", kit, "POST", "/api/admin/uploads/parts", upload, 200)
	check("may upload", kit, "GET", "/api/admin/uploads", nil, 200)
	check("replacing is an admin's", kit, "POST", "/api/admin/uploads/parts", map[string]any{"filename": "New.epub", "size": 10, "key": "r", "replaces": ids["epub"]}, 403)
	check("so is a database", kit, "POST", "/api/admin/uploads/parts", map[string]any{"filename": "kavita.db", "size": 10, "key": "d"}, 403)
	check("may not edit", kit, "GET", "/api/admin/books/"+ids["epub"], nil, 403)
	set(map[string]any{"libraryIds": []int64{app.root("Books").ID}})
	check("can't see uploads", kit, "POST", "/api/admin/uploads/parts", upload, 403)

	edit := map[string]any{"books": []string{ids["epub"]}, "set": map[string]any{"title": "Renamed"}}
	check("may not edit", kit, "PATCH", "/api/admin/books", edit, 403)
	set(map[string]any{"canEdit": true})
	check("may edit", kit, "PATCH", "/api/admin/books", edit, 200)
	check("may edit a series", kit, "PATCH", "/api/admin"+strings.TrimPrefix(seriesPath, "/api"), map[string]any{"description": "About lamps"}, 200)
	check("may see sources", kit, "GET", "/api/admin/sources", nil, 200)
	var details map[string]any
	if kit.json("GET", "/api/admin/books/"+ids["epub"], nil, 200, &details); details["path"] != nil || details["uploaded"] != nil {
		t.Errorf("an editor is told where files are: %v", details)
	}
	for _, r := range [][2]string{{"POST", "/api/admin/books/hide"}, {"DELETE", "/api/admin/books/" + ids["epub"]}, {"PUT", "/api/admin/sources/openlibrary"},
		{"GET", "/api/admin/users"}, {"GET", "/api/admin/invites"}, {"GET", "/api/admin/logs"}, {"POST", "/api/admin/scan"}} {
		check("stays an admin's", kit, r[0], r[1], map[string]any{}, 403)
	}
	// Books they can't see can't be edited.
	set(map[string]any{"libraryIds": []int64{uploads}})
	check("out of sight", kit, "PATCH", "/api/admin/books", edit, 404)
	check("out of sight", kit, "GET", "/api/admin/books/"+ids["epub"], nil, 404)

	// An admin may do everything; one who no longer is starts as a reader does.
	admin.json("PATCH", path, map[string]any{"isAdmin": true, "canEdit": false}, 200, &u)
	if !u.CanDownload || !u.CanUpload || !u.CanEdit {
		t.Errorf("an admin's access: %+v", u)
	}
	admin.json("PATCH", path, map[string]any{"isAdmin": false}, 200, &u)
	if !u.CanDownload || u.CanUpload || u.CanEdit || len(u.LibraryIDs) != 1 {
		t.Errorf("a former admin's access: %+v", u)
	}
}

// B14.2: an age limit closes every way to a book.
func TestAgeLimitedReader(t *testing.T) {
	app, admin, ids, _ := accessApp(t)
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{ids["cbz"]}, "set": map[string]any{"ageRating": "Everyone"}}, 200, nil)
	admin.json("PATCH", "/api/admin/books", map[string]any{"books": []string{ids["cbz2"]}, "set": map[string]any{"ageRating": "Mature 17+"}}, 200, nil)
	var u accessUser
	for _, bad := range []any{-1, 22, "ten", 9.5} {
		admin.json("POST", "/api/admin/users", map[string]any{"username": "kit", "password": pw, "maxAge": bad}, 400, nil)
	}
	admin.json("POST", "/api/admin/users", map[string]any{"username": "kit", "password": pw, "maxAge": 10}, 201, &u)
	if u.MaxAge == nil || *u.MaxAge != 10 || !u.HideUnrated {
		t.Fatalf("access: %+v", u)
	}
	kit := app.device("kit", pw)
	titles := func() int {
		t.Helper()
		var list struct{ Total int }
		kit.json("GET", "/api/books", nil, 200, &list)
		return list.Total
	}
	if n := titles(); n != 1 {
		t.Errorf("sees %d books, want 1", n)
	}
	kit.json("GET", "/api/books/"+ids["cbz"], nil, 200, nil)
	for _, id := range []string{ids["cbz2"], ids["epub"]} {
		for _, end := range []string{"", "/cover", "/file", "/pages", "/pages/0", "/pub/manifest.json", "/search?q=lamp", "/progress", "/next"} {
			if res, _ := kit.do("GET", "/api/books/"+id+end, nil); res.StatusCode != 404 {
				t.Errorf("GET %s of a hidden book: %d", end, res.StatusCode)
			}
		}
		if res, _ := kit.do("GET", "/opds/books/"+id+"/file", nil); res.StatusCode != 404 {
			t.Errorf("OPDS file of a hidden book: %d", res.StatusCode)
		}
	}
	var series struct{ Items []struct{ ID string } }
	kit.json("GET", "/api/series", nil, 200, &series)
	_, page := kit.do("GET", "/api/series/"+series.Items[0].ID, nil)
	for _, path := range []string{"/api/home", "/api/home/shelves", "/api/books?q=second", "/opds/v2/all"} {
		_, data := kit.do("GET", path, nil)
		page = append(page, data...)
	}
	if strings.Contains(string(page), ids["cbz2"]) {
		t.Errorf("a hidden book is named: %s", page)
	}

	path := fmt.Sprintf("/api/admin/users/%d", u.ID)
	admin.json("PATCH", path, map[string]any{"hideUnrated": false}, 200, nil)
	if n := titles(); n != 3 {
		t.Errorf("with unrated books, sees %d, want 3", n)
	}
	admin.json("PATCH", path, map[string]any{"maxAge": nil}, 200, nil)
	if n := titles(); n != 4 {
		t.Errorf("without a limit, sees %d, want 4", n)
	}
}

// B14.2: a link that makes a new reader, with what they may do and see.
func TestInviteNewReader(t *testing.T) {
	app, admin, _, uploads := accessApp(t)
	var made struct {
		ID, ExpiresAt int64
		Invite        string
	}
	ask := map[string]any{"note": "Kit, from the club", "days": 3, "libraryIds": []int64{uploads}, "canUpload": true, "canDownload": false, "maxAge": 13}
	for _, bad := range []map[string]any{{"days": 91}, {"days": -1}, {"libraryIds": []int64{999}}, {"maxAge": 40}, {"note": strings.Repeat("x", 201)}} {
		admin.json("POST", "/api/admin/invites", bad, 400, nil)
	}
	admin.json("POST", "/api/admin/invites", ask, 201, &made)
	if in := time.Until(time.Unix(made.ExpiresAt, 0)); in > 73*time.Hour || in < 70*time.Hour || !strings.HasPrefix(made.Invite, "/join#") {
		t.Fatalf("invite: %+v", made)
	}
	_, list := admin.do("GET", "/api/admin/invites", nil)
	secret := strings.TrimPrefix(made.Invite, "/join#")
	if !strings.Contains(string(list), "from the club") || strings.Contains(string(list), secret) {
		t.Fatalf("invites: %s", list)
	}

	guest := app.web()
	var who struct {
		Username string
		New      bool
	}
	if guest.json("POST", "/api/auth/join", map[string]any{"invite": secret}, 200, &who); who.Username != "" || !who.New {
		t.Fatalf("whose invite: %+v", who)
	}
	join := func(name, password string, want int, out any) {
		t.Helper()
		guest.json("POST", "/api/auth/join", map[string]any{"invite": secret, "username": name, "password": password, "client": "device"}, want, out)
	}
	join("", pw, 400, nil)
	join("kit", "short", 400, nil)
	join("ADA", pw, 409, nil) // taken; the invite isn't spent
	var in struct {
		Token string
		User  accessUser
	}
	join(" kit ", pw, 200, &in)
	if u := in.User; in.Token == "" || u.Username != "kit" || u.CanDownload || !u.CanUpload || u.CanEdit || u.MaxAge == nil || *u.MaxAge != 13 ||
		len(u.LibraryIDs) != 1 || u.LibraryIDs[0] != uploads {
		t.Fatalf("joined as %+v", in)
	}
	join("another", pw, 404, nil)

	// Withdrawn and expired ones don't work, and neither is listed.
	for _, end := range []func(){
		func() { admin.json("DELETE", fmt.Sprintf("/api/admin/invites/%d", made.ID), nil, 204, nil) },
		func() {
			if _, err := app.st.DB.Exec(`UPDATE invites SET expires_at = 1 WHERE id = ?`, made.ID); err != nil {
				t.Fatal(err)
			}
		},
	} {
		admin.json("POST", "/api/admin/invites", map[string]any{}, 201, &made)
		secret = strings.TrimPrefix(made.Invite, "/join#")
		end()
		join("another", pw, 404, nil)
		if _, list := admin.do("GET", "/api/admin/invites", nil); strings.TrimSpace(string(list)) != "[]" {
			t.Errorf("invites: %s", list)
		}
	}
	admin.json("DELETE", "/api/admin/invites/999", nil, 404, nil)
}
