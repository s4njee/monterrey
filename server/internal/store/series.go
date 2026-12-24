package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"regexp"
	"strings"

	"monterrey/server/internal/comics"
)

// seriesOrder is a series' reading order: its volumes, each before the chapters in it,
// then what's in no volume, then specials.
const seriesOrder = `b.special, b.volume IS NULL, b.volume, b.chapter IS NOT NULL, b.series_index IS NULL, b.series_index,
	b.year IS NULL, b.year, COALESCE(b.month, 0), b.sort_title COLLATE NOCASE`

// linkSeries finds or adds the record of the series called name in a library. It returns
// its id and the name its books show, which is an admin's when they renamed it.
func (s *Store) linkSeries(ctx context.Context, tx *sql.Tx, libraryID int64, name string) (id, shown string, err error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return "", "", nil
	}
	key := comics.SeriesKey(name)
	var named bool
	err = tx.QueryRowContext(ctx, `SELECT s.id, s.name, s.named FROM series_keys k JOIN series s ON s.id = k.series_id
		WHERE k.library_id = ? AND k.key = ?`, libraryID, key).Scan(&id, &shown, &named)
	if err == nil {
		if !named {
			shown = name
		}
		return id, shown, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return "", "", err
	}
	id = randomID()
	if _, err = tx.ExecContext(ctx, `INSERT INTO series (id, library_id, name, sort_name, created_at) VALUES (?, ?, ?, ?, ?)`,
		id, libraryID, name, SortTitle(name), s.nowUnix()); err != nil {
		return "", "", err
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO series_keys (library_id, key, series_id) VALUES (?, ?, ?)`, libraryID, key, id)
	return id, name, err
}

// SortTitle is a title as it's sorted: without a leading article.
func SortTitle(title string) string {
	return strings.TrimSpace(leadArticle.ReplaceAllString(title, ""))
}

var leadArticle = regexp.MustCompile(`(?i)^(the|a|an)\s+`)

// Placed is a book's place in its series, as its file and name give it.
type Placed struct {
	ID, RelPath, Part, Format string
	Tagged                    comics.Tagged
	Title, Series             string
	Index, Volume, Chapter    *float64
	Special                   bool
	SeriesID                  string
	ExtractVersion            int
}

// PlacedBooks lists where a library's books are in their series.
func (s *Store) PlacedBooks(ctx context.Context, libraryID int64) ([]Placed, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id, rel_path, part, format, tagged, title, COALESCE(series, ''),
		series_index, volume, chapter, special, COALESCE(series_id, ''), extract_version FROM books WHERE library_id = ?`, libraryID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Placed
	for rows.Next() {
		var p Placed
		var tagged string
		if err := rows.Scan(&p.ID, &p.RelPath, &p.Part, &p.Format, &tagged, &p.Title, &p.Series,
			&p.Index, &p.Volume, &p.Chapter, &p.Special, &p.SeriesID, &p.ExtractVersion); err != nil {
			return nil, err
		}
		if err := json.Unmarshal([]byte(tagged), &p.Tagged); err != nil {
			return nil, err
		}
		out = append(out, p)
	}
	return out, rows.Err()
}

func seriesKey(name string) string { return comics.SeriesKey(name) }

// SeriesKeys maps every name a library's series go by, as comics.SeriesKey writes it, to
// the series.
func (s *Store) SeriesKeys(ctx context.Context, libraryID int64) (map[string]string, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT key, series_id FROM series_keys WHERE library_id = ?`, libraryID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]string{}
	for rows.Next() {
		var key, id string
		if err := rows.Scan(&key, &id); err != nil {
			return nil, err
		}
		out[key] = id
	}
	return out, rows.Err()
}

// PlaceBooks saves books' titles and places, and links them to their series.
func (s *Store) PlaceBooks(ctx context.Context, libraryID int64, books []Placed) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		for _, p := range books {
			id, name, err := s.linkSeries(ctx, tx, libraryID, p.Series)
			if err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, `UPDATE books SET title = ?, sort_title = CASE WHEN title = ? THEN sort_title ELSE ? END,
				series_id = NULLIF(?, ''), series = NULLIF(?, ''), series_index = ?, volume = ?, chapter = ?, special = ?, updated_at = ? WHERE id = ?`,
				p.Title, p.Title, SortTitle(p.Title), id, name, p.Index, p.Volume, p.Chapter, p.Special, s.nowUnix(), p.ID); err != nil {
				return err
			}
			if err := indexTitle(ctx, tx, p.ID); err != nil {
				return err
			}
		}
		return nil
	})
}

// indexTitle writes what searches of the library find a book by.
func indexTitle(ctx context.Context, tx *sql.Tx, id string) error {
	if _, err := tx.ExecContext(ctx, `DELETE FROM books_fts WHERE book_id = ?`, id); err != nil {
		return err
	}
	return addTitle(ctx, tx, id)
}

// addTitle is indexTitle for a book that isn't in the index.
func addTitle(ctx context.Context, tx *sql.Tx, id string) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO books_fts (book_id, title, authors, series) `+searchedBooks+` WHERE id = ?`, id)
	return err
}

// searchedAs is what the index holds of a book.
func searchedAs(ctx context.Context, tx *sql.Tx, id string) (fields [4]string, err error) {
	err = tx.QueryRowContext(ctx, searchedBooks+` WHERE id = ?`, id).Scan(&fields[0], &fields[1], &fields[2], &fields[3])
	return fields, err
}

// searchedBooks reads what books_fts holds of each book.
const searchedBooks = `SELECT id, TRIM(title || ' ' || COALESCE(subtitle, '')),
	COALESCE((SELECT group_concat(json_extract(value, '$.name'), ', ') FROM json_each(authors)), ''), COALESCE(series, '')
	FROM books`

// TidySeries names each of a library's series as most of its books do, unless an admin
// named it, and removes those left without books.
func (s *Store) TidySeries(ctx context.Context, libraryID int64) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `DELETE FROM series WHERE library_id = ?
			AND NOT EXISTS (SELECT 1 FROM books b WHERE b.series_id = series.id)`, libraryID); err != nil {
			return err
		}
		rows, err := tx.QueryContext(ctx, `SELECT s.id, s.name, b.series FROM series s JOIN books b ON b.series_id = s.id
			WHERE s.library_id = ? AND s.named = 0 AND b.series IS NOT NULL
			GROUP BY s.id, b.series ORDER BY s.id, COUNT(*) DESC, b.series`, libraryID)
		if err != nil {
			return err
		}
		renamed, last := map[string]string{}, ""
		for rows.Next() {
			var id, name, common string
			if err := rows.Scan(&id, &name, &common); err != nil {
				rows.Close()
				return err
			}
			if id != last && name != common {
				renamed[id] = common
			}
			last = id
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		for id, name := range renamed {
			if _, err := tx.ExecContext(ctx, `UPDATE series SET name = ?, sort_name = ? WHERE id = ?`, name, SortTitle(name), id); err != nil {
				return err
			}
		}
		return nil
	})
}

// Series is a series with what the user has read of it.
type Series struct {
	ID, Name, LibraryName string
	LibraryID             int64
	Kind                  string // its library's kind
	Description           string
	Books                 int
	Finished, Started     int // finished, and opened but not finished
	New                   int // books that arrived since the user last read or looked at it (B10.14)
	Progression           float64
	FirstYear, LastYear   *int64
	// UpdatedAt is when a book was last added to it.
	UpdatedAt    int64
	LastOpenedAt *int64
	// Cover is the book whose cover it shows, "" when none has one.
	Cover          string
	CoverUpdatedAt int64
	Direction      string
}

// SeriesOptions pick a page of series. Its filters are those of ListOptions.
type SeriesOptions struct {
	ListOptions
	// Unread leaves out series with nothing left to read.
	Unread bool
}

type SeriesResult struct {
	Series     []Series
	Total      int
	NextCursor string
}

// ListSeries lists the series with books a listing with o's filters would show. A status
// is the series': reading once any of it is read, finished when all of it is, want when
// any of it is.
func (s *Store) ListSeries(ctx context.Context, o SeriesOptions) (SeriesResult, error) {
	var res SeriesResult
	limit := min(max(o.Limit, 0), 500)
	if limit == 0 {
		limit = 50
	}
	offset := max(0, o.Offset)
	if o.Cursor != "" {
		offset = decodeCursor(o.Cursor)
	}
	status := o.Status
	o.ListOptions.Status = ""
	where, args := listWhere(ctx, o.ListOptions)
	where = append(where, "b.series_id IS NOT NULL")
	finished := `SUM(COALESCE(ub.status, '') = 'finished')`
	started := `SUM(COALESCE(ub.status, '') NOT IN ('finished', 'stopped') AND (ub.last_opened_at IS NOT NULL OR COALESCE(ub.total_progression, 0) > 0))`
	having := map[string]string{
		"reading":  finished + ` < COUNT(*) AND (` + finished + ` > 0 OR ` + started + ` > 0)`,
		"finished": finished + ` = COUNT(*)`,
		"want":     `SUM(COALESCE(ub.status, '') = 'want') > 0`,
		"stopped":  `SUM(COALESCE(ub.status, '') = 'stopped') > 0`,
		"unread":   finished + ` = 0 AND ` + started + ` = 0`,
	}[status]
	if o.Unread {
		having = finished + ` < COUNT(*)`
	}
	if having != "" {
		having = " HAVING " + having
	}
	order := map[string]string{
		"title":   "s.sort_name COLLATE NOCASE",
		"added":   "MAX(b.added_at) DESC, s.sort_name COLLATE NOCASE",
		"author":  "MIN(b.sort_author) COLLATE NOCASE, s.sort_name COLLATE NOCASE",
		"started": "MIN(b.year) IS NULL, MIN(b.year), s.sort_name COLLATE NOCASE",
		"progress": `SUM(CASE WHEN ub.status = 'finished' THEN 1.0 ELSE COALESCE(ub.total_progression, 0) END) / COUNT(*) DESC,
			s.sort_name COLLATE NOCASE`,
	}[o.Sort]
	if order == "" {
		order = "COALESCE(MAX(ub.last_opened_at), 0) DESC, MAX(b.added_at) DESC, s.sort_name COLLATE NOCASE"
	}
	from := ` FROM books b JOIN series s ON s.id = b.series_id JOIN libraries l ON l.id = s.library_id
		LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ? WHERE ` + strings.Join(where, " AND ") + ` GROUP BY s.id` + having
	if err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM (SELECT s.id`+from+`)`, args...).Scan(&res.Total); err != nil {
		return res, err
	}
	rows, err := s.DB.QueryContext(ctx, `SELECT s.id, s.name, l.name, s.library_id, l.kind, s.description, s.direction, COUNT(*), `+finished+`, `+started+`,
		SUM(CASE WHEN ub.status = 'finished' THEN 1.0 ELSE COALESCE(ub.total_progression, 0) END) / COUNT(*),
		MIN(b.year), MAX(b.year), MAX(b.added_at), MAX(ub.last_opened_at)`+from+` ORDER BY `+order+`, s.id LIMIT ? OFFSET ?`,
		append(args, limit+1, offset)...)
	if err != nil {
		return res, err
	}
	defer rows.Close()
	res.Series = []Series{}
	for rows.Next() {
		var x Series
		if err := rows.Scan(&x.ID, &x.Name, &x.LibraryName, &x.LibraryID, &x.Kind, &x.Description, &x.Direction, &x.Books, &x.Finished, &x.Started,
			&x.Progression, &x.FirstYear, &x.LastYear, &x.UpdatedAt, &x.LastOpenedAt); err != nil {
			return res, err
		}
		res.Series = append(res.Series, x)
	}
	if err := rows.Err(); err != nil {
		return res, err
	}
	rows.Close()
	if len(res.Series) > limit {
		res.Series = res.Series[:limit]
		res.NextCursor = encodeCursor(offset + limit)
	}
	for i := range res.Series {
		if err := s.seriesCover(ctx, &res.Series[i]); err != nil {
			return res, err
		}
		if err := s.newBooks(ctx, o.UserID, &res.Series[i]); err != nil {
			return res, err
		}
	}
	return res, nil
}

// seriesCover finds the cover a series shows, and the direction it reads in.
func (s *Store) seriesCover(ctx context.Context, x *Series) error {
	err := s.DB.QueryRowContext(ctx, `SELECT b.id, b.updated_at FROM books b JOIN series s ON s.id = b.series_id
		WHERE b.series_id = ? AND b.missing_since IS NULL AND b.has_cover = 1 AND `+unlessPrivate(ctx)+` AND (b.duplicate_of IS NULL OR b.id = s.cover_book)
		ORDER BY b.id = s.cover_book DESC, `+seriesOrder+` LIMIT 1`, x.ID).Scan(&x.Cover, &x.CoverUpdatedAt)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if x.Direction != "" {
		return nil
	}
	x.Direction = "ltr"
	first, err := scanBook(s.DB.QueryRowContext(ctx, `SELECT `+bookColumns+` FROM books b
		WHERE b.series_id = ? AND b.missing_since IS NULL ORDER BY `+seriesOrder+` LIMIT 1`, x.ID))
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	if err == nil {
		x.Direction = first.Direction()
	}
	return err
}

// SeriesForUser is one series and its books in reading order, or ErrNotFound when the
// user can see none of them.
func (s *Store) SeriesForUser(ctx context.Context, userID int64, id string) (*Series, []BookWithState, error) {
	list, err := s.ListSeries(ctx, SeriesOptions{ListOptions: ListOptions{UserID: userID, SeriesID: id, Limit: 1}})
	if err != nil {
		return nil, nil, err
	}
	if len(list.Series) == 0 {
		return nil, nil, ErrNotFound
	}
	var books []BookWithState
	o := ListOptions{UserID: userID, SeriesID: id, Sort: "series", Limit: 500}
	for {
		page, err := s.ListBooks(ctx, o)
		if err != nil {
			return nil, nil, err
		}
		books = append(books, page.Books...)
		if o.Cursor = page.NextCursor; o.Cursor == "" {
			break
		}
	}
	x := &list.Series[0]
	if x.Description == "" && len(books) > 0 {
		x.Description = books[0].Description
	}
	return x, books, nil
}

// ContinueSeries picks the book to go on with, from a series in reading order: the one
// opened last if it isn't finished, else the first unfinished one after it, else the
// first unfinished one. It returns -1 when all are finished.
func ContinueSeries(books []BookWithState) int {
	last := -1
	for i, b := range books {
		if b.State.LastOpenedAt != nil && (last < 0 || *b.State.LastOpenedAt > *books[last].State.LastOpenedAt) {
			last = i
		}
	}
	done := func(b BookWithState) bool { return b.State.Status == "finished" || b.State.Status == "stopped" }
	for i := max(last, 0); i < len(books); i++ {
		if !done(books[i]) {
			return i
		}
	}
	for i := range books {
		if !done(books[i]) {
			return i
		}
	}
	return -1
}

// NextInSeries is the book after b in its series, or ErrNotFound. Specials follow only
// specials, and a western comic's issues don't follow its collected volumes, which hold
// the same story.
func (s *Store) NextInSeries(ctx context.Context, userID int64, b *BookWithState) (*BookWithState, error) {
	if b.SeriesID == "" {
		return nil, ErrNotFound
	}
	next, err := s.BookAfter(ctx, ListOptions{UserID: userID, SeriesID: b.SeriesID, Sort: "series"}, b.ID)
	if err != nil {
		return nil, err
	}
	if next.Special != b.Special || b.LibraryKind != KindManga && (next.Volume == nil) != (b.Volume == nil) {
		return nil, ErrNotFound
	}
	return next, nil
}
