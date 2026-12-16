package store

import (
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
)

type Author struct {
	Name string `json:"name"`
	Sort string `json:"sort,omitempty"`
}

type TOCEntry struct {
	Title string `json:"title"`
	Href  string `json:"href"`
	// Progression is where the entry's #fragment falls inside its file (0–1),
	// so sections within one chapter file start at their own position.
	Progression float64    `json:"progression,omitempty"`
	Children    []TOCEntry `json:"children,omitempty"`
}

// SpineItem is one EPUB reading-order resource with its size in positions and words.
type SpineItem struct {
	Href      string `json:"href"`
	Positions int    `json:"positions"`
	Words     int    `json:"words"`
}

// Page is one CBZ page.
type Page struct {
	Name   string `json:"name"`
	Width  int    `json:"width"`
	Height int    `json:"height"`
	Spread bool   `json:"spread,omitempty"`
	// Size is the page's size in bytes, for the issues of an archive of several.
	Size int64 `json:"size,omitempty"`
}

type Book struct {
	ID        string
	LibraryID int64
	RelPath   string
	// Part is the issue folder inside a comic archive that holds several issues, each
	// its own book; "" for a whole file.
	Part        string
	Format      string // "epub" | "cbz" | "cbr" | "pdf"
	Size        int64
	MTime       int64
	Fingerprint string
	Title       string
	SortTitle   string
	Subtitle    string
	Authors     []Author
	SortAuthor  string
	Series      string
	SeriesIndex *float64
	Year        *int64
	Month       *int64 // cover month (1-12), for comics
	// DateSource says where a comic's date came from (see migration 0008).
	DateSource       string
	Language         string
	Description      string
	Publisher        string
	Identifiers      []string
	PageCount        int
	PrintPageCount   *int64
	WordCount        int
	ReadingDirection string // "ltr" | "rtl"
	Layout           string // "reflowable" (or "") | "fixed": a pre-paginated EPUB
	TOC              []TOCEntry
	Spine            []SpineItem
	// ExtractVersion is the scanner version that produced this metadata.
	ExtractVersion int
	Pages          []Page
	HasCover       bool
	AddedAt        int64
	UpdatedAt      int64
	MissingSince   *int64
	// LibraryKind is the kind of the book's library (SRV-8).
	LibraryKind string
}

// Direction is the way the book reads: its own, or right to left for a comic in a Manga
// library whose file doesn't say (SRV-8).
func (b *Book) Direction() string {
	if b.ReadingDirection == "rtl" || (b.LibraryKind == KindManga && (b.Format == "cbz" || b.Format == "cbr" || b.Format == "cb7")) {
		return "rtl"
	}
	if b.ReadingDirection == "" {
		return "ltr"
	}
	return b.ReadingDirection
}

const bookColumns = `b.id, b.library_id, b.rel_path, b.format, b.size, b.mtime, b.fingerprint, b.title, b.sort_title,
	COALESCE(b.subtitle, ''), b.authors, b.sort_author, COALESCE(b.series, ''), b.series_index, b.year,
	COALESCE(b.language, ''), COALESCE(b.description, ''), COALESCE(b.publisher, ''), b.identifiers,
	b.page_count, b.print_page_count, b.word_count, b.reading_direction, b.layout, b.toc, b.spine, b.pages,
	b.has_cover, b.added_at, b.updated_at, b.missing_since, b.part, b.month,
	COALESCE((SELECT kind FROM libraries WHERE id = b.library_id), 'books')`

type scanner interface{ Scan(...any) error }

func scanBook(r scanner, extra ...any) (*Book, error) {
	var b Book
	var authors, ids, toc, spine, pages string
	dst := []any{&b.ID, &b.LibraryID, &b.RelPath, &b.Format, &b.Size, &b.MTime, &b.Fingerprint, &b.Title, &b.SortTitle,
		&b.Subtitle, &authors, &b.SortAuthor, &b.Series, &b.SeriesIndex, &b.Year,
		&b.Language, &b.Description, &b.Publisher, &ids,
		&b.PageCount, &b.PrintPageCount, &b.WordCount, &b.ReadingDirection, &b.Layout, &toc, &spine, &pages,
		&b.HasCover, &b.AddedAt, &b.UpdatedAt, &b.MissingSince, &b.Part, &b.Month, &b.LibraryKind}
	if err := r.Scan(append(dst, extra...)...); err != nil {
		return nil, err
	}
	for _, f := range []struct {
		raw string
		dst any
	}{{authors, &b.Authors}, {ids, &b.Identifiers}, {toc, &b.TOC}, {spine, &b.Spine}, {pages, &b.Pages}} {
		if err := json.Unmarshal([]byte(f.raw), f.dst); err != nil {
			return nil, fmt.Errorf("book %s: %w", b.ID, err)
		}
	}
	return &b, nil
}

func mustJSON(v any) string {
	if v == nil {
		return "[]"
	}
	data, _ := json.Marshal(v)
	if string(data) == "null" {
		return "[]"
	}
	return string(data)
}

// FileState is what the scanner needs to decide whether a file changed.
type FileState struct {
	ID      string
	Part    string
	Size    int64
	MTime   int64
	Missing bool
	// ExtractVersion produced the stored metadata; older books are re-extracted.
	ExtractVersion int
}

// LibraryFiles returns the known books and recorded errors of a library, keyed by
// rel_path. A file holds several books when it's a comic archive of several issues.
func (s *Store) LibraryFiles(ctx context.Context, libraryID int64) (books map[string][]FileState, errs map[string]FileState, err error) {
	books, errs = map[string][]FileState{}, map[string]FileState{}
	rows, err := s.DB.QueryContext(ctx, `SELECT id, part, rel_path, size, mtime, missing_since IS NOT NULL, extract_version FROM books WHERE library_id = ?`, libraryID)
	if err != nil {
		return nil, nil, err
	}
	for rows.Next() {
		var p string
		var f FileState
		if err := rows.Scan(&f.ID, &f.Part, &p, &f.Size, &f.MTime, &f.Missing, &f.ExtractVersion); err != nil {
			rows.Close()
			return nil, nil, err
		}
		books[p] = append(books[p], f)
	}
	rows.Close()
	rows, err = s.DB.QueryContext(ctx, `SELECT rel_path, size, mtime FROM scan_errors WHERE library_id = ?`, libraryID)
	if err != nil {
		return nil, nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var p string
		var f FileState
		if err := rows.Scan(&p, &f.Size, &f.MTime); err != nil {
			return nil, nil, err
		}
		errs[p] = f
	}
	return books, errs, rows.Err()
}

// HasPresentFingerprint checks across libraries, including those restricted to other readers.
func (s *Store) HasPresentFingerprint(ctx context.Context, fingerprint string) (bool, error) {
	var found bool
	err := s.DB.QueryRowContext(ctx, `SELECT EXISTS (
		SELECT 1 FROM books WHERE fingerprint = ? AND missing_since IS NULL
	)`, fingerprint).Scan(&found)
	return found, err
}

// SaveBook inserts or updates a book identified by (library, rel_path, part). If the
// path is new but a *missing* book has the same fingerprint, that book is moved
// to the new path instead (rename/move detection keeps progress and highlights).
// It returns the book's id.
func (s *Store) SaveBook(ctx context.Context, b *Book) (string, error) {
	return s.saveBook(ctx, b, nil)
}

// SaveIndexedBook publishes the metadata and replaces indexed passages in the
// same transaction. An empty slice clears text from a replaced publication.
func (s *Store) SaveIndexedBook(ctx context.Context, b *Book, passages []Passage) (string, error) {
	return s.saveBook(ctx, b, &passages)
}

func (s *Store) saveBook(ctx context.Context, b *Book, passages *[]Passage) (string, error) {
	now := s.nowUnix()
	err := s.tx(ctx, func(tx *sql.Tx) error {
		var id string
		err := tx.QueryRowContext(ctx, `SELECT id FROM books WHERE library_id = ? AND rel_path = ? AND part = ?`, b.LibraryID, b.RelPath, b.Part).Scan(&id)
		if errors.Is(err, sql.ErrNoRows) {
			err = tx.QueryRowContext(ctx, `SELECT id FROM books WHERE fingerprint = ? AND missing_since IS NOT NULL ORDER BY missing_since DESC LIMIT 1`, b.Fingerprint).Scan(&id)
		}
		if errors.Is(err, sql.ErrNoRows) {
			id = randomID()
			if _, err := tx.ExecContext(ctx, `INSERT INTO books (id, library_id, rel_path, part, format, size, mtime, fingerprint, title, sort_title, added_at, updated_at)
				VALUES (?, ?, ?, ?, ?, 0, 0, '', '', '', ?, ?)`, id, b.LibraryID, b.RelPath, b.Part, b.Format, now, now); err != nil {
				return err
			}
		} else if err != nil {
			return err
		}
		b.ID = id
		_, err = tx.ExecContext(ctx, `UPDATE books SET library_id = ?, rel_path = ?, part = ?, format = ?, size = ?, mtime = ?, fingerprint = ?,
			title = ?, sort_title = ?, subtitle = NULLIF(?, ''), authors = ?, sort_author = ?, series = NULLIF(?, ''), series_index = ?,
			year = ?, month = ?, date_source = ?, language = NULLIF(?, ''), description = NULLIF(?, ''), publisher = NULLIF(?, ''), identifiers = ?,
			page_count = ?, print_page_count = ?, word_count = ?, reading_direction = ?, layout = ?, toc = ?, spine = ?, pages = ?,
			has_cover = ?, extract_version = ?, updated_at = ?, missing_since = NULL WHERE id = ?`,
			b.LibraryID, b.RelPath, b.Part, b.Format, b.Size, b.MTime, b.Fingerprint,
			b.Title, b.SortTitle, b.Subtitle, mustJSON(b.Authors), b.SortAuthor, b.Series, b.SeriesIndex,
			b.Year, b.Month, b.DateSource, b.Language, b.Description, b.Publisher, mustJSON(b.Identifiers),
			b.PageCount, b.PrintPageCount, b.WordCount, b.ReadingDirection, layoutOrDefault(b.Layout), mustJSON(b.TOC), mustJSON(b.Spine), mustJSON(b.Pages),
			b.HasCover, max(b.ExtractVersion, 1), now, id)
		if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM scan_errors WHERE library_id = ? AND rel_path = ?`, b.LibraryID, b.RelPath); err != nil {
			return err
		}
		names := make([]string, len(b.Authors))
		for i, a := range b.Authors {
			names[i] = a.Name
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM books_fts WHERE book_id = ?`, id); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `INSERT INTO books_fts (book_id, title, authors, series) VALUES (?, ?, ?, ?)`,
			id, strings.TrimSpace(b.Title+" "+b.Subtitle), strings.Join(names, ", "), b.Series)
		if err == nil && passages != nil {
			err = replacePassages(ctx, tx, id, *passages)
		}
		return err
	})
	return b.ID, err
}

// MarkOtherPartsMissing flags a file's books other than keep as missing: issues that
// are no longer in a re-read archive, or the whole-file book of an archive now split
// into issues.
func (s *Store) MarkOtherPartsMissing(ctx context.Context, libraryID int64, relPath string, keep []string) error {
	q := `UPDATE books SET missing_since = ? WHERE library_id = ? AND rel_path = ? AND missing_since IS NULL`
	args := []any{s.nowUnix(), libraryID, relPath}
	if len(keep) > 0 {
		q += ` AND id NOT IN (?` + strings.Repeat(`, ?`, len(keep)-1) + `)`
		for _, id := range keep {
			args = append(args, id)
		}
	}
	_, err := s.DB.ExecContext(ctx, q, args...)
	return err
}

// TouchBook records that an unchanged file was seen again (clears a missing mark).
func (s *Store) TouchBook(ctx context.Context, id string) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE books SET missing_since = NULL WHERE id = ? AND missing_since IS NOT NULL`, id)
	return err
}

// MarkMissing flags books as missing (files gone). They are purged after a grace period.
func (s *Store) MarkMissing(ctx context.Context, ids []string) error {
	now := s.nowUnix()
	return s.tx(ctx, func(tx *sql.Tx) error {
		for _, id := range ids {
			if _, err := tx.ExecContext(ctx, `UPDATE books SET missing_since = ? WHERE id = ? AND missing_since IS NULL`, now, id); err != nil {
				return err
			}
		}
		return nil
	})
}

// PurgeMissing deletes books missing since before cutoff (unix seconds). Returns the deleted ids.
func (s *Store) PurgeMissing(ctx context.Context, cutoff int64) ([]string, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id FROM books WHERE missing_since IS NOT NULL AND missing_since < ?`, cutoff)
	if err != nil {
		return nil, err
	}
	var ids []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return nil, err
		}
		ids = append(ids, id)
	}
	rows.Close()
	err = s.tx(ctx, func(tx *sql.Tx) error {
		for _, id := range ids {
			if _, err := tx.ExecContext(ctx, `DELETE FROM books WHERE id = ?`, id); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, `DELETE FROM books_fts WHERE book_id = ?`, id); err != nil {
				return err
			}
		}
		return nil
	})
	return ids, err
}

// RecordScanError remembers a file that failed to open, so unchanged files are not retried.
func (s *Store) RecordScanError(ctx context.Context, libraryID int64, relPath string, size, mtime int64, msg string) error {
	_, err := s.DB.ExecContext(ctx, `INSERT INTO scan_errors (library_id, rel_path, size, mtime, error, seen_at) VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT (library_id, rel_path) DO UPDATE SET size = excluded.size, mtime = excluded.mtime, error = excluded.error, seen_at = excluded.seen_at`,
		libraryID, relPath, size, mtime, msg, s.nowUnix())
	return err
}

// ForgetScanErrors removes errors for files that no longer exist.
func (s *Store) ForgetScanErrors(ctx context.Context, libraryID int64, relPaths []string) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		for _, p := range relPaths {
			if _, err := tx.ExecContext(ctx, `DELETE FROM scan_errors WHERE library_id = ? AND rel_path = ?`, libraryID, p); err != nil {
				return err
			}
		}
		return nil
	})
}

type ScanError struct {
	Library string `json:"library"`
	Path    string `json:"path"`
	Error   string `json:"error"`
	SeenAt  int64  `json:"seenAt"`
}

func (s *Store) ScanErrors(ctx context.Context) ([]ScanError, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT l.name, e.rel_path, e.error, e.seen_at FROM scan_errors e JOIN libraries l ON l.id = e.library_id ORDER BY l.name, e.rel_path`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []ScanError{}
	for rows.Next() {
		var e ScanError
		if err := rows.Scan(&e.Library, &e.Path, &e.Error, &e.SeenAt); err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

// Book returns a book by id (including missing ones).
func (s *Store) Book(ctx context.Context, id string) (*Book, error) {
	b, err := scanBook(s.DB.QueryRowContext(ctx, `SELECT `+bookColumns+` FROM books b WHERE b.id = ?`, id))
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return b, err
}

// UserState is a user's reading state for a book.
type UserState struct {
	Status           string  // "", "reading", "want", "finished"
	Locator          string  // JSON, may be empty
	TotalProgression float64 //
	LastOpenedAt     *int64
	ProgressUpdated  *int64
}

// BookWithState pairs a book with the requesting user's state.
type BookWithState struct {
	*Book
	State UserState
}

type ListOptions struct {
	UserID     int64
	Status     string // "", reading, want, finished
	Collection string // exact collection name
	Series     string // exact indexed series name
	LibraryID  int64  // 0 = all accessible
	Query      string // full-text over title/author/series
	SearchText bool   // include indexed book text and passage snippets in results
	Sort       string // recent (default) | title | author | progress | added | published | grouped
	// Comics from one decade (1960 = 1960–1969), or Undated comics; Year narrows
	// further. Only comics have decades (backlog-comics C3.1).
	Decade  int
	Undated bool
	Year    int
	Cursor  string
	Offset  int // for page-number clients; a supplied Cursor takes precedence
	Limit   int // default 50, max 500
}

type ListResult struct {
	Books      []BookWithState
	NextCursor string
	Total      int
	Matches    map[string][]PassageHit
}

func encodeCursor(offset int) string {
	return base64.RawURLEncoding.EncodeToString([]byte(strconv.Itoa(offset)))
}

func decodeCursor(c string) int {
	raw, err := base64.RawURLEncoding.DecodeString(c)
	if err != nil {
		return 0
	}
	n, _ := strconv.Atoi(string(raw))
	return max(n, 0)
}

// ftsQuery turns user input into a prefix-matching FTS5 query ("mid ell" -> "mid"* "ell"*).
func ftsQuery(q string) string {
	var parts []string
	for _, f := range strings.Fields(q) {
		f = strings.ReplaceAll(f, `"`, "")
		if f != "" {
			parts = append(parts, `"`+f+`"*`)
		}
	}
	return strings.Join(parts, " ")
}

// ListBooks lists present (not missing) books the user can access.
func (s *Store) ListBooks(ctx context.Context, o ListOptions) (ListResult, error) {
	if o.Limit <= 0 {
		o.Limit = 50
	}
	o.Limit = min(o.Limit, 500)
	offset := max(0, o.Offset)
	if o.Cursor != "" {
		offset = decodeCursor(o.Cursor)
	}

	where, args := listWhere(o)
	query := ftsQuery(o.Query)
	if query != "" {
		metadata := "b.id IN (SELECT book_id FROM books_fts WHERE books_fts MATCH ?)"
		args = append(args, query)
		if o.SearchText {
			metadata = "(" + metadata + ` OR b.id IN (SELECT p.book_id FROM book_text_fts
				JOIN book_passages p ON p.id = book_text_fts.rowid WHERE book_text_fts MATCH ?))`
			args = append(args, query)
		}
		where = append(where, metadata)
	}
	switch {
	case o.Undated:
		where = append(where, comicFormats, "b.year IS NULL")
	case o.Decade != 0:
		where = append(where, comicFormats, "b.year BETWEEN ? AND ?")
		args = append(args, o.Decade, o.Decade+9)
	}
	if o.Year != 0 {
		where = append(where, comicFormats, "b.year = ?")
		args = append(args, o.Year)
	}
	order := map[string]string{
		"recent":   "COALESCE(ub.last_opened_at, 0) DESC, b.added_at DESC, b.sort_title",
		"added":    "b.added_at DESC, b.sort_title",
		"title":    "b.sort_title COLLATE NOCASE",
		"author":   "b.sort_author COLLATE NOCASE, b.series COLLATE NOCASE, b.series_index, b.sort_title COLLATE NOCASE",
		"progress": "COALESCE(ub.total_progression, 0) DESC, b.sort_title COLLATE NOCASE",
		"series":   "b.series_index IS NULL, b.series_index, b.sort_title COLLATE NOCASE",
		// As published, which is the chronology's reading order.
		"published": "b.year IS NULL, b.year, COALESCE(b.month, 0), b.series COLLATE NOCASE, b.series_index, b.sort_title COLLATE NOCASE",
		// Each series together, its issues in order.
		"grouped": "b.series = '', b.series COLLATE NOCASE, b.series_index IS NULL, b.series_index, b.year, COALESCE(b.month, 0), b.sort_title COLLATE NOCASE",
	}[o.Sort]
	if order == "" {
		order = "COALESCE(ub.last_opened_at, 0) DESC, b.added_at DESC, b.sort_title"
	}
	from := ` FROM books b LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ? WHERE ` + strings.Join(where, " AND ")

	var res ListResult
	if err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*)`+from, args...).Scan(&res.Total); err != nil {
		return res, err
	}
	rows, err := s.DB.QueryContext(ctx, `SELECT `+bookColumns+`, COALESCE(ub.status, ''), COALESCE(ub.locator, ''),
		COALESCE(ub.total_progression, 0), ub.last_opened_at, ub.progress_updated_at`+from+` ORDER BY `+order+`, b.id LIMIT ? OFFSET ?`,
		append(args, o.Limit+1, offset)...)
	if err != nil {
		return res, err
	}
	defer rows.Close()
	for rows.Next() {
		var st UserState
		b, err := scanBook(rows, &st.Status, &st.Locator, &st.TotalProgression, &st.LastOpenedAt, &st.ProgressUpdated)
		if err != nil {
			return res, err
		}
		res.Books = append(res.Books, BookWithState{b, st})
	}
	if len(res.Books) > o.Limit {
		res.Books = res.Books[:o.Limit]
		res.NextCursor = encodeCursor(offset + o.Limit)
	}
	if err := rows.Err(); err != nil {
		return res, err
	}
	rows.Close() // the in-memory test store and some deployments share one connection
	if query != "" && o.SearchText && len(res.Books) > 0 {
		res.Matches, err = s.passageMatches(ctx, query, res.Books)
	}
	return res, err
}

const comicFormats = "b.format IN ('cbz', 'cbr')"

// listWhere is what every listing shares: present, listed once, accessible, and the
// shelf, collection, library and series filters. Its args start with the user id
// for the LEFT JOIN on user_books.
func listWhere(o ListOptions) ([]string, []any) {
	// A copy of an issue that's listed under another book isn't listed itself (C2.3).
	where := []string{"b.missing_since IS NULL", "b.duplicate_of IS NULL", accessClause}
	args := []any{o.UserID, o.UserID, o.UserID} // LEFT JOIN + accessClause
	if o.Status != "" {
		where = append(where, "ub.status = ?")
		args = append(args, o.Status)
	}
	if o.Collection != "" {
		where = append(where, `EXISTS (
			SELECT 1 FROM sync_items c WHERE c.user_id = ? AND c.book_id = b.id
			AND c.kind = 'collection' AND c.item_id = ?
			AND json_extract(c.payload, '$.deleted') IS NOT 1
		)`)
		args = append(args, o.UserID, o.Collection)
	}
	if o.LibraryID != 0 {
		where = append(where, "b.library_id = ?")
		args = append(args, o.LibraryID)
	}
	if o.Series != "" {
		where = append(where, "b.series = ?")
		args = append(args, o.Series)
	}
	return where, args
}

// DecadeCount is how many comics a decade (1960 = 1960–1969) holds.
type DecadeCount struct {
	Decade int `json:"decade"`
	Count  int `json:"count"`
}

// Decades counts the comics a listing with o's shelf, collection, library and
// series filters would show, by decade, and those without a date (C3.1). Only
// decades with comics in them are returned, earliest first.
func (s *Store) Decades(ctx context.Context, o ListOptions) ([]DecadeCount, int, error) {
	where, args := listWhere(o)
	where = append(where, comicFormats)
	rows, err := s.DB.QueryContext(ctx, `SELECT b.year / 10 * 10, COUNT(*) FROM books b
		LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ?
		WHERE `+strings.Join(where, " AND ")+` GROUP BY b.year / 10 ORDER BY b.year IS NULL, 1`, args...)
	if err != nil {
		return nil, 0, err
	}
	defer rows.Close()
	decades, undated := []DecadeCount{}, 0
	for rows.Next() {
		var decade sql.NullInt64
		var count int
		if err := rows.Scan(&decade, &count); err != nil {
			return nil, 0, err
		}
		if decade.Valid {
			decades = append(decades, DecadeCount{int(decade.Int64), count})
		} else {
			undated = count
		}
	}
	return decades, undated, rows.Err()
}

// accessClause restricts to libraries the user may see (no user_libraries rows =
// all libraries), leaving out libraries removed in Admin. It binds the user id twice.
const accessClause = `((NOT EXISTS (SELECT 1 FROM user_libraries WHERE user_id = ?)
	OR b.library_id IN (SELECT library_id FROM user_libraries WHERE user_id = ?))
	AND b.library_id NOT IN (SELECT id FROM libraries WHERE removed_at IS NOT NULL))`

// BookForUser returns a book with the user's state, or ErrNotFound if missing or not accessible.
func (s *Store) BookForUser(ctx context.Context, userID int64, id string) (*BookWithState, error) {
	row := s.DB.QueryRowContext(ctx, `SELECT `+bookColumns+`, COALESCE(ub.status, ''), COALESCE(ub.locator, ''),
		COALESCE(ub.total_progression, 0), ub.last_opened_at, ub.progress_updated_at
		FROM books b LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ?
		WHERE b.id = ? AND b.missing_since IS NULL AND `+accessClause, userID, id, userID, userID)
	var st UserState
	b, err := scanBook(row, &st.Status, &st.Locator, &st.TotalProgression, &st.LastOpenedAt, &st.ProgressUpdated)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	return &BookWithState{b, st}, nil
}

func layoutOrDefault(layout string) string {
	if layout == "" {
		return "reflowable"
	}
	return layout
}
