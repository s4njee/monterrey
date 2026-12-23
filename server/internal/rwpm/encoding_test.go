package rwpm

import (
	"archive/zip"
	"bytes"
	"encoding/base64"
	"encoding/json"
	"encoding/xml"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/net/html/charset"
)

func TestEncodings(t *testing.T) {
	data, err := os.ReadFile("../../../design/epub-encodings.json")
	if err != nil {
		t.Fatal(err)
	}
	var shared struct {
		Cases []struct{ Name, Base64, Title string }
	}
	if err := json.Unmarshal(data, &shared); err != nil || len(shared.Cases) == 0 {
		t.Fatalf("no cases: %v", err)
	}
	for _, c := range shared.Cases {
		t.Run(c.Name, func(t *testing.T) {
			doc, err := base64.StdEncoding.DecodeString(c.Base64)
			if err != nil {
				t.Fatal(err)
			}
			text, _ := toUTF8(doc)
			var title string
			if err := xml.Unmarshal(text, &title); err != nil {
				t.Fatalf("%v\n%q", err, text)
			}
			if title != c.Title {
				t.Errorf("got %q, want %q", title, c.Title)
			}
		})
	}
}

// Documents nothing can be made of are left as they are.
func TestEncodingsLeftAlone(t *testing.T) {
	for _, doc := range []string{
		"", "not XML", "<title>\xe9</title>",
		`<?xml version="1.0" encoding="utf-8"?><title>` + "\xe9</title>",
		`<?xml version="1.0" encoding="utf-16"?><title>` + "\xe9</title>",
		`<?xml version="1.0" encoding="x-made-up"?><title>` + "\xe9</title>",
	} {
		if text, changed := toUTF8([]byte(doc)); changed || string(text) != doc {
			t.Errorf("%q became %q", doc, text)
		}
	}
}

// An EPUB whose package document and NCX are in ISO-8859-1 opens, with its accents.
func TestOpenOlderEncoding(t *testing.T) {
	src, err := zip.OpenReader(filepath.Join("..", "..", "..", "desktop", "core", "tests", "fixtures", "epub2-ncx-only.epub"))
	if err != nil {
		t.Fatal(err)
	}
	defer src.Close()
	latin1, _ := charset.Lookup("iso-8859-1")
	var out bytes.Buffer
	zw := zip.NewWriter(&out)
	converted := 0
	for _, f := range src.File {
		r, err := f.Open()
		if err != nil {
			t.Fatal(err)
		}
		data, err := io.ReadAll(r)
		r.Close()
		if err != nil {
			t.Fatal(err)
		}
		if ext := filepath.Ext(f.Name); ext == ".opf" || ext == ".ncx" {
			text := string(data)
			if at := strings.Index(text, "?>"); at >= 0 {
				text = text[at+2:]
			}
			text = strings.ReplaceAll(text, "An EPUB 2 Fixture", "Les Misérables")
			if data, err = latin1.NewEncoder().Bytes([]byte(`<?xml version="1.0" encoding="iso-8859-1"?>` + text)); err != nil {
				t.Fatal(err)
			}
			converted++
		}
		w, err := zw.CreateHeader(&zip.FileHeader{Name: f.Name, Method: f.Method})
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(data); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	if converted != 2 {
		t.Fatalf("%d files converted, want the package document and the NCX", converted)
	}
	file := filepath.Join(t.TempDir(), "older.epub")
	if err := os.WriteFile(file, out.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
	p, err := Open(t.Context(), file)
	if err != nil {
		t.Fatal(err)
	}
	defer p.Close()
	if title := p.Manifest.Metadata.Title(); title != "Les Misérables" {
		t.Errorf("title %q", title)
	}
	if len(p.Manifest.ReadingOrder) == 0 || len(p.Manifest.TableOfContents) == 0 {
		t.Errorf("%d chapters, %d contents entries", len(p.Manifest.ReadingOrder), len(p.Manifest.TableOfContents))
	}
}
