package library

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

// Comics whose names have no date take one from the chronology's placeholders, or
// from their series, and an issue held twice is listed once (backlog-comics C2.2,
// C2.3).
func TestComicDates(t *testing.T) {
	ctx := context.Background()
	f := newFixture(t, nil)
	comic := func(rel string, pages ...string) {
		if len(pages) == 0 {
			pages = []string{"01.png"}
		}
		writeCBZ(t, filepath.Join(f.libDir, rel), pages...)
	}
	placeholder := func(rel string) {
		file := filepath.Join(f.libDir, rel)
		if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(file, nil, 0o644); err != nil {
			t.Fatal(err)
		}
	}

	// A year in brackets is improved on by a placeholder in a release-day folder.
	comic("Marvel/Thanos Legacy/Thanos Legacy 001 (2018) (Digital) (Zone-Empire).cbz")
	placeholder("Part 16 (2018)/83tfggh5yht6hyy62018/20180912/Thanos Legacy 001 (2018) (Digital) (Zone-Empire).cbr")
	// No date at all: a placeholder's date prefix, though it names the volume.
	comic("Marvel/Moon Knight/Moon Knight 006.cbz")
	placeholder("Part 05 (1980-1989)/47ftyuyhthrtg1985/198512 Moon Knight v2 006.cbr")
	// Placeholders in several volumes can't be told apart.
	comic("Marvel/Thor/Thor 001.cbz")
	placeholder("Part 03 (1960-1969)/196600 Thor v1 001.cbr")
	placeholder("Part 07 (2000-2009)/200709 Thor v3 001.cbr")
	// The series' nearest dated issue.
	comic("Part 04 (1970-1979)/197609 Nova v1 001.cbz")
	comic("Marvel/Nova/Nova v1 002.cbz")
	// The same issue twice: the copy with more pages is listed.
	comic("Part 04 (1970-1979)/197406 Amazing Spider-Man v1 133.cbz")
	comic("Marvel/Amazing Spider-Man/Amazing Spider-Man v1.cbz",
		"197406 Amazing Spider-Man v1 133/01.png", "197406 Amazing Spider-Man v1 133/02.png",
		"197407 Amazing Spider-Man v1 134/01.png")

	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	books := f.present(t)
	date := func(title string) (int64, int64, string) {
		t.Helper()
		b, ok := books[title]
		if !ok {
			t.Fatalf("no %q in %v", title, keys(books))
		}
		y, m := int64(0), int64(0)
		if b.Year != nil {
			y = *b.Year
		}
		if b.Month != nil {
			m = *b.Month
		}
		var src string
		if err := f.st.DB.QueryRow(`SELECT date_source FROM books WHERE id = ?`, b.ID).Scan(&src); err != nil {
			t.Fatal(err)
		}
		return y, m, src
	}
	for title, want := range map[string]struct {
		y, m int64
		src  string
	}{
		"Thanos Legacy #1":           {2018, 9, "hint"},
		"Moon Knight #6":             {1985, 12, "hint"},
		"Thor #1":                    {0, 0, ""},
		"Nova v1 #1":                 {1976, 9, "name"},
		"Nova v1 #2":                 {1976, 9, "series"},
		"Amazing Spider-Man v1 #134": {1974, 7, "name"},
	} {
		if y, m, src := date(title); y != want.y || m != want.m || src != want.src {
			t.Errorf("%s: %d-%d from %q, want %+v", title, y, m, src, want)
		}
	}
	asm := books["Amazing Spider-Man v1 #133"]
	if asm.Part == "" || asm.PageCount != 2 || len(books) != 7 {
		t.Fatalf("listed: %v, #133 %+v", keys(books), asm.Book)
	}

	libs, err := f.st.Libraries(ctx, 0)
	if err != nil {
		t.Fatal(err)
	}
	if libs[0].Undated != 1 || libs[0].Duplicates != 1 || libs[0].Books != 7 {
		t.Fatalf("library = %+v", libs[0])
	}
	undated, err := f.st.UndatedComics(ctx, f.libID, 10)
	if err != nil || len(undated) != 1 || undated[0].Title != "Thor #1" {
		t.Fatalf("undated = %+v, %v", undated, err)
	}

	// Once given, a date stays when its placeholder goes, and series dates are
	// worked out the same way again.
	if err := os.RemoveAll(filepath.Join(f.libDir, "Part 16 (2018)")); err != nil {
		t.Fatal(err)
	}
	if _, err := f.sc.Scan(ctx, f.libID); err != nil {
		t.Fatal(err)
	}
	books = f.present(t)
	if y, m, src := date("Thanos Legacy #1"); y != 2018 || m != 9 || src != "hint" {
		t.Fatalf("Thanos Legacy #1 after: %d-%d %q", y, m, src)
	}
	if y, _, src := date("Nova v1 #2"); y != 1976 || src != "series" {
		t.Fatalf("Nova v1 #2 after: %d %q", y, src)
	}
}
