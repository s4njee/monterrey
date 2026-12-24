package library

import (
	"archive/zip"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"monterrey/server/internal/store"
)

// writeComic writes a CBZ of small PNG pages, with a ComicInfo.xml when info isn't "".
func writeComic(t *testing.T, file, info string, pages ...string) {
	t.Helper()
	f, err := os.Create(file)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	zw := zip.NewWriter(f)
	if info != "" {
		w, _ := zw.Create("ComicInfo.xml")
		w.Write([]byte(info))
	}
	for _, name := range pages {
		w, _ := zw.Create(name)
		png.Encode(w, image.NewGray(image.Rect(0, 0, 20, 30)))
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
}

func extractOne(t *testing.T, file string) store.Book {
	t.Helper()
	out, err := extractComic(store.KindComics, filepath.Base(file), file, false)
	if err != nil || len(out) != 1 {
		t.Fatalf("extract %s: %d books, %v", file, len(out), err)
	}
	return out[0].book
}

func TestComicInfoCreditsAndChapters(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "volume.cbz")
	writeComic(t, file, `<?xml version="1.0"?>
<ComicInfo>
  <Series>Yotsuba</Series><Number>1</Number><LanguageISO>ja</LanguageISO>
  <Writer>Kiyohiko Azuma</Writer><Penciller>Kiyohiko Azuma</Penciller>
  <Inker>A. Inker, B. Inker, a. inker</Inker><Colorist>C. Colour</Colorist>
  <Letterer>L. Letters</Letterer><CoverArtist>Cover Person</CoverArtist>
  <Editor>Ed</Editor><Translator>Amy Forsyth</Translator>
  <Characters>Yotsuba, Fuka</Characters><Teams>Ayase family</Teams>
  <Locations>Tokyo</Locations><StoryArc>Summer</StoryArc>
  <Genre>Comedy, Slice of life</Genre><Tags>kids</Tags>
  <Imprint>Yen Press</Imprint><AgeRating>Unknown</AgeRating>
  <Web>not-a-link https://example.com/yotsuba</Web>
  <Pages>
    <Page Image="0" Type="FrontCover"/>
    <Page Image="3" Bookmark="Yotsuba and Cicadas"/>
    <Page Image="1" Bookmark="Yotsuba and Moving"/>
    <Page Image="9" Bookmark="Out of range"/>
  </Pages>
</ComicInfo>`, "01.png", "02.png", "03.png", "04.png", "05.png")
	b := extractOne(t, file)

	want := store.Credits{
		Writers: []string{"Kiyohiko Azuma"}, Pencillers: []string{"Kiyohiko Azuma"},
		Inkers: []string{"A. Inker", "B. Inker"}, Colorists: []string{"C. Colour"},
		Letterers: []string{"L. Letters"}, CoverArtists: []string{"Cover Person"},
		Editors: []string{"Ed"}, Translators: []string{"Amy Forsyth"},
		Characters: []string{"Yotsuba", "Fuka"}, Teams: []string{"Ayase family"},
		Locations: []string{"Tokyo"}, StoryArcs: []string{"Summer"},
		Genres: []string{"Comedy", "Slice of life"}, Tags: []string{"kids"},
		Imprint: "Yen Press", Web: "https://example.com/yotsuba",
	}
	if !reflect.DeepEqual(b.Credits, want) {
		t.Errorf("credits:\n got %+v\nwant %+v", b.Credits, want)
	}
	// Bookmarked pages, in page order; one past the last page is left out.
	wantTOC := []store.TOCEntry{{Title: "Yotsuba and Moving", Href: "02.png"}, {Title: "Yotsuba and Cicadas", Href: "04.png"}}
	if !reflect.DeepEqual(b.TOC, wantTOC) {
		t.Errorf("chapters: %+v", b.TOC)
	}

	// Japanese with no Manga field: the file states no direction, and the
	// language makes it right to left in any library (B8.5).
	if b.ReadingDirection != "" {
		t.Errorf("stated direction %q, want none", b.ReadingDirection)
	}
	b.LibraryKind = store.KindComics
	if got := b.Direction(); got != "rtl" {
		t.Errorf("a Japanese comic reads %s", got)
	}
}

func TestComicDirectionAndFolderChapters(t *testing.T) {
	dir := t.TempDir()

	// Manga="No" outweighs the language, not a Manga library: taggers write it
	// by default.
	western := filepath.Join(dir, "western.cbz")
	writeComic(t, western, `<ComicInfo><Manga>No</Manga><LanguageISO>ja-JP</LanguageISO></ComicInfo>`, "1.png", "2.png")
	b := extractOne(t, western)
	b.LibraryKind = store.KindComics
	if b.ReadingDirection != "ltr" || b.Direction() != "ltr" {
		t.Errorf("Manga=No in Japanese: stated %q, reads %s", b.ReadingDirection, b.Direction())
	}
	b.LibraryKind = store.KindManga
	if b.Direction() != "rtl" {
		t.Errorf("Manga=No in a Manga library reads %s", b.Direction())
	}
	if !b.Credits.Empty() || b.TOC != nil {
		t.Errorf("an empty ComicInfo gives credits %+v and chapters %+v", b.Credits, b.TOC)
	}

	// No ComicInfo: chapters are the folders; the library decides the direction.
	volume := filepath.Join(dir, "volume.cbz")
	writeComic(t, volume, "", "Chapter 1/01.png", "Chapter 1/02.png", "Chapter 2/01.png", "Chapter 10/01.png")
	b = extractOne(t, volume)
	wantTOC := []store.TOCEntry{
		{Title: "Chapter 1", Href: "Chapter 1/01.png"},
		{Title: "Chapter 2", Href: "Chapter 2/01.png"},
		{Title: "Chapter 10", Href: "Chapter 10/01.png"},
	}
	if !reflect.DeepEqual(b.TOC, wantTOC) {
		t.Errorf("folder chapters: %+v", b.TOC)
	}
	for kind, want := range map[string]string{store.KindManga: "rtl", store.KindComics: "ltr", store.KindBooks: "ltr"} {
		b.LibraryKind = kind
		if got := b.Direction(); got != want {
			t.Errorf("in a %s library: %s, want %s", kind, got, want)
		}
	}

	// One folder is not a chapter list.
	single := filepath.Join(dir, "single.cbz")
	writeComic(t, single, "", "Issue 1/01.png", "Issue 1/02.png")
	if b = extractOne(t, single); b.TOC != nil {
		t.Errorf("one folder: %+v", b.TOC)
	}
}
