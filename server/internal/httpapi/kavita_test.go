package httpapi

import (
	"database/sql"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// kavitaDB makes the tables Kavita has (its DataContextModelSnapshot, December 2026),
// with the columns that are read, for a server that sees the books at /data/books.
func kavitaDB(t *testing.T, sizes map[string]int64) []byte {
	t.Helper()
	file := filepath.Join(t.TempDir(), "kavita.db")
	db, err := sql.Open("sqlite", "file:"+file)
	if err != nil {
		t.Fatal(err)
	}
	size := func(name string) string { return strconv.FormatInt(sizes[name], 10) }
	for _, q := range []string{
		`CREATE TABLE AspNetUsers (Id INTEGER PRIMARY KEY, UserName TEXT, Email TEXT, PasswordHash TEXT, AgeRestriction INTEGER, AgeRestrictionIncludeUnknowns INTEGER)`,
		`INSERT INTO AspNetUsers VALUES (1, 'Ada', 'ada@example.com', 'x', -1, 1), (2, 'ben quill', '', 'x', 8, 1), (3, 'guest', '', 'x', 5, 0)`,
		`CREATE TABLE AspNetRoles (Id INTEGER PRIMARY KEY, Name TEXT)`, `INSERT INTO AspNetRoles VALUES (1, 'Admin'), (2, 'Pleb')`,
		`CREATE TABLE AspNetUserRoles (UserId INTEGER, RoleId INTEGER)`, `INSERT INTO AspNetUserRoles VALUES (1, 1), (2, 2), (3, 2)`,
		`CREATE TABLE Library (Id INTEGER PRIMARY KEY, Name TEXT)`, `INSERT INTO Library VALUES (1, 'Books'), (2, 'Elsewhere')`,
		`CREATE TABLE AppUserLibrary (AppUsersId INTEGER, LibrariesId INTEGER)`, `INSERT INTO AppUserLibrary VALUES (1, 1), (1, 2), (2, 1), (3, 2)`,
		`CREATE TABLE Series (Id INTEGER PRIMARY KEY, Name TEXT, LibraryId INTEGER)`,
		`INSERT INTO Series VALUES (1, 'Persuasion', 1), (2, 'Sample', 1), (3, 'Middlemarch', 1), (4, 'Not here', 2)`,
		`CREATE TABLE Volume (Id INTEGER PRIMARY KEY, SeriesId INTEGER, MinNumber REAL)`, `INSERT INTO Volume VALUES (1, 1, 0), (2, 2, 0), (3, 3, 0), (4, 4, 0)`,
		`CREATE TABLE Chapter (Id INTEGER PRIMARY KEY, VolumeId INTEGER, SortOrder REAL, Pages INTEGER, Range TEXT)`,
		`INSERT INTO Chapter VALUES (1, 1, 0, 27, '0'), (2, 2, 1, 4, '1'), (3, 3, 0, 90, '0'), (4, 4, 7, 10, '7')`,
		`CREATE TABLE MangaFile (Id INTEGER PRIMARY KEY, ChapterId INTEGER, FilePath TEXT, Pages INTEGER, Bytes INTEGER)`,
		`INSERT INTO MangaFile VALUES (1, 1, '/data/books/Persuasion.epub', 27, ` + size("Persuasion.epub") + `), (2, 2, '/data/books/Comics/Sample 001.cbz', 4, 0),
			(3, 3, '/data/books/Middlemarch.epub', 90, ` + size("Middlemarch.epub") + `), (4, 4, '/elsewhere/Persuasion.epub', 10, 12)`,
		`CREATE TABLE AppUserProgresses (Id INTEGER PRIMARY KEY, AppUserId INTEGER, ChapterId INTEGER, PagesRead INTEGER, CreatedUtc TEXT, LastModifiedUtc TEXT)`,
		`INSERT INTO AppUserProgresses VALUES (1, 1, 1, 5, '2024-01-02 03:04:05.1234567', '2024-02-03 04:05:06'), (2, 1, 2, 4, '2024-01-02 03:04:05', '2024-01-03 00:00:00'),
			(3, 2, 2, 2, '2024-01-02 03:04:05', '2024-01-03 00:00:00'), (4, 1, 4, 3, '2024-01-02 03:04:05', '2024-01-03 00:00:00'), (5, 99, 1, 3, '', '')`,
		`CREATE TABLE AppUserWantToRead (Id INTEGER PRIMARY KEY, SeriesId INTEGER, AppUserId INTEGER)`, `INSERT INTO AppUserWantToRead VALUES (1, 3, 1), (2, 1, 1)`,
		`CREATE TABLE AppUserRating (Id INTEGER PRIMARY KEY, AppUserId INTEGER, SeriesId INTEGER, Rating REAL, HasBeenRated INTEGER, Review TEXT, LastModifiedUtc TEXT)`,
		`INSERT INTO AppUserRating VALUES (1, 1, 2, 4.5, 1, 'Fine pictures', '2024-01-04 00:00:00'), (2, 1, 3, 0, 0, '', '2024-01-04 00:00:00')`,
		`CREATE TABLE AppUserCollection (Id INTEGER PRIMARY KEY, AppUserId INTEGER, Title TEXT)`, `INSERT INTO AppUserCollection VALUES (1, 1, 'Best of all')`,
		`CREATE TABLE AppUserCollectionSeries (CollectionsId INTEGER, ItemsId INTEGER)`, `INSERT INTO AppUserCollectionSeries VALUES (1, 1), (1, 2)`,
		`CREATE TABLE ReadingList (Id INTEGER PRIMARY KEY, AppUserId INTEGER, Title TEXT, Summary TEXT, Promoted INTEGER, CreatedUtc TEXT)`, `INSERT INTO ReadingList VALUES (1, 1, 'In order', '', 1, '2024-01-01 00:00:00')`,
		`CREATE TABLE ReadingListItem (Id INTEGER PRIMARY KEY, ReadingListId INTEGER, ChapterId INTEGER, "Order" INTEGER)`, `INSERT INTO ReadingListItem VALUES (1, 1, 1, 2), (2, 1, 4, 1), (3, 1, 2, 0)`,
		`CREATE TABLE AppUserBookmark (Id INTEGER PRIMARY KEY, AppUserId INTEGER, ChapterId INTEGER, Page INTEGER, CreatedUtc TEXT)`, `INSERT INTO AppUserBookmark VALUES (1, 1, 2, 1, '2024-01-01 00:00:00')`,
		`CREATE TABLE AppUserAnnotation (Id INTEGER PRIMARY KEY, AppUserId INTEGER, ChapterId INTEGER, PageNumber INTEGER, SelectedText TEXT, CommentPlainText TEXT, LastModifiedUtc TEXT)`,
		`INSERT INTO AppUserAnnotation VALUES (1, 1, 1, 0, 'You pierce my
			soul.', 'The letter', '2024-01-01 00:00:00')`,
	} {
		if _, err := db.Exec(q); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
	}
	db.Close()
	data, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

// B11.7: Kavita's readers and what they keep, matched by path.
func TestMoveFromKavita(t *testing.T) {
	app := newApp(t, true, nil)
	admin := app.setupAdmin()
	sizes := map[string]int64{}
	for _, name := range []string{"Persuasion.epub", "Middlemarch.epub"} {
		st, err := os.Stat(filepath.Join(app.sc.Roots()[0].Path, name))
		if err != nil {
			t.Fatal(err)
		}
		sizes[name] = st.Size()
	}
	var device *client
	send := func(data []byte) string {
		t.Helper()
		var u struct{ ID string }
		admin.json("POST", "/api/admin/uploads/parts", map[string]any{"filename": "kavita.db", "size": len(data)}, 200, &u)
		if device == nil {
			device = app.device("ada", pw)
		}
		device.part(u.ID, 0, data, 200)
		return u.ID
	}
	type reader struct {
		ID      int
		Name    string
		To      moveReader
		Adds    map[string]int
		NotHere int
		Notice  string
		Problem string
		Invite  string
	}
	var got struct {
		Readers        []reader
		Files, Matched int
		Missing        []string
		Differ         int
		Written        bool
	}
	run := func(upload string, body map[string]any, want int) {
		t.Helper()
		got.Readers = nil
		if body == nil {
			body = map[string]any{}
		}
		body["upload"] = upload
		admin.json("POST", "/api/admin/kavita", body, want, &got)
	}
	run(send([]byte("SQLite format 3\x00 but not really a database at all")), nil, 422)
	id := send(kavitaDB(t, sizes))
	admin.json("POST", "/api/admin/uploads/"+id+"/finish", nil, 422, nil) // not a book

	// The dry run: nothing is written.
	run(id, nil, 200)
	if got.Files != 4 || got.Matched != 3 || len(got.Missing) != 1 || got.Missing[0] != "/elsewhere/Persuasion.epub" || got.Differ != 0 {
		t.Fatalf("matches: %+v", got)
	}
	ada, ben, guest := got.Readers[0], got.Readers[1], got.Readers[2]
	if ada.To.User == 0 || ben.To.Create != "benquill" || ada.NotHere != 1 {
		t.Fatalf("readers: %+v", got.Readers)
	}
	for what, n := range map[string]int{"places": 2, "finished": 1, "want": 1, "ratings": 1, "notes": 2, "collections": 2, "lists": 1} {
		if ada.Adds[what] != n {
			t.Errorf("%s: %d, want %d", what, ada.Adds[what], n)
		}
	}
	if ben.Adds["places"] != 1 || !strings.Contains(guest.Problem, "none of the libraries") || !strings.Contains(guest.Notice, "age rating") {
		t.Fatalf("readers: %+v", got.Readers)
	}
	var users []struct {
		ID          int64
		Username    string
		Invited     bool
		LibraryIDs  []int64
		MaxAge      *int
		HideUnrated bool
	}
	if admin.json("GET", "/api/admin/users", nil, 200, &users); len(users) != 1 {
		t.Fatalf("a dry run made readers: %+v", users)
	}

	// Someone who can't be moved has to be left out by hand.
	run(id, map[string]any{"write": true}, 400)
	skip := map[string]any{"3": map[string]any{"skip": true}}
	run(id, map[string]any{"write": true, "readers": skip}, 200)
	invite := got.Readers[1].Invite
	if !got.Written || !strings.HasPrefix(invite, "/join#") || got.Readers[0].Invite != "" {
		t.Fatalf("written: %+v", got)
	}
	run(id, nil, 404) // the copy is gone
	if admin.json("GET", "/api/admin/users", nil, 200, &users); len(users) != 2 || !users[1].Invited || len(users[1].LibraryIDs) != 1 {
		t.Fatalf("users: %+v", users)
	}
	if ben := users[1]; ben.MaxAge == nil || *ben.MaxAge != 13 || ben.HideUnrated {
		t.Fatalf("Kavita's age limit wasn't kept: %+v", ben)
	}

	var books struct {
		Items []struct {
			ID, Title string
			State     struct{ Status string }
		}
	}
	admin.json("GET", "/api/books", nil, 200, &books)
	ids := map[string]string{}
	status := map[string]string{}
	for _, b := range books.Items {
		word, _, _ := strings.Cut(b.Title, " ")
		ids[word], status[word] = b.ID, b.State.Status
	}
	if status["Persuasion"] != "reading" || status["Sample"] != "finished" || status["Middlemarch"] != "want" {
		t.Fatalf("states: %+v", books.Items)
	}
	b, err := app.st.Book(t.Context(), ids["Persuasion"])
	if err != nil {
		t.Fatal(err)
	}
	var progress struct {
		Locator    struct{ Href string }
		DeviceName string
	}
	admin.json("GET", "/api/books/"+b.ID+"/progress", nil, 200, &progress)
	if len(b.Spine) == 27 && progress.Locator.Href != b.Spine[5].Href || progress.DeviceName != "Kavita" {
		t.Fatalf("place: %+v, %d files", progress, len(b.Spine))
	}
	var notes []struct {
		Value struct {
			Note    string
			Locator struct {
				Href string
				Text struct{ Highlight, Before, After string }
			}
		}
	}
	admin.json("GET", "/api/books/"+b.ID+"/highlights", nil, 200, &notes)
	if len(notes) != 1 || notes[0].Value.Note != "The letter" || notes[0].Value.Locator.Text.Highlight != "You pierce my soul." {
		t.Fatalf("highlights: %+v", notes)
	}
	if at := notes[0].Value.Locator; at.Href == b.Spine[0].Href || at.Text.Before == "" || at.Text.After == "" {
		t.Fatalf("the highlight isn't where the text is: %+v", at)
	}
	var diary []struct {
		Kind  string
		Value struct {
			Rating                int
			Text                  string
			StartedAt, FinishedAt int64
		}
	}
	admin.json("GET", "/api/books/"+ids["Sample"]+"/diary", nil, 200, &diary)
	if len(diary) != 2 || diary[0].Value.Rating != 5 || diary[0].Value.Text != "Fine pictures" || diary[1].Value.FinishedAt != 1704240000000 {
		t.Fatalf("diary: %+v", diary)
	}

	// Once more changes nothing.
	run(send(kavitaDB(t, sizes)), map[string]any{"write": true, "readers": skip}, 200)
	for _, r := range got.Readers[:2] {
		for what, n := range r.Adds {
			if n != 0 {
				t.Errorf("%s: %d %s the second time", r.Name, n, what)
			}
		}
		if r.To.User == 0 {
			t.Errorf("%s isn't found again: %+v", r.Name, r)
		}
	}
	if admin.json("GET", "/api/admin/users", nil, 200, &users); len(users) != 2 {
		t.Fatalf("a reader was made twice: %+v", users)
	}

	// The link: whose it is, then a password, once.
	guestClient := app.web()
	_, secret, _ := strings.Cut(invite, "#")
	var who struct{ Username string }
	guestClient.json("POST", "/api/auth/join", map[string]any{"invite": secret}, 200, &who)
	if who.Username != "benquill" {
		t.Fatalf("invited: %+v", who)
	}
	guestClient.json("POST", "/api/auth/login", map[string]any{"username": "benquill", "password": ""}, 401, nil)
	guestClient.json("POST", "/api/auth/join", map[string]any{"invite": secret, "password": "short"}, 400, nil)
	guestClient.json("POST", "/api/auth/join", map[string]any{"invite": secret, "password": "a longer secret", "client": "web"}, 200, nil)
	guestClient.json("GET", "/api/me", nil, 200, nil)
	guestClient.json("POST", "/api/auth/join", map[string]any{"invite": secret, "password": "a longer secret"}, 404, nil)
	admin.json("POST", "/api/admin/users/"+strconv.FormatInt(users[1].ID, 10)+"/invite", nil, 201, nil)
}
