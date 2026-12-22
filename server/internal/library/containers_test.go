package library

import (
	"archive/tar"
	"context"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"monterrey/server/internal/comics"
	"monterrey/server/internal/store"
)

func comicsTestdata(t *testing.T, name string) string {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	return filepath.Join(filepath.Dir(file), "../comics/testdata", name)
}

func copyInto(t *testing.T, src, dst string) {
	t.Helper()
	data, err := os.ReadFile(src)
	if err != nil {
		t.Fatal(err)
	}
	os.MkdirAll(filepath.Dir(dst), 0o755)
	if err := os.WriteFile(dst, data, 0o644); err != nil {
		t.Fatal(err)
	}
}

// CB7, CBT and folders of images are comics; split archives are read from their
// first part; an archive behind a password says so (B8.6).
func TestComicContainers(t *testing.T) {
	ctx := context.Background()
	f := newFixture(t, nil)
	lib := f.libDir
	copyInto(t, comicsTestdata(t, "pages.cb7"), filepath.Join(lib, "Seven.cb7"))
	copyInto(t, comicsTestdata(t, "split.part1.cbr"), filepath.Join(lib, "Split.part1.cbr"))
	copyInto(t, comicsTestdata(t, "split.part2.cbr"), filepath.Join(lib, "Split.part2.cbr"))
	copyInto(t, comicsTestdata(t, "password.cbz"), filepath.Join(lib, "Locked.cbz"))

	// A CBT and a folder made from a sample comic's pages.
	writeCBZ(t, filepath.Join(lib, "source.tmp"), "1.png", "2.png", "3.png")
	var pages [][2]string
	err := comics.Walk(filepath.Join(lib, "source.tmp"), func(name string, r io.Reader) error {
		data, err := io.ReadAll(r)
		pages = append(pages, [2]string{name, string(data)})
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	os.Remove(filepath.Join(lib, "source.tmp"))
	tf, _ := os.Create(filepath.Join(lib, "Tarred.cbt"))
	tw := tar.NewWriter(tf)
	for _, p := range pages {
		tw.WriteHeader(&tar.Header{Name: p[0], Size: int64(len(p[1])), Mode: 0o644, Typeflag: tar.TypeReg})
		tw.Write([]byte(p[1]))
		copyBytes(t, filepath.Join(lib, "Folder Comic 001", p[0]), p[1])
	}
	tw.Close()
	tf.Close()
	// Cover art beside books isn't a comic; nor are the books beside it.
	copyBytes(t, filepath.Join(lib, "Series", "cover.png"), pages[0][1])
	copyBytes(t, filepath.Join(lib, "Series", "folder.png"), pages[1][1])
	writeCBZ(t, filepath.Join(lib, "Series", "Series 001.cbz"), "1.png", "2.png")

	// A Books library reads none of the folders.
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	books := f.books(t)
	if _, ok := books["Folder Comic 001"]; ok {
		t.Fatal("a Books library read a folder of images")
	}

	// A Comics library does.
	root, _ := f.sc.Root(f.libID)
	if err := f.sc.Update(root.WithKind(store.KindComics), func() error { return nil }); err != nil {
		t.Fatal(err)
	}
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	books = f.books(t)
	want := map[string]string{
		"Seven.cb7": "cb7", "Tarred.cbt": "cbt", "Folder Comic 001": "images",
		"Split.part1.cbr": "cbr", "Series/Series 001.cbz": "cbz",
	}
	for rel, format := range want {
		b, ok := books[rel]
		if !ok || b.Format != format || b.PageCount < 2 || !b.HasCover {
			t.Errorf("%s: %+v (listed %v)", rel, b.Book, ok)
		}
	}
	if len(books) != len(want) {
		var got []string
		for rel := range books {
			got = append(got, rel)
		}
		t.Errorf("books %v, want %d", got, len(want))
	}
	if b := books["Seven.cb7"]; b.Title != "Seven" || len(b.Credits.Writers) != 1 {
		t.Errorf("the CB7's ComicInfo: %q %+v", b.Title, b.Credits)
	}

	errs, _ := f.st.ScanErrors(ctx)
	if len(errs) != 1 || errs[0].Path != "Locked.cbz" || !strings.Contains(errs[0].Error, "password") {
		t.Errorf("scan errors %+v", errs)
	}

	// The folder's pages change: it's read again, and keeps its id.
	id := books["Folder Comic 001"].ID
	copyBytes(t, filepath.Join(lib, "Folder Comic 001", "4.png"), pages[0][1])
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	if b := f.books(t)["Folder Comic 001"]; b.ID != id || b.PageCount != 4 {
		t.Errorf("after a page was added: id kept %v, %d pages", b.ID == id, b.PageCount)
	}
}

func copyBytes(t *testing.T, file, data string) {
	t.Helper()
	os.MkdirAll(filepath.Dir(file), 0o755)
	if err := os.WriteFile(file, []byte(data), 0o644); err != nil {
		t.Fatal(err)
	}
}
