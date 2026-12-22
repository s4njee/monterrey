package convert

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Calibre 7.6 on Python 3.12 (Ubuntu 24.04) fails at EPUB 3, whatever the book.
func TestOlderCalibreMakesEPUB2(t *testing.T) {
	dir := t.TempDir()
	program, book := filepath.Join(dir, "ebook-convert"), filepath.Join(dir, "Tale.fb2")
	script := `#!/bin/sh
case "$*" in *--epub-version=3*) echo "in upgrade_to_epub3"; echo "TypeError: bytes found"; exit 1;; esac
echo made > "$2"
`
	if err := os.WriteFile(program, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(book, []byte("<FictionBook/>"), 0o644); err != nil {
		t.Fatal(err)
	}
	out, err := New(filepath.Join(dir, "converted"), program).EPUB(t.Context(), book, "fp")
	if err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(out); !strings.Contains(string(data), "made") {
		t.Fatalf("the EPUB holds %q", data)
	}
}
