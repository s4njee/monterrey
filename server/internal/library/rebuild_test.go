package library

import (
	"archive/zip"
	"bytes"
	"context"
	"image"
	"image/color"
	"image/png"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"testing"
	"time"

	"monterrey/server/internal/store"
	"monterrey/server/internal/tasks"
)

// comicsFixture is a library of small comics made here, so it needs no sample books.
func comicsFixture(t *testing.T, names ...string) *fixture {
	t.Helper()
	ctx := context.Background()
	libDir, dataDir := t.TempDir(), t.TempDir()
	for i, name := range names {
		writeShaded(t, filepath.Join(libDir, name), uint8(60*i))
	}
	st, err := store.Open(ctx, ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	ids, err := st.SyncLibraries(ctx, []store.EnvLibrary{{Name: "Test", Root: libDir, Kind: store.KindComics}})
	if err != nil {
		t.Fatal(err)
	}
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	root := Root{ID: ids["Test"], Name: "Test", Path: libDir}.WithOptions(store.DefaultLibraryOptions()).WithKind(store.KindComics)
	sc := NewScanner(st, dataDir, []Root{root}, log, 24*time.Hour)
	sc.Tasks = tasks.New(st, log)
	return &fixture{st: st, sc: sc, libID: ids["Test"], libDir: libDir, dataDir: dataDir}
}

func writeShaded(t *testing.T, path string, shade uint8) {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 60, 90))
	for i := range img.Pix {
		img.Pix[i] = shade
	}
	img.Set(1, 1, color.White)
	var page, file bytes.Buffer
	if err := png.Encode(&page, img); err != nil {
		t.Fatal(err)
	}
	z := zip.NewWriter(&file)
	w, err := z.Create("001.png")
	if err != nil {
		t.Fatal(err)
	}
	_, _ = w.Write(page.Bytes())
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, file.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestRebuildCovers(t *testing.T) {
	f := comicsFixture(t, "Lost 001.cbz", "Chosen 001.cbz", "Same 001.cbz", "Gone 001.cbz")
	ctx := context.Background()
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	before := f.books(t)
	cover := func(name string) string { return CoverPath(f.dataDir, before[name].ID, "md") }
	if err := os.Remove(cover("Lost 001.cbz")); err != nil {
		t.Fatal(err)
	}
	lost := before["Lost 001.cbz"].Book
	var picture bytes.Buffer
	_ = png.Encode(&picture, image.NewGray(image.Rect(0, 0, 50, 50)))
	chosen := before["Chosen 001.cbz"].Book
	if err := f.sc.SetCover(ctx, chosen, picture.Bytes(), "upload"); err != nil {
		t.Fatal(err)
	}
	mine, _ := os.ReadFile(cover("Chosen 001.cbz"))
	if err := os.Remove(filepath.Join(f.libDir, "Gone 001.cbz")); err != nil {
		t.Fatal(err)
	}

	var done, total int
	err := f.sc.RebuildCovers(ctx, func(d, n int) { done, total = d, n })
	if err == nil {
		t.Error("the file that's gone wasn't reported")
	}
	if done != 3 || total != 3 { // the chosen cover isn't counted
		t.Errorf("reported %d of %d", done, total)
	}
	if _, err := os.Stat(cover("Lost 001.cbz")); err != nil {
		t.Errorf("the lost cover wasn't made again: %v", err)
	}
	if now, _ := os.ReadFile(cover("Chosen 001.cbz")); !bytes.Equal(now, mine) {
		t.Error("the cover an admin chose was replaced")
	}
	if _, err := os.Stat(cover("Gone 001.cbz")); err != nil {
		t.Errorf("the cover of a file that can't be read is gone: %v", err)
	}
	after := f.books(t)
	if after["Lost 001.cbz"].UpdatedAt <= lost.UpdatedAt {
		t.Error("clients aren't told of the new cover")
	}
	if after["Same 001.cbz"].UpdatedAt != before["Same 001.cbz"].UpdatedAt {
		t.Error("a cover that's the same was announced as new")
	}
}

func TestLibrariesScanAtTheirOwnInterval(t *testing.T) {
	old := checkEvery
	checkEvery = 20 * time.Millisecond
	t.Cleanup(func() { checkEvery = old })
	f := comicsFixture(t, "One 001.cbz")
	f.sc.SetScanEvery(f.libID, 0)
	ctx, stop := context.WithCancel(context.Background())
	ended := make(chan struct{})
	go func() { f.sc.Run(ctx, false, time.Hour); close(ended) }()
	defer func() { stop(); <-ended }()

	found := func(within time.Duration) bool {
		for end := time.Now().Add(within); time.Now().Before(end); time.Sleep(20 * time.Millisecond) {
			if len(f.books(t)) == 2 {
				return true
			}
		}
		return false
	}
	for end := time.Now().Add(10 * time.Second); len(f.books(t)) != 1; time.Sleep(10 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("the first scan didn't happen")
		}
	}
	writeShaded(t, filepath.Join(f.libDir, "Two 001.cbz"), 9)
	if _, ok := f.sc.NextScan(f.libID); ok || found(200*time.Millisecond) {
		t.Fatal("a library that's never scanned by itself was")
	}
	f.sc.SetScanEvery(f.libID, -1)
	if next, ok := f.sc.NextScan(f.libID); !ok || time.Until(next) < 59*time.Minute || found(200*time.Millisecond) {
		t.Fatalf("next = %v, %v; want the server's interval", next, ok)
	}
	f.sc.SetScanEvery(f.libID, 50*time.Millisecond)
	if !found(10 * time.Second) {
		t.Fatal("the library's own interval wasn't kept")
	}
	last, _ := f.sc.Tasks.Last(ctx)
	if last[tasks.Scan(f.libID)].StartedAt == 0 {
		t.Error("scans aren't recorded")
	}
}
