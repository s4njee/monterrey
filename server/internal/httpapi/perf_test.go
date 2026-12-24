package httpapi

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"log/slog"
	"math/rand/v2"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"testing"
	"time"

	"golang.org/x/sync/errgroup"

	"monterrey/server/internal/library"
	"monterrey/server/internal/store"
)

// madeUpLibrary writes n small books: two EPUBs to each comic, every one its own file with its
// own title and cover, by n/8 authors and in n/10 series, with words words of text each.
func madeUpLibrary(t *testing.T, dir string, n, words int) {
	t.Helper()
	var covers [][]byte
	for c := range 8 {
		img := image.NewRGBA(image.Rect(0, 0, 800, 1200))
		for y := range 1200 {
			for x := range 800 {
				img.SetRGBA(x, y, color.RGBA{uint8(x/4 + c*20), uint8(y/6 + (x*y)%16), uint8(c * 30), 255})
			}
		}
		var buf bytes.Buffer
		if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 80}); err != nil {
			t.Fatal(err)
		}
		covers = append(covers, buf.Bytes())
	}
	vocabulary := make([]string, 20000)
	for i := range vocabulary {
		vocabulary[i] = "w" + strconv.FormatInt(int64(i)*7919, 36)
	}
	write := func(i int) error {
		random := rand.New(rand.NewPCG(uint64(i), 1))
		text := func(count int) string {
			var b strings.Builder
			for k := range count {
				// Squared, so that some words are common, as in a real book.
				f := random.Float64()
				b.WriteString(vocabulary[int(f*f*float64(len(vocabulary)))])
				if k%80 == 79 {
					b.WriteString("</p><p>")
				} else {
					b.WriteByte(' ')
				}
			}
			return b.String()
		}
		folder := filepath.Join(dir, fmt.Sprintf("Series %04d", i/10))
		if err := os.MkdirAll(folder, 0o755); err != nil {
			return err
		}
		title := fmt.Sprintf("%s %s %05d", vocabulary[random.IntN(20000)], vocabulary[random.IntN(20000)], i)
		name := title + ".epub"
		if i%3 == 2 {
			name = fmt.Sprintf("Series %04d %03d.cbz", i/10, i%10+1)
		}
		f, err := os.Create(filepath.Join(folder, name))
		if err != nil {
			return err
		}
		defer f.Close()
		z := zip.NewWriter(f)
		add := func(name string, method uint16, data []byte) {
			w, addErr := z.CreateHeader(&zip.FileHeader{Name: name, Method: method})
			if addErr == nil {
				_, addErr = w.Write(data)
			}
			err = errors.Join(err, addErr)
		}
		cover := covers[i%len(covers)]
		if i%3 == 2 {
			add("001.jpg", zip.Store, cover)
			add("002.jpg", zip.Store, cover)
			add("ComicInfo.xml", zip.Deflate, fmt.Appendf(nil, "<ComicInfo><Title>%s</Title><Series>Series %04d</Series><Number>%d</Number><Writer>Writer %d</Writer><Year>%d</Year></ComicInfo>", title, i/10, i%10+1, i/8, 1940+i%80))
		} else {
			add("mimetype", zip.Store, []byte("application/epub+zip"))
			add("META-INF/container.xml", zip.Deflate, []byte(`<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
			var items, spine, toc strings.Builder
			const chapters = 10
			for c := range chapters {
				fmt.Fprintf(&items, `<item id="c%d" href="c%d.xhtml" media-type="application/xhtml+xml"/>`, c, c)
				fmt.Fprintf(&spine, `<itemref idref="c%d"/>`, c)
				fmt.Fprintf(&toc, `<li><a href="c%d.xhtml">Chapter %d</a></li>`, c, c+1)
				add(fmt.Sprintf("c%d.xhtml", c), zip.Deflate, fmt.Appendf(nil, `<html xmlns="http://www.w3.org/1999/xhtml"><head><title>%d</title></head><body><p>%s</p></body></html>`, c, text(words/chapters)))
			}
			add("nav.xhtml", zip.Deflate, []byte(`<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body><nav epub:type="toc"><ol>`+toc.String()+`</ol></nav></body></html>`))
			add("cover.jpg", zip.Store, cover)
			add("book.opf", zip.Deflate, fmt.Appendf(nil, `<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">urn:made-up:%d</dc:identifier><dc:title>%s</dc:title><dc:creator>Writer %d</dc:creator><dc:language>en</dc:language><dc:description>%s</dc:description><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata><manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="cover" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/>%s</manifest><spine>%s</spine></package>`, i, title, i/8, strings.ReplaceAll(text(60), "</p><p>", " "), items.String(), spine.String()))
		}
		return errors.Join(err, z.Close())
	}
	var group errgroup.Group
	group.SetLimit(runtime.NumCPU())
	for i := range n {
		group.Go(func() error { return write(i) })
	}
	if err := group.Wait(); err != nil {
		t.Fatal(err)
	}
}

// fromEnv is a number from the environment.
func fromEnv(name string, fallback int) int {
	if n, err := strconv.Atoi(os.Getenv(name)); err == nil {
		return n
	}
	return fallback
}

// TestPerformanceBig measures a big library: the first scan, an unchanged rescan and the
// listings (S1.2.1, S1.4.1, B16.11). Opt-in: MONTERREY_PERF=1, with MONTERREY_PERF_BOOKS (5,000)
// and MONTERREY_PERF_WORDS, the length of an EPUB (5,000). The 150 ms a listing may take grows with
// the library past 5,000 books.
func TestPerformanceBig(t *testing.T) {
	if os.Getenv("MONTERREY_PERF") == "" {
		t.Skip("set MONTERREY_PERF=1 to run")
	}
	n := fromEnv("MONTERREY_PERF_BOOKS", 5000)
	ctx := context.Background()
	libDir := t.TempDir()
	madeUpLibrary(t, libDir, n, fromEnv("MONTERREY_PERF_WORDS", 5000))

	st, err := store.Open(ctx, filepath.Join(t.TempDir(), "perf.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	ids, _ := st.SyncLibraries(ctx, []store.EnvLibrary{{Name: "Perf", Root: libDir}})
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	sc := library.NewScanner(st, t.TempDir(), []library.Root{{ID: ids["Perf"], Name: "Perf", Path: libDir}}, log, 0)

	first, err := sc.Scan(ctx, ids["Perf"])
	if err != nil || first.Saved != n {
		errs, _ := st.ScanErrors(ctx)
		for i, e := range errs {
			if i == 3 {
				break
			}
			t.Logf("scan error: %s: %s", e.Path, e.Error)
		}
		t.Fatalf("first scan: %+v %v", first, err)
	}
	again, err := sc.Scan(ctx, ids["Perf"])
	if err != nil || again.Unchanged != n || again.Saved != 0 {
		t.Fatalf("rescan: %+v %v", again, err)
	}
	t.Logf("%d books: listed in %s, read whole in %s; unchanged rescan: %s", n, first.Listed, first.Duration, again.Duration)
	if again.Duration > 30*time.Second {
		t.Errorf("unchanged rescan took %s (target < 30s)", again.Duration)
	}

	srv := httptest.NewServer(New(Options{Logger: log, Store: st, Scanner: sc, DataDir: t.TempDir()}))
	defer srv.Close()
	app := &testApp{t: t, srv: srv, st: st, sc: sc}
	app.setupAdmin()
	dev := app.device("ada", pw)
	limit := 150 * time.Millisecond * time.Duration(max(1, n/5000))
	for _, q := range []string{"/api/books", "/api/books?sort=title", "/api/books?sort=author&limit=200", "/api/books?q=writer", "/api/books?sort=series&limit=200", "/api/series", "/api/home"} {
		dev.do("GET", q, nil) // warm
		start := time.Now()
		const runs = 5
		for range runs {
			if res, body := dev.do("GET", q, nil); res.StatusCode != 200 {
				t.Fatalf("%s: %d %s", q, res.StatusCode, body)
			}
		}
		avg := time.Since(start) / runs
		t.Logf("%-36s %s", q, avg)
		if avg > limit {
			t.Errorf("%s took %s (target < %s)", q, avg, limit)
		}
	}
}
