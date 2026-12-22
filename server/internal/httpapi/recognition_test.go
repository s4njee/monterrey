package httpapi

import (
	"bytes"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/recognize"
	"monterrey/server/internal/store"
)

// scan makes a PDF of blank pages, which have no text, as a scan has none.
func scan(pages int) []byte {
	var out bytes.Buffer
	var at []int
	object := func(body string) {
		at = append(at, out.Len())
		fmt.Fprintf(&out, "%d 0 obj\n%s\nendobj\n", len(at), body)
	}
	out.WriteString("%PDF-1.4\n")
	object("<< /Type /Catalog /Pages 2 0 R >>")
	kids := ""
	for i := range pages {
		kids += fmt.Sprintf("%d 0 R ", i+3)
	}
	object(fmt.Sprintf("<< /Type /Pages /Kids [%s] /Count %d >>", kids, pages))
	for range pages {
		object("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] >>")
	}
	start := out.Len()
	fmt.Fprintf(&out, "xref\n0 %d\n0000000000 65535 f \n", len(at)+1)
	for _, offset := range at {
		fmt.Fprintf(&out, "%010d 00000 n \n", offset)
	}
	fmt.Fprintf(&out, "trailer << /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(at)+1, start)
	return out.Bytes()
}

type recognitionState struct {
	Available bool
	Languages []string
	State     string
	Page      int
	Pages     int
	Found     int
	Language  string
}

// TestRecognition reads a scan's text with a stand-in for Tesseract: it becomes
// searchable, is served page by page, survives a rescan, can be stopped and
// gone on with, and is deleted without touching the file (B6.8).
func TestRecognition(t *testing.T) {
	if _, err := exec.LookPath("sh"); err != nil {
		t.Skip("needs a shell")
	}
	tools := t.TempDir()
	program, slow, count := filepath.Join(tools, "tesseract"), filepath.Join(tools, "slow"), filepath.Join(tools, "count")
	script := fmt.Sprintf(`#!/bin/sh
if [ "$1" = --list-langs ]; then printf 'List of available languages (3):\ndeu\neng\nosd\n'; exit; fi
cat > /dev/null
echo x >> '%[2]s'
n=$(wc -l < '%[2]s' | tr -d ' ')
if [ -e '%[1]s' ] && [ "$n" -gt 1 ]; then exec sleep 60; fi
printf 'The lighthouse on scan %%s was\nlit at dusk.\n\f' "$n"
`, slow, count)
	if err := os.WriteFile(program, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(slow, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	uploads := t.TempDir()
	var st *store.Store
	app := newAppWithUploadDir(t, false, nil, uploads, func(o *Options) {
		st = o.Store
		o.Recognizer = recognize.New(o.Store, o.Scanner, program, o.Logger)
		go o.Recognizer.Run(t.Context())
	})
	admin := app.setupAdmin()
	data := scan(3)
	var book struct{ ID string }
	res, body := admin.request("POST", "/api/admin/uploads?"+url.Values{"filename": {"Scan.pdf"}}.Encode(), bytes.NewReader(data), "application/octet-stream")
	if res.StatusCode != 201 {
		t.Fatalf("upload: %d %s", res.StatusCode, body)
	}
	decode(t, body, &book)
	at, run := "/api/books/"+book.ID, "/api/admin/books/"+book.ID+"/recognition"

	state := func() (s recognitionState) {
		t.Helper()
		admin.json("GET", at+"/recognition", nil, 200, &s)
		return s
	}
	until := func(what string, ok func(recognitionState) bool) recognitionState {
		t.Helper()
		for end := time.Now().Add(20 * time.Second); ; time.Sleep(20 * time.Millisecond) {
			s := state()
			if ok(s) {
				return s
			}
			if time.Now().After(end) {
				t.Fatalf("%s: %+v", what, s)
			}
		}
	}
	matches := func() int {
		t.Helper()
		var found struct{ Results []any }
		admin.json("GET", at+"/search?q=lighthouse", nil, 200, &found)
		return len(found.Results)
	}
	if s := state(); !s.Available || s.State != "none" || s.Pages != 3 || len(s.Languages) != 2 {
		t.Fatalf("before: %+v", s)
	}
	var page struct{ Text, Source string }
	admin.json("GET", at+"/text/1", nil, 200, &page)
	if page.Text != "" || page.Source != "none" {
		t.Fatalf("a scan's page: %+v", page)
	}
	admin.json("POST", run, map[string]string{"language": "fra"}, 400, nil)

	// Stopped on its second page, it keeps the first.
	admin.json("POST", run, map[string]string{}, 200, nil)
	until("the first page", func(s recognitionState) bool { return s.Page == 1 })
	admin.json("POST", run+"/stop", nil, 200, nil)
	if s := state(); s.State != "stopped" || s.Found != 1 || s.Language != "eng" {
		t.Fatalf("stopped: %+v", s)
	}
	if n := matches(); n != 1 {
		t.Fatalf("%d pages found after stopping", n)
	}
	// It goes on from there.
	if err := os.Remove(slow); err != nil {
		t.Fatal(err)
	}
	admin.json("POST", run, map[string]string{}, 200, nil)
	if s := until("the end", func(s recognitionState) bool { return s.State == "done" }); s.Found != 3 || s.Page != 3 {
		t.Fatalf("done: %+v", s)
	}
	admin.json("GET", at+"/text/1", nil, 200, &page)
	if page.Source != "recognised" || page.Text != "The lighthouse on scan 1 was\nlit at dusk." {
		t.Fatalf("page 1: %+v", page)
	}
	admin.json("GET", at+"/text/4", nil, 404, nil)

	// Read again after a rescan of the same file, the text stays.
	b, err := st.Book(t.Context(), book.ID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := st.SaveIndexedBook(t.Context(), b, nil); err != nil {
		t.Fatal(err)
	}
	if n := matches(); n != 3 {
		t.Fatalf("%d pages found after a rescan", n)
	}

	reader := app.device("ada", pw)
	reader.json("GET", at+"/text/2", nil, 200, &page)
	admin.json("DELETE", run, nil, 200, nil)
	if s := state(); s.State != "none" || s.Found != 0 || matches() != 0 {
		t.Fatalf("deleted: %+v, %d found", s, matches())
	}
	file, err := os.ReadFile(filepath.Join(uploads, "Scan.pdf"))
	if err != nil || !bytes.Equal(file, data) {
		t.Fatalf("the file changed: %v", err)
	}
	if strings.Contains(string(file), "lighthouse") {
		t.Fatal("text in the file")
	}
}
