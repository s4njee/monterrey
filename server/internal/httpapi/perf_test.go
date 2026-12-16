package httpapi

import (
	"context"
	"fmt"
	"io"
	"log/slog"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"monterrey/server/internal/library"
	"monterrey/server/internal/store"
)

// TestPerformance5000 checks the M1 targets on a 5,000-book library:
// an unchanged rescan in < 30 s (S1.2.1) and /api/books in < 150 ms (S1.4.1).
// Hard links to one small EPUB keep it cheap. Opt-in: MONTERREY_PERF=1.
func TestPerformance5000(t *testing.T) {
	if os.Getenv("MONTERREY_PERF") == "" {
		t.Skip("set MONTERREY_PERF=1 to run")
	}
	const n = 5000
	ctx := context.Background()
	libDir := t.TempDir()
	src := filepath.Join(libDir, "source.epub")
	data, err := os.ReadFile(filepath.Join(sampleDir(t), "Books/Fixtures/no-cover.epub"))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(src, data, 0o644); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < n-1; i++ {
		dir := filepath.Join(libDir, fmt.Sprintf("shelf-%02d", i%50))
		_ = os.MkdirAll(dir, 0o755)
		if err := os.Link(src, filepath.Join(dir, fmt.Sprintf("book-%04d.epub", i))); err != nil {
			t.Fatal(err)
		}
	}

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
	t.Logf("first scan (parse %d books): %s; unchanged rescan: %s", n, first.Duration, again.Duration)
	if again.Duration > 30*time.Second {
		t.Errorf("unchanged rescan took %s (target < 30s)", again.Duration)
	}

	srv := httptest.NewServer(New(Options{Logger: log, Store: st, Scanner: sc, DataDir: t.TempDir()}))
	defer srv.Close()
	app := &testApp{t: t, srv: srv, st: st, sc: sc}
	app.setupAdmin()
	dev := app.device("ada", pw)
	for _, q := range []string{"/api/books", "/api/books?sort=title", "/api/books?sort=author&limit=200", "/api/books?q=fixture", "/api/home"} {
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
		if avg > 150*time.Millisecond {
			t.Errorf("%s took %s (target < 150ms)", q, avg)
		}
	}
}
