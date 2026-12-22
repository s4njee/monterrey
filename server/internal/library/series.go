package library

import (
	"context"

	"monterrey/server/internal/comics"
	"monterrey/server/internal/store"
)

// placeBook places a book in a series by its library's rules (B10.1). An EPUB goes by
// the series it names. One that names none, or a PDF, goes by its file name in a Comics
// or Manga library, and is in no series in a Books library.
func placeBook(kind string, p store.Placed) store.Placed {
	var at comics.Place
	switch {
	case comicFormats[p.Format]:
		at = comics.PlaceComic(kind, p.RelPath, p.Part, p.Tagged)
		p.Title = at.Title
	case p.Tagged.Series != "":
		at = comics.PlaceComic(kind, "book", "", comics.Tagged{Series: p.Tagged.Series, Number: p.Tagged.Number})
		if kind == store.KindManga {
			at.Volume, at.Chapter = at.Number, nil // a manga EPUB is a volume
		}
	case kind == store.KindComics || kind == store.KindManga:
		if at = comics.PlaceComic(kind, p.RelPath, "", comics.Tagged{}); at.Number == nil && !at.Special {
			at = comics.Place{}
		}
	}
	p.Series, p.Index, p.Volume, p.Chapter, p.Special = at.Series, at.Number, at.Volume, at.Chapter, at.Special
	return p
}

// placeBooks runs after each scan. It places a library's books again where its rules
// now give another answer, as after its kind changes, and tidies the series.
func (s *Scanner) placeBooks(ctx context.Context, root Root) error {
	all, err := s.Store.PlacedBooks(ctx, root.ID)
	if err != nil {
		return err
	}
	keys, err := s.Store.SeriesKeys(ctx, root.ID)
	if err != nil {
		return err
	}
	seriesID := func(name string) string {
		if name == "" {
			return ""
		}
		return keys[comics.SeriesKey(name)]
	}
	edits, err := s.Store.LibraryEdits(ctx, root.ID)
	if err != nil {
		return err
	}
	var changed []store.Placed
	for _, was := range all {
		now := was
		// A book read by an older version, such as one missing since, keeps what it had.
		if was.ExtractVersion >= extractVersion(was.Format) {
			now = placeBook(root.Kind, was)
		}
		for field := range edits[was.ID] { // an admin's word stands (B10.4)
			switch field {
			case "title":
				now.Title = was.Title
			case "series":
				now.Series = was.Series
			case "number":
				now.Index = was.Index
			case "volume":
				now.Volume = was.Volume
			case "chapter":
				now.Chapter = was.Chapter
			case "special":
				now.Special = was.Special
			}
		}
		same := func(a, b *float64) bool { return a == nil && b == nil || a != nil && b != nil && *a == *b }
		if seriesID(now.Series) == was.SeriesID && (now.Series == "") == (was.SeriesID == "") && now.Title == was.Title &&
			same(now.Index, was.Index) && same(now.Volume, was.Volume) && same(now.Chapter, was.Chapter) && now.Special == was.Special {
			continue
		}
		changed = append(changed, now)
	}
	if len(changed) > 0 {
		if err := s.Store.PlaceBooks(ctx, root.ID, changed); err != nil {
			return err
		}
	}
	return s.Store.TidySeries(ctx, root.ID)
}
