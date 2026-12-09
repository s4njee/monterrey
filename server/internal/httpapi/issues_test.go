package httpapi

import (
	"archive/zip"
	"bytes"
	"context"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// An archive of several issues is a book per issue, and each issue's file is a CBZ
// of its own pages (backlog-comics C2.1).
func TestComicIssues(t *testing.T) {
	app := newApp(t, true, nil)
	app.setupAdmin()
	dev := app.device("ada", pw)
	root := app.sc.Roots()[0]

	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, name := range []string{
		"X-Factor v1/198602 X-Factor v1 001/01.png", "X-Factor v1/198602 X-Factor v1 001/02.png",
		"X-Factor v1/198603 X-Factor v1 002/01.png",
	} {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if err := png.Encode(w, image.NewGray(image.Rect(0, 0, 20, 30))); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root.Path, "Comics", "X-Factor.cbz"), buf.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}

	var list struct {
		Items []struct {
			summary
			Year, Month int
		}
	}
	dev.json("GET", "/api/books?q=X-Factor&sort=title", nil, 200, &list)
	if len(list.Items) != 2 || list.Items[0].Title != "X-Factor v1 #1" || list.Items[0].PageCount != 2 ||
		list.Items[0].Year != 1986 || list.Items[0].Month != 2 || list.Items[1].Month != 3 {
		t.Fatalf("list = %+v", list.Items)
	}
	id := list.Items[0].ID

	var detail struct {
		File struct {
			Name string
			Size int64
		}
	}
	dev.json("GET", "/api/books/"+id, nil, 200, &detail)
	if detail.File.Name != "198602 X-Factor v1 001.cbz" || detail.File.Size == 0 || detail.File.Size >= int64(buf.Len()) {
		t.Fatalf("file = %+v", detail.File)
	}

	res, packed := dev.do("GET", "/api/books/"+id+"/file", nil)
	if res.StatusCode != 200 || !strings.Contains(res.Header.Get("Content-Disposition"), "198602 X-Factor v1 001.cbz") {
		t.Fatalf("file: %d %s", res.StatusCode, res.Header.Get("Content-Disposition"))
	}
	zr, err := zip.NewReader(bytes.NewReader(packed), int64(len(packed)))
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, f := range zr.File {
		names = append(names, f.Name)
	}
	if !slices.Equal(names, []string{"X-Factor v1/198602 X-Factor v1 001/01.png", "X-Factor v1/198602 X-Factor v1 001/02.png"}) {
		t.Fatalf("zip entries = %v", names)
	}
}
