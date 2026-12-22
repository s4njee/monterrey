package httpapi

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"image"
	"image/png"
	"net/url"
	"os"
	"path/filepath"
	"testing"
)

// A CB7 reads like any comic: its details, its pages and its file, which is the
// 7-Zip as stored or a CBZ for apps that read ZIPs (B8.6).
func TestCB7Comic(t *testing.T) {
	uploads := t.TempDir()
	app := newAppWithUploadDir(t, false, nil, uploads)
	admin := app.setupAdmin()
	data, err := os.ReadFile(filepath.Join("..", "comics", "testdata", "pages.cb7"))
	if err != nil {
		t.Fatal(err)
	}
	res, body := admin.request("POST", "/api/admin/uploads?"+url.Values{"filename": {"Seven.cb7"}}.Encode(),
		bytes.NewReader(data), "application/octet-stream")
	if res.StatusCode != 201 {
		t.Fatalf("upload: %d %s", res.StatusCode, body)
	}
	var created struct{ ID string }
	json.Unmarshal(body, &created)

	var d bookDetail
	admin.json("GET", "/api/books/"+created.ID, nil, 200, &d)
	if d.Format != "cb7" || d.PageCount != 3 || d.Cover == nil || d.Links["pages"] == "" || d.Credits == nil {
		t.Fatalf("detail = %+v %+v", d.bookSummary, d.Links)
	}
	var pages struct{ Pages []struct{ Width, Height int } }
	admin.json("GET", "/api/books/"+created.ID+"/pages", nil, 200, &pages)
	if len(pages.Pages) != 3 || pages.Pages[2].Width != 80 {
		t.Fatalf("pages = %+v", pages)
	}
	for _, path := range []string{"/pages/2", "/pages/2?w=160"} {
		res, img := admin.do("GET", "/api/books/"+created.ID+path, nil)
		if res.StatusCode != 200 || len(img) == 0 {
			t.Fatalf("%s: %d", path, res.StatusCode)
		}
	}

	res, file := admin.do("GET", "/api/books/"+created.ID+"/file", nil)
	if res.StatusCode != 200 || res.Header.Get("Content-Type") != "application/x-cb7" || !bytes.Equal(file, data) {
		t.Fatalf("file: %d %s, %d bytes", res.StatusCode, res.Header.Get("Content-Type"), len(file))
	}
	res, cbz := admin.do("GET", "/api/books/"+created.ID+"/file?as=cbz", nil)
	zr, err := zip.NewReader(bytes.NewReader(cbz), int64(len(cbz)))
	if res.StatusCode != 200 || err != nil {
		t.Fatalf("as CBZ: %d %v", res.StatusCode, err)
	}
	names := map[string]bool{}
	for _, f := range zr.File {
		names[f.Name] = true
	}
	if len(names) != 3 || !names["1.png"] || !names["2.png"] || !names["10.png"] {
		t.Fatalf("as CBZ: %v", names)
	}
}

// JPEG XL and HEIC pages keep their place and are sent as they are, for readers
// that can show them; the server can't convert them (B8.14).
func TestUnconvertedPages(t *testing.T) {
	uploads := t.TempDir()
	app := newAppWithUploadDir(t, false, nil, uploads)
	admin := app.setupAdmin()
	var page bytes.Buffer
	if err := png.Encode(&page, image.NewGray(image.Rect(0, 0, 60, 90))); err != nil {
		t.Fatal(err)
	}
	jxl := []byte{0xff, 0x0a, 0xfa, 0x7f, 0x01, 0x90} // a bare JPEG XL codestream's start
	var archive bytes.Buffer
	zw := zip.NewWriter(&archive)
	for _, p := range []struct {
		name string
		data []byte
	}{{"01.png", page.Bytes()}, {"02.jxl", jxl}, {"03.heic", []byte("not really")}, {"04.png", page.Bytes()}} {
		f, _ := zw.Create(p.name)
		f.Write(p.data)
	}
	zw.Close()
	res, body := admin.request("POST", "/api/admin/uploads?"+url.Values{"filename": {"Formats.cbz"}}.Encode(),
		bytes.NewReader(archive.Bytes()), "application/octet-stream")
	if res.StatusCode != 201 {
		t.Fatalf("upload: %d %s", res.StatusCode, body)
	}
	var created struct{ ID string }
	json.Unmarshal(body, &created)
	var pages struct{ Pages []struct{ Href string } }
	admin.json("GET", "/api/books/"+created.ID+"/pages", nil, 200, &pages)
	if len(pages.Pages) != 4 || pages.Pages[1].Href != "02.jxl" || pages.Pages[2].Href != "03.heic" {
		t.Fatalf("pages = %+v", pages)
	}
	res, img := admin.do("GET", "/api/books/"+created.ID+"/pages/1?w=800", nil)
	if res.StatusCode != 200 || res.Header.Get("Content-Type") != "image/jxl" || !bytes.Equal(img, jxl) {
		t.Fatalf("JPEG XL page: %d %s", res.StatusCode, res.Header.Get("Content-Type"))
	}
	res, _ = admin.do("GET", "/api/books/"+created.ID+"/pages/2", nil)
	if res.StatusCode != 200 || res.Header.Get("Content-Type") != "image/heic" {
		t.Fatalf("HEIC page: %d %s", res.StatusCode, res.Header.Get("Content-Type"))
	}
}
