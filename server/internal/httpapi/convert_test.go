package httpapi

import (
	"bytes"
	"encoding/binary"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"monterrey/server/internal/convert"
)

// kindleFile is enough of a MOBI for the check before Calibre. drm is its encryption.
func kindleFile(drm uint16, text string) []byte {
	b := make([]byte, 86)
	copy(b, "Test")
	copy(b[60:], "BOOKMOBI")
	binary.BigEndian.PutUint16(b[76:], 1)
	binary.BigEndian.PutUint32(b[78:], 86)
	first := make([]byte, 16)
	binary.BigEndian.PutUint16(first[12:], drm)
	return append(append(b, first...), text...)
}

func upload(t *testing.T, c *client, name string, data []byte, want int) string {
	t.Helper()
	res, body := c.request("POST", "/api/admin/uploads?"+url.Values{"filename": {name}}.Encode(), bytes.NewReader(data), "application/octet-stream")
	if res.StatusCode != want {
		t.Fatalf("upload %q: %d, want %d: %s", name, res.StatusCode, want, body)
	}
	return string(body)
}

// B11.4, B11.5: other formats become EPUBs, and the originals stay.
func TestConvertedBooks(t *testing.T) {
	dir := t.TempDir()
	app := newAppWithUploadDir(t, false, nil, dir)
	admin := app.setupAdmin()
	calls := filepath.Join(t.TempDir(), "calls")
	program := filepath.Join(t.TempDir(), "ebook-convert")
	app.sc.Converter = convert.New(filepath.Join(app.sc.DataDir, "converted"), program)

	// Without Calibre, the reason says what to do; protected books say so either way.
	kindle := kindleFile(0, "words")
	if msg := upload(t, admin, "Novel.mobi", kindle, 422); !strings.Contains(msg, "need Calibre") {
		t.Fatalf("without Calibre: %s", msg)
	}
	if msg := upload(t, admin, "Locked.azw3", kindleFile(2, ""), 422); !strings.Contains(msg, "DRM") {
		t.Fatalf("a protected book: %s", msg)
	}
	if msg := upload(t, admin, "Fake.mobi", []byte("not a book at all"), 422); !strings.Contains(msg, "isn't a readable Kindle") {
		t.Fatalf("not a Kindle book: %s", msg)
	}
	root, _ := app.sc.UploadRoot()
	lib := filepath.Join(root.Path, "Found.mobi")
	if err := os.WriteFile(lib, kindleFile(0, "found in the folder"), 0o644); err != nil {
		t.Fatal(err)
	}
	scan := func() (saved, failed, unchanged int) {
		t.Helper()
		st, err := app.sc.Scan(t.Context(), root.ID)
		if err != nil {
			t.Fatal(err)
		}
		return st.Saved, st.Failed, st.Unchanged
	}
	if saved, failed, _ := scan(); saved != 0 || failed != 1 {
		t.Fatalf("scan without Calibre: %d saved, %d failed", saved, failed)
	}
	if _, failed, unchanged := scan(); failed != 0 || unchanged != 1 {
		t.Fatal("a book that failed was tried again with nothing changed")
	}

	// Calibre arrives: the book in the folder is read on the next scan.
	sample := filepath.Join(sampleDir(t), "Books/jane-austen_persuasion.epub")
	script := "#!/bin/sh\necho \"$1 $MONTERREY_ADMIN_PASSWORD\" >> '" + calls + "'\ncp '" + sample + "' \"$2\"\n"
	if err := os.WriteFile(program, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("MONTERREY_ADMIN_PASSWORD", "secret")
	if saved, failed, _ := scan(); saved != 1 || failed != 0 {
		t.Fatalf("scan with Calibre: %d saved, %d failed", saved, failed)
	}
	if saved, _, unchanged := scan(); saved != 0 || unchanged != 1 {
		t.Fatal("a converted book was read again")
	}
	if log, _ := os.ReadFile(calls); strings.Count(string(log), "\n") != 1 || strings.Contains(string(log), "secret") {
		t.Fatalf("Calibre was run as: %s", log)
	}
	type detail struct {
		ID, Format, Title string
		File              struct {
			Name, Source string
			Size         int64
		}
		Contents []struct{ Title string }
	}
	var list struct{ Items []detail }
	admin.json("GET", "/api/books", nil, 200, &list)
	if len(list.Items) != 1 {
		t.Fatalf("books: %+v", list)
	}
	var d detail
	book := "/api/books/" + list.Items[0].ID
	admin.json("GET", book, nil, 200, &d)
	st, _ := os.Stat(sample)
	if d.Format != "epub" || d.Title != "Persuasion" || d.File.Name != "Found.epub" || d.File.Source != "Found.mobi" || d.File.Size != st.Size() {
		t.Fatalf("converted book: %+v", d)
	}
	get := func(path string) []byte {
		t.Helper()
		res, body := admin.request("GET", path, nil, "")
		if res.StatusCode != 200 {
			t.Fatalf("GET %s: %d %s", path, res.StatusCode, body)
		}
		return body
	}
	// The EPUB is made again when it's gone, as after moving the database alone.
	if err := os.RemoveAll(filepath.Join(app.sc.DataDir, "converted")); err != nil {
		t.Fatal(err)
	}
	if got := get(book + "/file"); int64(len(got)) != st.Size() || !bytes.HasPrefix(got, []byte("PK")) {
		t.Fatalf("the EPUB has %d bytes", len(got))
	}
	if got := get(book + "/file?as=original"); !bytes.HasSuffix(got, []byte("found in the folder")) {
		t.Fatal("the original isn't the file in the library")
	}

	// With an EPUB beside it, that is read instead.
	epub, _ := os.ReadFile(sample)
	if err := os.WriteFile(filepath.Join(root.Path, "Found.epub"), append(epub, 0), 0o644); err != nil {
		t.Fatal(err)
	}
	scan()
	admin.json("GET", "/api/books", nil, 200, &list)
	if len(list.Items) != 1 || "/api/books/"+list.Items[0].ID == book {
		t.Fatalf("with an EPUB beside it: %+v", list)
	}

	// Text is a book when it's uploaded, with chapters and search.
	upload(t, admin, "Tale.txt", []byte("CHAPTER I\n\nOnce there was a zephyr.\n\nCHAPTER II\n\nThe end."), 201)
	upload(t, admin, "Empty.md", []byte("\n\n"), 422)
	admin.json("GET", "/api/books?q=Tale", nil, 200, &list)
	if len(list.Items) != 1 {
		t.Fatalf("the text: %+v", list)
	}
	admin.json("GET", "/api/books/"+list.Items[0].ID, nil, 200, &d)
	if d.Title != "Tale" || len(d.Contents) != 2 || d.Contents[1].Title != "CHAPTER II" {
		t.Fatalf("the text's book: %+v", d)
	}
	if res, body := admin.request("GET", "/api/books/"+list.Items[0].ID+"/search?q=zephyr", nil, ""); res.StatusCode != 200 || !strings.Contains(string(body), "zephyr") {
		t.Fatalf("search in the text: %d %s", res.StatusCode, body)
	}
	if manifest := string(get("/api/books/" + list.Items[0].ID + "/pub/manifest.json")); !strings.Contains(manifest, "c2.xhtml") {
		t.Fatalf("manifest: %s", manifest)
	}
	if saved, _, _ := scan(); saved != 0 {
		t.Fatal("uploaded text was read again by a scan")
	}

	// In a library, only when asked for.
	other := app.sc.Roots()
	for _, r := range other {
		if r.Writable {
			continue
		}
		if err := os.WriteFile(filepath.Join(r.Path, "README.md"), []byte("# Notes\n\nNot a book."), 0o644); err != nil {
			t.Fatal(err)
		}
		if st, err := app.sc.Scan(t.Context(), r.ID); err != nil || st.Seen != 0 {
			t.Fatalf("text in a library was read: %+v %v", st, err)
		}
		r.Formats = []string{"epub", "text"}
		if err := app.sc.Update(r, func() error { return nil }); err != nil {
			t.Fatal(err)
		}
		if st, err := app.sc.Scan(t.Context(), r.ID); err != nil || st.Saved != 1 {
			t.Fatalf("text in a library that lists it: %+v %v", st, err)
		}
	}
}
