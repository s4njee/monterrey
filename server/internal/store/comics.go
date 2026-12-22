package store

import (
	"context"
	"database/sql"
	"slices"
	"strings"
)

// ComicDate is what dating a library's comics after a scan needs to know about one
// (backlog-comics C2.2, C2.3).
type ComicDate struct {
	ID          string
	Title       string
	Series      string
	SeriesIndex *float64
	Year, Month *int64
	DateSource  string
	DuplicateOf string
	Size        int64 // the file's size, or for an issue of an archive of several, 0
	PageCount   int
}

// ComicDates lists a library's present comics.
func (s *Store) ComicDates(ctx context.Context, libraryID int64) ([]ComicDate, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id, title, COALESCE(series, ''), series_index, year, month, date_source,
		COALESCE(duplicate_of, ''), CASE WHEN part = '' THEN size ELSE 0 END, page_count
		FROM books WHERE library_id = ? AND format IN ('cbz', 'cbr', 'cb7', 'cbt', 'images') AND missing_since IS NULL AND hidden = 0`, libraryID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []ComicDate
	for rows.Next() {
		var c ComicDate
		if err := rows.Scan(&c.ID, &c.Title, &c.Series, &c.SeriesIndex, &c.Year, &c.Month, &c.DateSource, &c.DuplicateOf, &c.Size, &c.PageCount); err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// PartSizes adds up the pages of issues of archives of several, by id.
func (s *Store) PartSizes(ctx context.Context, ids []string) (map[string]int64, error) {
	out := map[string]int64{}
	for chunk := range slices.Chunk(ids, 500) {
		rows, err := s.DB.QueryContext(ctx, `SELECT b.id, COALESCE(SUM(json_extract(p.value, '$.size')), 0)
			FROM books b, json_each(b.pages) p WHERE b.id IN (?`+strings.Repeat(`, ?`, len(chunk)-1)+`) GROUP BY b.id`, anys(chunk)...)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			var id string
			var n int64
			if err := rows.Scan(&id, &n); err != nil {
				rows.Close()
				return nil, err
			}
			out[id] = n
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return nil, err
		}
	}
	return out, nil
}

// SetComicDates saves comics' dates and duplicate marks.
func (s *Store) SetComicDates(ctx context.Context, comics []ComicDate) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		st, err := tx.PrepareContext(ctx, `UPDATE books SET year = ?, month = ?, date_source = ?, duplicate_of = NULLIF(?, '') WHERE id = ?`)
		if err != nil {
			return err
		}
		defer st.Close()
		for _, c := range comics {
			if _, err := st.ExecContext(ctx, c.Year, c.Month, c.DateSource, c.DuplicateOf, c.ID); err != nil {
				return err
			}
		}
		return nil
	})
}

// UndatedComics lists a library's comics that have no date, for the admin page.
func (s *Store) UndatedComics(ctx context.Context, libraryID int64, limit int) ([]UndatedComic, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id, title, rel_path, part FROM books
		WHERE library_id = ? AND format IN ('cbz', 'cbr', 'cb7', 'cbt', 'images') AND missing_since IS NULL AND duplicate_of IS NULL AND year IS NULL
		ORDER BY rel_path, part LIMIT ?`, libraryID, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []UndatedComic{}
	for rows.Next() {
		var c UndatedComic
		if err := rows.Scan(&c.ID, &c.Title, &c.Path, &c.Part); err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// UndatedComic is a comic without a date.
type UndatedComic struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	Path  string `json:"path"`
	Part  string `json:"part,omitempty"` // the issue folder in an archive of several
}

func anys[T any](s []T) []any {
	out := make([]any, len(s))
	for i, v := range s {
		out[i] = v
	}
	return out
}
