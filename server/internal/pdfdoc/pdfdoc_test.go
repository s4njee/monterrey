package pdfdoc

import (
	"bytes"
	"context"
	"image/jpeg"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

func fixture(t *testing.T, name string) string {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	p := filepath.Join(filepath.Dir(file), "../../../tools/sample-library/books/Books/Fixtures", name)
	if _, err := os.Stat(p); err != nil {
		t.Skip("sample library not built; run `make sample-library`")
	}
	return p
}

func TestInspect(t *testing.T) {
	CacheDir = t.TempDir()
	start := time.Now()
	info, err := Inspect(context.Background(), fixture(t, "field-guide.pdf"))
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("first PDF (starts PDFium): %v", time.Since(start))
	if info.Title != "A Small Field Guide" || info.Author != "Ada Fixture" || info.Year != 2019 || info.Pages != 12 ||
		info.Subject == "" {
		t.Fatalf("info = %+v", info)
	}
	if len(info.Outline) != 4 || info.Outline[1].Title != "Part One" || info.Outline[1].Page != 2 ||
		len(info.Outline[1].Children) != 2 || info.Outline[1].Children[1].Page != 5 || info.Outline[3].Page != 12 {
		t.Fatalf("outline = %+v", info.Outline)
	}
	img, err := jpeg.Decode(bytes.NewReader(info.Cover))
	if err != nil {
		t.Fatalf("cover: %v", err)
	}
	if b := img.Bounds(); b.Dx() != CoverWidth || b.Dy() != CoverWidth*3/2 {
		t.Fatalf("cover is %v", b)
	}
	// The cover is the first page: mostly the rust background.
	if r, g, bl, _ := img.At(10, 10).RGBA(); r>>8 < 150 || g>>8 > 110 || bl>>8 > 80 {
		t.Fatalf("cover corner colour = %d %d %d", r>>8, g>>8, bl>>8)
	}

	start = time.Now()
	if _, err := Inspect(context.Background(), fixture(t, "untitled.pdf")); err != nil {
		t.Fatal(err)
	}
	t.Logf("second PDF: %v", time.Since(start))
}

func TestInspectRejectsNonPDF(t *testing.T) {
	bad := filepath.Join(t.TempDir(), "bad.pdf")
	_ = os.WriteFile(bad, []byte("not a pdf at all"), 0o644)
	if _, err := Inspect(context.Background(), bad); err == nil {
		t.Fatal("a non-PDF was accepted")
	}
}

func TestPDFYear(t *testing.T) {
	for in, want := range map[string]int{"D:20190314120000Z": 2019, "2001": 2001, "D:": 0, "garbage": 0, "": 0} {
		if got := pdfYear(in); got != want {
			t.Errorf("pdfYear(%q) = %d, want %d", in, got, want)
		}
	}
}

// labels.pdf (made with Ghostscript) numbers its pages i, ii, 1, 2, A-1.
func TestInspectPageLabels(t *testing.T) {
	CacheDir = t.TempDir()
	info, err := Inspect(context.Background(), filepath.Join("testdata", "labels.pdf"))
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"i", "ii", "1", "2", "A-1"}
	if len(info.Labels) != len(want) {
		t.Fatalf("labels = %q, want %q", info.Labels, want)
	}
	for i := range want {
		if info.Labels[i] != want[i] {
			t.Fatalf("labels = %q, want %q", info.Labels, want)
		}
	}
	plain, err := Inspect(context.Background(), filepath.Join("..", "httpapi", "testdata", "opds", "scanned.pdf"))
	if err != nil {
		t.Fatal(err)
	}
	if plain.Labels != nil {
		t.Fatalf("a PDF without page labels has %q", plain.Labels)
	}
}

// A page drawn for the app's thumbnails keeps its shape at the width asked for (B8.3).
func TestRenderPage(t *testing.T) {
	file := fixture(t, "field-guide.pdf")
	data, err := RenderPage(context.Background(), file, 4, 160)
	if err != nil {
		t.Fatal(err)
	}
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	size := img.Bounds().Size()
	if size.X != 160 || size.Y < 180 || size.Y > 260 {
		t.Fatalf("page 5 drawn %v", size)
	}
	if _, err := RenderPage(context.Background(), file, 40, 160); err == nil {
		t.Fatal("a page past the end was drawn")
	}
}
