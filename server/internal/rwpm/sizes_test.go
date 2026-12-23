package rwpm

import (
	"archive/zip"
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestOpenRefusesFilesThatUnpackTooLarge(t *testing.T) {
	for name, size := range map[string]uint64{"a.xhtml": maxText + 1, "picture.jpg": MaxResource + 1, "x.bin": 1 << 40} {
		file := filepath.Join(t.TempDir(), "book.epub")
		f, err := os.Create(file)
		if err != nil {
			t.Fatal(err)
		}
		z := zip.NewWriter(f)
		w, err := z.CreateRaw(&zip.FileHeader{Name: name, Method: zip.Deflate, CompressedSize64: 2, UncompressedSize64: size})
		if err != nil {
			t.Fatal(err)
		}
		_, _ = w.Write([]byte{3, 0})
		z.Close()
		f.Close()
		if _, err := Open(context.Background(), file); !errors.Is(err, ErrTooLarge) {
			t.Errorf("%s of %d bytes: %v", name, size, err)
		}
	}
}
