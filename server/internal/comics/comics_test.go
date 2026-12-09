package comics

import (
	"io"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func sample(t *testing.T, rel string) string {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	p := filepath.Join(filepath.Dir(file), "../../../tools/sample-library/books", rel)
	if _, err := os.Stat(p); err != nil {
		t.Skip("sample library not built; run `make sample-library`")
	}
	return p
}

func TestNaturalLess(t *testing.T) {
	ordered := []string{"a/1.jpg", "a/2.jpg", "a/3.jpg", "a/10.jpg", "a/11.jpg", "b/Page 001.png", "b/page 2.png"}
	for i := 0; i+1 < len(ordered); i++ {
		if !NaturalLess(ordered[i], ordered[i+1]) || NaturalLess(ordered[i+1], ordered[i]) {
			t.Errorf("%q should sort before %q", ordered[i], ordered[i+1])
		}
	}
}

func TestNestedJunkAndNaturalOrder(t *testing.T) {
	a, err := Open(sample(t, "Comics/Sample Series/Sample Series 002.cbz"))
	if err != nil {
		t.Fatal(err) // go-toolkit panics on this archive (Thumbs.db)
	}
	defer a.Close()
	var got []string
	for _, p := range a.Pages {
		got = append(got, filepath.Base(p.Name))
	}
	want := []string{"1.jpg", "2.jpg", "3.jpg", "10.jpg", "11.jpg"}
	if len(got) != len(want) {
		t.Fatalf("pages = %v", got)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("order = %v, want %v", got, want)
		}
	}
	if a.Info != nil {
		t.Error("no ComicInfo expected")
	}
}

func TestComicInfoSpreadAndFormats(t *testing.T) {
	a, err := Open(sample(t, "Comics/Sample Series/Sample Series 001.cbz"))
	if err != nil {
		t.Fatal(err)
	}
	defer a.Close()
	if len(a.Pages) != 8 {
		t.Fatalf("pages = %d", len(a.Pages))
	}
	if a.Info == nil || a.Info.Series != "Sample Series" || a.Info.Number != "1" || a.Info.Writer != "Ada Fixture" {
		t.Fatalf("info = %+v", a.Info)
	}
	for i, p := range a.Pages {
		if p.Width == 0 {
			t.Errorf("page %d (%s) has no dimensions", i, p.Name)
		}
		if p.Spread() != (i == 4) {
			t.Errorf("page %d spread = %v", i, p.Spread())
		}
	}
	rc, p, err := a.OpenPage(2) // webp
	if err != nil {
		t.Fatal(err)
	}
	n, _ := io.Copy(io.Discard, rc)
	rc.Close()
	if n != p.Size {
		t.Fatalf("read %d bytes, want %d", n, p.Size)
	}
}

func TestManga(t *testing.T) {
	a, err := Open(sample(t, "Comics/manga-rtl.cbz"))
	if err != nil {
		t.Fatal(err)
	}
	defer a.Close()
	if !a.Info.RightToLeft() {
		t.Fatal("expected right-to-left")
	}
}

// Older cases from before names were read by ParseName (design/comic-names.json).
func TestParseNameSimple(t *testing.T) {
	cases := map[string][2]string{
		"Sample Series 012.cbz": {"Sample Series", "12"},
		"Saga #3.cbz":           {"Saga", "3"},
		"Oneshot.cbz":           {"", ""},
		"2000AD.cbz":            {"", ""},
	}
	for in, want := range cases {
		n := ParseName(in)
		if n.Series != want[0] || n.Number != want[1] {
			t.Errorf("%s: got (%q, %q), want %v", in, n.Series, n.Number, want)
		}
	}
}
