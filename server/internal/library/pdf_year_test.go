package library

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// scannedPDF is a one-page PDF made in 2011, padded to size bytes.
func scannedPDF(size int) []byte {
	var b bytes.Buffer
	b.WriteString("%PDF-1.4\n")
	var at []int
	for i, body := range []string{
		"<</Type/Catalog/Pages 2 0 R>>",
		"<</Type/Pages/Kids[3 0 R]/Count 1>>",
		"<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 300]>>",
		"<</Title(A scan)/CreationDate(D:20110405120000Z)>>",
	} {
		at = append(at, b.Len())
		fmt.Fprintf(&b, "%d 0 obj%s endobj\n", i+1, body)
	}
	xref := b.Len()
	b.WriteString("xref\n0 5\n0000000000 65535 f \n")
	for _, n := range at {
		fmt.Fprintf(&b, "%010d 00000 n \n", n)
	}
	b.WriteString("trailer<</Size 5/Root 1 0 R/Info 4 0 R>>\n")
	end := fmt.Sprintf("\nstartxref\n%d\n%%%%EOF\n", xref)
	b.WriteString("%" + string(bytes.Repeat([]byte("."), size-b.Len()-len(end)-1)))
	b.WriteString(end)
	return b.Bytes()
}

// A free comic from the Manga page keeps the year it was published (B9.5), also when
// it's read again. Any other PDF keeps its own date.
func TestFreeComicPDFYear(t *testing.T) {
	const listed = "Max and Maurice (1898).pdf"
	f := newFixture(t, nil)
	for name, size := range map[string]int{listed: 5538777, "Other/" + listed: 4000, "Report (1898).pdf": 5538777} {
		file := filepath.Join(f.libDir, name)
		if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
			t.Fatal(err)
		}
		// The sizes differ by a byte where the files would otherwise be copies.
		data := scannedPDF(size)
		if name == "Report (1898).pdf" {
			data = append(data, '\n')
		}
		if err := os.WriteFile(file, data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for round := range 2 {
		later := time.Now().Add(time.Duration(round+1) * time.Hour) // so that it's read again
		if err := os.Chtimes(filepath.Join(f.libDir, listed), later, later); err != nil {
			t.Fatal(err)
		}
		if stats, err := f.sc.Scan(context.Background(), f.libID); err != nil || stats.Saved == 0 {
			t.Fatalf("round %d: %+v %v", round, stats, err)
		}
		books := f.books(t)
		for name, want := range map[string]int64{listed: 1898, "Other/" + listed: 2011, "Report (1898).pdf": 2011} {
			if y := books[name].Year; y == nil || *y != want {
				t.Errorf("round %d: %s is from %v, want %d", round, name, y, want)
			}
		}
	}
}
