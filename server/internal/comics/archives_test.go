package comics

import (
	"archive/zip"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"testing"
	"time"
)

func writeZIP(t *testing.T, file string, entries [][2]string) {
	t.Helper()
	f, err := os.Create(file)
	if err != nil {
		t.Fatal(err)
	}
	zw := zip.NewWriter(f)
	for _, e := range entries {
		w, err := zw.Create(e[0])
		if err != nil {
			t.Fatal(err)
		}
		io.WriteString(w, e[1])
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	f.Close()
}

func entries(n int) [][2]string {
	var out [][2]string
	for i := range n {
		out = append(out, [2]string{fmt.Sprintf("p%02d.jpg", i), fmt.Sprintf("page %d", i)})
	}
	return out
}

func TestArchivesReadEveryKind(t *testing.T) {
	dir := t.TempDir()
	zipFile := filepath.Join(dir, "a.cbz")
	writeZIP(t, zipFile, entries(6))
	plain, solid := filepath.Join(dir, "plain.cbr"), filepath.Join(dir, "solid.cbr")
	writeRAR4(t, plain, false, entries(6))
	writeRAR4(t, solid, true, entries(6))

	c := NewArchives(4, time.Minute)
	defer c.Close()
	// Forward, back to the start, a jump ahead, the same page twice.
	for _, file := range []string{zipFile, plain, solid} {
		for _, n := range []int{0, 1, 2, 5, 0, 3, 3, 4, 1} {
			data, err := c.Read(file, fmt.Sprintf("p%02d.jpg", n))
			if err != nil {
				t.Fatalf("%s page %d: %v", filepath.Base(file), n, err)
			}
			if want := fmt.Sprintf("page %d", n); string(data) != want {
				t.Fatalf("%s page %d = %q, want %q", filepath.Base(file), n, data, want)
			}
		}
		if _, err := c.Read(file, "missing.jpg"); err == nil {
			t.Errorf("%s: a missing entry should fail", filepath.Base(file))
		}
	}
	if c.opened != 3 {
		t.Errorf("opened %d archives for 3 files", c.opened)
	}
}

func TestArchivesRAR5(t *testing.T) {
	c := NewArchives(2, time.Minute)
	defer c.Close()
	for _, file := range []string{"testdata/rar5.cbr", "testdata/rar5-solid.cbr"} {
		a, err := Open(file)
		if err != nil {
			t.Fatal(err)
		}
		names := make([]string, len(a.Pages))
		for i, p := range a.Pages {
			names[i] = p.Name
		}
		a.Close()
		for _, i := range []int{len(names) - 1, 0, len(names) - 1} {
			want, _, err := ReadEntry(file, names[i])
			if err != nil {
				t.Fatal(err)
			}
			wantData, _ := io.ReadAll(want)
			want.Close()
			got, err := c.Read(file, names[i])
			if err != nil || string(got) != string(wantData) {
				t.Fatalf("%s %s: %d bytes, %v; want %d bytes", file, names[i], len(got), err, len(wantData))
			}
		}
	}
}

func TestArchivesReopenChangedAndCloseOld(t *testing.T) {
	dir := t.TempDir()
	c := NewArchives(2, time.Minute)
	defer c.Close()
	now := time.Now()
	c.now = func() time.Time { return now }
	files := make([]string, 3)
	for i := range files {
		files[i] = filepath.Join(dir, fmt.Sprintf("%d.cbz", i))
		writeZIP(t, files[i], entries(2))
		if _, err := c.Read(files[i], "p00.jpg"); err != nil {
			t.Fatal(err)
		}
	}
	if len(c.open) != 2 || c.open[files[0]] != nil {
		t.Fatalf("keeps %d open, the oldest %v; want the two newest", len(c.open), c.open[files[0]] != nil)
	}

	// Rewritten with other pages: read again, not from the old directory.
	writeZIP(t, files[2], [][2]string{{"p00.jpg", "new cover"}})
	later := now.Add(2 * time.Second)
	os.Chtimes(files[2], later, later)
	if data, err := c.Read(files[2], "p00.jpg"); err != nil || string(data) != "new cover" {
		t.Fatalf("after a change: %q, %v", data, err)
	}

	// Unread for longer than Idle: closed on the next read.
	now = now.Add(2 * time.Minute)
	c.Read(files[1], "p00.jpg")
	if len(c.open) != 1 {
		t.Errorf("%d open after the idle time; want only the one just read", len(c.open))
	}
}

func TestArchivesConcurrentReads(t *testing.T) {
	dir := t.TempDir()
	zipFile, solid := filepath.Join(dir, "a.cbz"), filepath.Join(dir, "s.cbr")
	writeZIP(t, zipFile, entries(20))
	writeRAR4(t, solid, true, entries(20))
	c := NewArchives(1, time.Minute) // the two files evict each other
	defer c.Close()
	var wg sync.WaitGroup
	errs := make(chan error, 200)
	for g := range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := range 25 {
				n := (i*7 + g) % 20
				file := []string{zipFile, solid}[(i+g)%2]
				data, err := c.Read(file, fmt.Sprintf("p%02d.jpg", n))
				if err == nil && string(data) != fmt.Sprintf("page %d", n) {
					err = fmt.Errorf("%s page %d = %q", file, n, data)
				}
				if err != nil {
					errs <- err
				}
			}
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Error(err)
	}
}

// TestPageTimes times page reads from a large comic as the server did before
// B8.4 (ReadEntry: open the archive for each page) and with Archives. It runs
// only when MONTERREY_BENCH_COMICS names a folder of .cbz and .cbr files:
//
//	MONTERREY_BENCH_COMICS=/path go test ./internal/comics -run PageTimes -v
func TestPageTimes(t *testing.T) {
	dir := os.Getenv("MONTERREY_BENCH_COMICS")
	if dir == "" {
		t.Skip("set MONTERREY_BENCH_COMICS to a folder of large comics")
	}
	files, _ := filepath.Glob(filepath.Join(dir, "*.cb?"))
	for _, file := range files {
		a, err := Open(file)
		if err != nil {
			t.Fatal(err)
		}
		var names []string
		for _, p := range a.Pages {
			names = append(names, p.Name)
		}
		a.Close()
		info, _ := os.Stat(file)
		// Pages 100 to 109, as a reader turns them, and the first page after a jump
		// to page 200.
		turns := names[100:110]
		jump := names[200]

		before := func(name string) {
			rc, _, err := ReadEntry(file, name)
			if err != nil {
				t.Fatal(err)
			}
			io.Copy(io.Discard, rc)
			rc.Close()
		}
		c := NewArchives(8, time.Minute)
		after := func(name string) {
			if _, err := c.Read(file, name); err != nil {
				t.Fatal(err)
			}
		}
		for _, way := range []struct {
			label string
			read  func(string)
		}{{"before (open each time)", before}, {"after (kept open)", after}} {
			var times []time.Duration
			start := time.Now()
			for _, name := range turns {
				t0 := time.Now()
				way.read(name)
				times = append(times, time.Since(t0))
			}
			total := time.Since(start)
			t0 := time.Now()
			way.read(jump)
			jumped := time.Since(t0)
			sorted := append([]time.Duration(nil), times[1:]...)
			sort.Slice(sorted, func(i, j int) bool { return sorted[i] < sorted[j] })
			t.Logf("%s (%d MB, %d pages) %s: first turn %v, median of the next 9 %v, 10 turns %v, jump to 200 %v",
				filepath.Base(file), info.Size()>>20, len(names), way.label,
				times[0].Round(time.Millisecond), sorted[len(sorted)/2].Round(time.Microsecond),
				total.Round(time.Millisecond), jumped.Round(time.Millisecond))
		}
		c.Close()
	}
}
