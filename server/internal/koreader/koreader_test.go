package koreader

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"math"
	"os"
	"path/filepath"
	"testing"
)

type cases struct {
	Digests []struct {
		Size int
		MD5  string
	}
	Documents map[string]string
	Places    []struct {
		Progress, Document string
		Fragment           int
		Progression        float64
	}
	NotPlaces []string
}

func shared(t *testing.T) (c cases) {
	t.Helper()
	data, err := os.ReadFile("../../../design/koreader.json")
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(data, &c); err != nil {
		t.Fatal(err)
	}
	return c
}

func TestDigest(t *testing.T) {
	for _, c := range shared(t).Digests {
		data := make([]byte, c.Size)
		for i := range data {
			data[i] = byte((i*31 + i/1024) % 251)
		}
		if got, err := digest(bytes.NewReader(data)); err != nil || got != c.MD5 {
			t.Errorf("%d bytes: %s, %v, want %s", c.Size, got, err, c.MD5)
		}
	}
}

func TestPlaces(t *testing.T) {
	c := shared(t)
	for _, place := range c.Places {
		p, ok := ParsePointer(place.Progress)
		if !ok || p.Fragment != place.Fragment {
			t.Errorf("%s: fragment %d, %v", place.Progress, p.Fragment, ok)
			continue
		}
		if got := p.Progression(c.Documents[place.Document]); math.Abs(got-place.Progression) > 1e-6 {
			t.Errorf("%s in %s: %v, want %v", place.Progress, place.Document, got, place.Progression)
		}
	}
	for _, progress := range c.NotPlaces {
		if p, ok := ParsePointer(progress); ok {
			t.Errorf("%q was read as %+v", progress, p)
		}
	}
}

func TestPlaceInFile(t *testing.T) {
	file := filepath.Join(t.TempDir(), "book.epub")
	f, err := os.Create(file)
	if err != nil {
		t.Fatal(err)
	}
	z := zip.NewWriter(f)
	for name, body := range map[string]string{
		"META-INF/container.xml": `<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/book.opf"/></rootfiles></container>`,
		"OEBPS/book.opf": `<package xmlns="http://www.idpf.org/2007/opf"><manifest>
			<item id="n" href="notes.xhtml" media-type="application/xhtml+xml"/><item id="i" href="map.svg" media-type="image/svg+xml"/>
			<item id="a" href="text/one%20two.xhtml" media-type="application/xhtml+xml"/></manifest>
			<spine><itemref idref="n" linear="no"/><itemref idref="i"/><itemref idref="a"/></spine></package>`,
		"OEBPS/notes.xhtml":        `<html><body><p>Notes</p></body></html>`,
		"OEBPS/text/one two.xhtml": `<html><body><p>abcd</p><p>efgh</p></body></html>`,
	} {
		w, err := z.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		_, _ = w.Write([]byte(body))
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	f.Close()
	p, _ := ParsePointer("/body/DocFragment[2]/body/p[2]/text().0")
	href, progression, err := Place(file, p)
	if err != nil || href != "OEBPS/text/one two.xhtml" || progression != 0.5 {
		t.Fatalf("%q %v %v", href, progression, err)
	}
	if _, _, err := Place(file, Pointer{Fragment: 3}); err == nil {
		t.Fatal("a page past the end was found")
	}
}
