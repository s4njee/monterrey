package rwpm

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

// A book with recorded narration (B15.6): each chapter links to its own SMIL file, and a part of a
// recording can be asked for, whether the EPUB has it compressed or not.
func TestNarratedBook(t *testing.T) {
	sound := make([]byte, 3<<20)
	for i := range sound {
		sound[i] = byte(i * 31 >> 3)
	}
	file := filepath.Join(t.TempDir(), "narrated.epub")
	f, err := os.Create(file)
	if err != nil {
		t.Fatal(err)
	}
	z := zip.NewWriter(f)
	for _, e := range []struct {
		name string
		how  uint16
		data []byte
	}{
		{"mimetype", zip.Store, []byte("application/epub+zip")},
		{"META-INF/container.xml", zip.Deflate, []byte(`<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`)},
		{"OEBPS/book.opf", zip.Deflate, []byte(`<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">n</dc:identifier><dc:title>Narrated</dc:title><dc:language>en</dc:language></metadata><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml" media-overlay="s"/><item id="s" href="a.smil" media-type="application/smil+xml"/><item id="m" href="stored.mp3" media-type="audio/mpeg"/><item id="n" href="packed.mp3" media-type="audio/mpeg"/></manifest><spine><itemref idref="a"/></spine></package>`)},
		{"OEBPS/a.xhtml", zip.Deflate, []byte(`<html xmlns="http://www.w3.org/1999/xhtml"><head><title>a</title></head><body><p id="p1">One.</p></body></html>`)},
		{"OEBPS/a.smil", zip.Deflate, []byte(`<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0"><body><par><text src="a.xhtml#p1"/><audio src="stored.mp3"/></par></body></smil>`)},
		{"OEBPS/stored.mp3", zip.Store, sound},
		{"OEBPS/packed.mp3", zip.Deflate, sound},
	} {
		w, err := z.CreateHeader(&zip.FileHeader{Name: e.name, Method: e.how})
		if err == nil {
			_, err = w.Write(e.data)
		}
		if err != nil {
			t.Fatal(err)
		}
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	f.Close()

	p, err := Open(t.Context(), file)
	if err != nil {
		t.Fatal(err)
	}
	defer p.Close()
	rec := httptest.NewRecorder()
	ServeManifest(rec, httptest.NewRequest("GET", "/manifest.json", nil), p, "http://cafe/pub/manifest.json")
	var man struct {
		ReadingOrder []struct {
			Alternate []struct{ Href, Type string }
		}
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &man); err != nil {
		t.Fatal(err)
	}
	if len(man.ReadingOrder) != 1 || len(man.ReadingOrder[0].Alternate) != 1 ||
		man.ReadingOrder[0].Alternate[0].Href != "OEBPS/a.smil" || man.ReadingOrder[0].Alternate[0].Type != "application/smil+xml" {
		t.Fatalf("manifest: %s", rec.Body)
	}
	for _, name := range []string{"stored.mp3", "packed.mp3"} {
		get := func(part string) *httptest.ResponseRecorder {
			r := httptest.NewRequest("GET", "/"+name, nil)
			if part != "" {
				r.Header.Set("Range", part)
			}
			rec := httptest.NewRecorder()
			ServeResource(rec, r, p, "OEBPS/"+name)
			return rec
		}
		if got := get(""); got.Code != http.StatusOK || !bytes.Equal(got.Body.Bytes(), sound) || got.Header().Get("Content-Type") != "audio/mpeg" {
			t.Errorf("%s: %d, %d bytes, %q", name, got.Code, got.Body.Len(), got.Header().Get("Content-Type"))
		}
		if got := get("bytes=2000000-2099999"); got.Code != http.StatusPartialContent || !bytes.Equal(got.Body.Bytes(), sound[2_000_000:2_100_000]) {
			t.Errorf("%s: a part: %d, %d bytes", name, got.Code, got.Body.Len())
		}
		if got := get("bytes=-5"); got.Code != http.StatusPartialContent || !bytes.Equal(got.Body.Bytes(), sound[len(sound)-5:]) {
			t.Errorf("%s: the end: %d, %d bytes", name, got.Code, got.Body.Len())
		}
	}
}
