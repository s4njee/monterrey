package httpapi

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"net/url"
	"testing"
	"time"
)

func testDictionary(t *testing.T) []byte {
	t.Helper()
	var out bytes.Buffer
	z := zip.NewWriter(&out)
	idx := binary.BigEndian.AppendUint32(binary.BigEndian.AppendUint32([]byte("lamp\x00"), 0), 7)
	for name, data := range map[string][]byte{"k.ifo": []byte("StarDict's dict ifo file\nbookname=Keeper\nsametypesequence=m\n"), "k.idx": idx, "k.dict": []byte("a light")} {
		f, err := z.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		_, _ = f.Write(data)
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

// Dictionaries an admin adds for everyone (B4.6): looked up on the server, and
// served whole for the app to keep.
func TestDictionaries(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bea", "password": pw}, 201, nil)
	reader := app.device("bea", pw)
	archive := testDictionary(t)
	add := func(c *client, data []byte) (int, []byte) {
		res, body := c.request("POST", "/api/admin/dictionaries?filename=keeper.zip", bytes.NewReader(data), "application/octet-stream")
		return res.StatusCode, body
	}
	if code, _ := add(reader, archive); code != 403 {
		t.Fatalf("a reader added one: %d", code)
	}
	if code, _ := add(admin, []byte("words")); code != 422 {
		t.Fatalf("a text file: %d", code)
	}
	code, body := add(admin, archive)
	var info struct {
		ID, Name      string
		Entries, Size int
	}
	if code != 201 {
		t.Fatalf("add: %d %s", code, body)
	}
	decode(t, body, &info)
	if info.Name != "Keeper" || info.Entries != 1 {
		t.Fatalf("added %+v", info)
	}
	if code, _ := add(admin, archive); code != 409 {
		t.Fatalf("again: %d", code)
	}
	var list struct{ Dictionaries []struct{ ID string } }
	reader.json("GET", "/api/dictionaries", nil, 200, &list)
	if len(list.Dictionaries) != 1 || list.Dictionaries[0].ID != info.ID {
		t.Fatalf("list = %+v", list)
	}
	var found struct {
		Results []struct {
			Dictionary string
			Entries    []struct{ Word, Text string }
		}
	}
	reader.json("GET", "/api/dictionaries/lookup?term="+url.QueryEscape("Lamps"), nil, 200, &found)
	if len(found.Results) != 1 || found.Results[0].Entries[0].Text != "a light" {
		t.Fatalf("found %+v", found)
	}
	reader.json("GET", "/api/dictionaries/lookup?term=+", nil, 400, nil)
	res, file := reader.request("GET", "/api/dictionaries/"+info.ID, nil, "")
	if res.StatusCode != 200 || !bytes.HasPrefix(file, []byte("SQLite format 3\x00")) || len(file) != info.Size {
		t.Fatalf("file: %d, %d bytes of %d", res.StatusCode, len(file), info.Size)
	}
	if res, _ := app.web().request("GET", "/api/dictionaries/"+info.ID, nil, ""); res.StatusCode != 401 {
		t.Fatalf("signed out: %d", res.StatusCode)
	}
	admin.json("DELETE", "/api/admin/dictionaries/"+info.ID, nil, 204, nil)
	admin.json("DELETE", "/api/admin/dictionaries/"+info.ID, nil, 404, nil)
	reader.json("GET", "/api/dictionaries/"+info.ID, nil, 404, nil)
}

// Kept words (B4.7) sync like marks, but only to clients that ask for them.
func TestKeptWords(t *testing.T) {
	app := newApp(t, true, nil)
	admin := app.setupAdmin()
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bea", "password": pw}, 201, nil)
	other := app.device("bea", pw)
	var books struct{ Items []struct{ ID, Title string } }
	admin.json("GET", "/api/books?limit=1", nil, 200, &books)
	if len(books.Items) == 0 {
		t.Fatal("no books")
	}
	book, now := books.Items[0], time.Now().UnixMilli()
	path := "/api/books/" + book.ID + "/words/"
	keep := map[string]any{"word": " lamp ", "meaning": "a light", "sentence": "The lamp burned.", "language": "en", "createdAt": now, "updatedAt": now}
	admin.json("PUT", path+"w1", keep, 200, nil)
	for name, change := range map[string]any{"word": "", "box": 7, "due": -1} {
		bad := map[string]any{"word": "x", "updatedAt": now}
		bad[name] = change
		admin.json("PUT", path+"w2", bad, 400, nil)
	}
	type listed struct {
		Words []struct {
			ID, BookID, BookTitle string
			Value                 struct{ Word, Sentence string }
		}
	}
	var mine, theirs listed
	admin.json("GET", "/api/words", nil, 200, &mine)
	if len(mine.Words) != 1 || mine.Words[0].BookTitle != book.Title || mine.Words[0].Value.Word != "lamp" {
		t.Fatalf("words = %+v", mine)
	}
	other.json("GET", "/api/words", nil, 200, &theirs)
	if len(theirs.Words) != 0 {
		t.Fatalf("another reader sees %+v", theirs)
	}
	kinds := func(query string) (n int) {
		var page struct{ Changes []struct{ Kind string } }
		admin.json("GET", "/api/sync?since=0"+query, nil, 200, &page)
		for _, c := range page.Changes {
			if c.Kind == "word" {
				n++
			}
		}
		return n
	}
	if kinds("&marks=1") != 0 || kinds("&marks=1&words=1") != 1 {
		t.Fatal("words reach the wrong clients")
	}
	admin.json("PUT", path+"w1", map[string]any{"deleted": true, "updatedAt": now + 1}, 200, nil)
	admin.json("GET", "/api/words", nil, 200, &mine)
	if len(mine.Words) != 0 {
		t.Fatalf("after deleting: %+v", mine)
	}
}
