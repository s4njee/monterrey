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

	"monterrey/server/internal/comics"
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
	Format      string // "epub" | "pdf" | "cbz" | "cbr" | "cb7" | "cbt" | "images"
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
	// Credits are a comic's people, characters and tags from ComicInfo (B8.13).
	Credits Credits
	// LibraryKind is the kind of the book's library (SRV-8).
	LibraryKind string
	// SeriesID is the series' record, "" for a book outside one (B10.1). Volume,
	// Chapter and Special say what in the series the book is.
	SeriesID        string
	Volume, Chapter *float64
	Special         bool
	// Tagged is what the file itself says about its series.
	Tagged comics.Tagged
	// SeriesDirection is the direction an admin gave the series, or "".
	SeriesDirection string
}

// Credits are who made a comic and what it's about, from its ComicInfo.xml.
type Credits struct {
	Writers      []string `json:"writers,omitempty"`
	Pencillers   []string `json:"pencillers,omitempty"`
	Inkers       []string `json:"inkers,omitempty"`
	Colorists    []string `json:"colorists,omitempty"`
	Letterers    []string `json:"letterers,omitempty"`
	CoverArtists []string `json:"coverArtists,omitempty"`
	Editors      []string `json:"editors,omitempty"`
	Translators  []string `json:"translators,omitempty"`
	Characters   []string `json:"characters,omitempty"`
	Teams        []string `json:"teams,omitempty"`
	Locations    []string `json:"locations,omitempty"`
	StoryArcs    []string `json:"storyArcs,omitempty"`
	Genres       []string `json:"genres,omitempty"`
	Tags         []string `json:"tags,omitempty"`
	Imprint      string   `json:"imprint,omitempty"`
	AgeRating    string   `json:"ageRating,omitempty"`
	Web          string   `json:"web,omitempty"`
}

// Empty reports credits with nothing in them.
func (c Credits) Empty() bool {
	data, _ := json.Marshal(c)
	return string(data) == "{}"
}

func comicFormat(format string) bool {
	return format == "cbz" || format == "cbr" || format == "cb7" || format == "cbt" || format == "images"
}

// Direction is the way the book reads (B8.5). Right to left when its file says
// so or it's a comic in a Manga library (taggers often write Manga "No" by
// default, so that doesn't outweigh the library). Otherwise a stated left to
// right holds, and a comic in Japanese with nothing stated reads right to left.
func (b *Book) Direction() string {
	comic := comicFormat(b.Format)
	switch {
	case b.SeriesDirection != "":
		return b.SeriesDirection
	case b.ReadingDirection == "rtl" || comic && b.LibraryKind == KindManga:
		return "rtl"
	case b.ReadingDirection == "ltr":
		return "ltr"
	case comic && strings.EqualFold(primaryLanguage(b.Language), "ja"):
		return "rtl"
	}
	return "ltr"
}

// primaryLanguage is a language tag's first part: "ja" for "ja-JP".
func primaryLanguage(tag string) string {
	first, _, _ := strings.Cut(strings.TrimSpace(tag), "-")
	first, _, _ = strings.Cut(first, "_")
	return first
}

const bookColumns = `b.id, b.library_id, b.rel_path, b.format, b.size, b.mtime, b.fingerprint, b.title, b.sort_title,
	COALESCE(b.subtitle, ''), b.authors, b.sort_author, COALESCE(b.series, ''), b.series_index, b.year,
	COALESCE(b.language, ''), COALESCE(b.description, ''), COALESCE(b.publisher, ''), b.identifiers,
	b.page_count, b.print_page_count, b.word_count, b.reading_direction, b.layout, b.toc, b.spine, b.pages,
	b.has_cover, b.added_at, b.updated_at, b.missing_since, b.part, b.month, b.credits,
	COALESCE((SELECT kind FROM libraries WHERE id = b.library_id), 'books'),
	COALESCE(b.series_id, ''), b.volume, b.chapter, b.special, b.tagged,
	COALESCE((SELECT direction FROM series WHERE id = b.series_id), '')`

type scanner interface{ Scan(...any) error }

func scanBook(r scanner, extra ...any) (*Book, error) {
	var b Book
	var authors, ids, toc, spine, pages, credits, tagged string
	dst := []any{&b.ID, &b.LibraryID, &b.RelPath, &b.Format, &b.Size, &b.MTime, &b.Fingerprint, &b.Title, &b.SortTitle,
		&b.Subtitle, &authors, &b.SortAuthor, &b.Series, &b.SeriesIndex, &b.Year,
		&b.Language, &b.Description, &b.Publisher, &ids,
		&b.PageCount, &b.PrintPageCount, &b.WordCount, &b.ReadingDirection, &b.Layout, &toc, &spine, &pages,
		&b.HasCover, &b.AddedAt, &b.UpdatedAt, &b.MissingSince, &b.Part, &b.Month, &credits, &b.LibraryKind,
		&b.SeriesID, &b.Volume, &b.Chapter, &b.Special, &tagged, &b.SeriesDirection}
	if err := r.Scan(append(dst, extra...)...); err != nil {
		return nil, err
	}
	for _, f := range []struct {
		raw string
		dst any
	}{{authors, &b.Authors}, {ids, &b.Identifiers}, {toc, &b.TOC}, {spine, &b.Spine}, {pages, &b.Pages}, {credits, &b.Credits}, {tagged, &b.Tagged}} {
		if err := json.Unmarshal([]byte(f.raw), f.dst); err != nil {
			return nil, fmt.Errorf("book %s: %w", b.ID, err)
		}
	}
	return &b, nil
}

func creditsJSON(c Credits) string {
	data, _ := json.Marshal(c)
	return string(data)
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
	// Error is why a file couldn't be read, for one that couldn't.
	Error string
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
	rows, err = s.DB.QueryContext(ctx, `SELECT rel_path, size, mtime, error FROM scan_errors WHERE library_id = ?`, libraryID)
	if err != nil {
		return nil, nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var p string
		var f FileState
		if err := rows.Scan(&p, &f.Size, &f.MTime, &f.Error); err != nil {
			return nil, nil, err
		}
		errs[p] = f
	}
	return books, errs, rows.Err()
}

// Fingerprints are those of every book the server knows, missing ones too.
func (s *Store) Fingerprints(ctx context.Context) (map[string]bool, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT DISTINCT fingerprint FROM books`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]bool{}
	for rows.Next() {
		var fp string
		if err := rows.Scan(&fp); err != nil {
			return nil, err
		}
		out[fp] = true
	}
	return out, rows.Err()
}

// PresentWithFingerprint is the book a file already is, or "". It looks across libraries,
// including those restricted to other readers.
func (s *Store) PresentWithFingerprint(ctx context.Context, fingerprint string) (id string, err error) {
	err = s.DB.QueryRowContext(ctx, `SELECT id FROM books WHERE fingerprint = ? AND missing_since IS NULL
		ORDER BY added_at, part, id LIMIT 1`, fingerprint).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return id, err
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
		added := false
		err := tx.QueryRowContext(ctx, `SELECT id FROM books WHERE library_id = ? AND rel_path = ? AND part = ?`, b.LibraryID, b.RelPath, b.Part).Scan(&id)
		if errors.Is(err, sql.ErrNoRows) {
			err = tx.QueryRowContext(ctx, `SELECT id FROM books WHERE fingerprint = ? AND missing_since IS NOT NULL ORDER BY missing_since DESC LIMIT 1`, b.Fingerprint).Scan(&id)
		}
		if errors.Is(err, sql.ErrNoRows) {
			id, added = randomID(), true
			if _, err := tx.ExecContext(ctx, `INSERT INTO books (id, library_id, rel_path, part, format, size, mtime, fingerprint, title, sort_title, added_at, updated_at)
				VALUES (?, ?, ?, ?, ?, 0, 0, '', '', '', ?, ?)`, id, b.LibraryID, b.RelPath, b.Part, b.Format, now, now); err != nil {
				return err
			}
		} else if err != nil {
			return err
		}
		b.ID = id
		if err := keepEdits(ctx, tx, b); err != nil {
			return err
		}
		if b.SeriesID, b.Series, err = s.linkSeries(ctx, tx, b.LibraryID, b.Series); err != nil {
			return err
		}
		searched, err := searchedAs(ctx, tx, id)
		if err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `UPDATE books SET library_id = ?, rel_path = ?, part = ?, format = ?, size = ?, mtime = ?, fingerprint = ?,
			title = ?, sort_title = ?, subtitle = NULLIF(?, ''), authors = ?, sort_author = ?, series = NULLIF(?, ''), series_index = ?,
			year = ?, month = ?, date_source = ?, language = NULLIF(?, ''), description = NULLIF(?, ''), publisher = NULLIF(?, ''), identifiers = ?,
			page_count = ?, print_page_count = ?, word_count = ?, reading_direction = ?, layout = ?, toc = ?, spine = ?, pages = ?,
			has_cover = ?, extract_version = ?, credits = ?, updated_at = ?, missing_since = NULL,
			series_id = NULLIF(?, ''), volume = ?, chapter = ?, special = ?, tagged = ?, min_age = ? WHERE id = ?`,
			b.LibraryID, b.RelPath, b.Part, b.Format, b.Size, b.MTime, b.Fingerprint,
			b.Title, b.SortTitle, b.Subtitle, mustJSON(b.Authors), b.SortAuthor, b.Series, b.SeriesIndex,
			b.Year, b.Month, b.DateSource, b.Language, b.Description, b.Publisher, mustJSON(b.Identifiers),
			b.PageCount, b.PrintPageCount, b.WordCount, b.ReadingDirection, layoutOrDefault(b.Layout), mustJSON(b.TOC), mustJSON(b.Spine), mustJSON(b.Pages),
			b.HasCover, max(b.ExtractVersion, 1), creditsJSON(b.Credits), now,
			b.SeriesID, b.Volume, b.Chapter, b.Special, mustJSON(b.Tagged), MinAge(b.Credits.AgeRating), id)
		if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM scan_errors WHERE library_id = ? AND rel_path = ?`, b.LibraryID, b.RelPath); err != nil {
			return err
		}
		// Finding a book's entry in the search index takes reading all of it, so it's only
		// replaced when it changes (B16.11).
		if added {
			err = addTitle(ctx, tx, id)
		} else if now, nerr := searchedAs(ctx, tx, id); nerr != nil {
			err = nerr
		} else if now != searched {
			err = indexTitle(ctx, tx, id)
		}
		if err == nil {
			err = indexTerms(ctx, tx, b)
		}
		if err == nil && passages != nil {
			err = replacePassages(ctx, tx, id, b.Fingerprint, *passages)
		}
		return err
	})
	return b.ID, err
}

// MissingWithFingerprint reports whether a book whose file is gone had this fingerprint.
func (s *Store) MissingWithFingerprint(ctx context.Context, fingerprint string) (found bool, err error) {
	err = s.DB.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM books WHERE fingerprint = ? AND missing_since IS NOT NULL)`, fingerprint).Scan(&found)
	return found, err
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

// RetryScanErrors has the next scan read a library's unreadable files again, or just the
// one at relPath. They stay listed until they're read. It returns how many there are.
func (s *Store) RetryScanErrors(ctx context.Context, libraryID int64, relPath string) (int64, error) {
	res, err := s.DB.ExecContext(ctx, `UPDATE scan_errors SET mtime = -1 WHERE library_id = ? AND (? = '' OR rel_path = ?)`, libraryID, relPath, relPath)
	if err != nil {
		return 0, err
	}
	return res.RowsAffected()
}

type ScanError struct {
	LibraryID int64  `json:"libraryId"`
	Library   string `json:"library"`
	Path      string `json:"path"`
	Error     string `json:"error"`
	SeenAt    int64  `json:"seenAt"`
}

func (s *Store) ScanErrors(ctx context.Context) ([]ScanError, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT l.id, l.name, e.rel_path, e.error, e.seen_at FROM scan_errors e JOIN libraries l ON l.id = e.library_id WHERE l.removed_at IS NULL ORDER BY l.name, e.rel_path`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []ScanError{}
	for rows.Next() {
		var e ScanError
		if err := rows.Scan(&e.LibraryID, &e.Library, &e.Path, &e.Error, &e.SeenAt); err != nil {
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

// NoSeries as a SeriesID lists the books that are in no series.
const NoSeries = "none"

type ListOptions struct {
	UserID     int64
	Status     string // "", reading, want, finished
	Collection string // exact collection name
	Series     string // exact indexed series name
	SeriesID   string // a series' record, or NoSeries
	LibraryID  int64  // 0 = all accessible
	ListID     string // a reading list, in its order whatever Sort says. Whether the reader may see the list is for the caller to check.
	Query      string // full-text over title/author/series
	SearchText bool   // include indexed book text and passage snippets in results
	Sort       string // recent (default) | title | author | progress | added | published | grouped
	// Comics from one decade (1960 = 1960–1969), or Undated comics; Year narrows
	// further. Only comics have decades (backlog-comics C3.1).
	Decade  int
	Undated bool
	Year    int
	// Filters that combine (B10.5). Kind is a library's; Format is a book's, or "comics".
	Kind, Format       string
	Terms              []Term
	YearFrom, YearTo   int
	Language           string
	PagesMin, PagesMax int
	Rating             int // the reader's own, at least this
	// Home leaves out libraries set not to show on Home.
	Home   bool
	Cursor string
	Offset int // for page-number clients; a supplied Cursor takes precedence
	Limit  int // default 50, max 500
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

	where, args := listWhere(ctx, o)
	where, args = o.dates(where, args)
	query := ftsQuery(o.Query)
	from := ` FROM books b LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ? WHERE ` + strings.Join(where, " AND ")
	order, orderArgs := o.order()

	var res ListResult
	if err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*)`+from, args...).Scan(&res.Total); err != nil {
		return res, err
	}
	if o.ListID != "" {
		order = "(SELECT MIN(e.pos) FROM reading_list_entries e WHERE e.list_id = ? AND e.book_id = b.id)"
		orderArgs = []any{o.ListID}
	}
	args = append(args, orderArgs...)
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

// dates adds the decade and year a listing is narrowed to.
func (o ListOptions) dates(where []string, args []any) ([]string, []any) {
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
	return where, args
}

// order is how the listing is sorted, with its args. A search of the books' text puts the books
// whose title, author or series matches first: a common word is in the text of hundreds.
func (o ListOptions) order() (string, []any) {
	order := listOrder(o.Sort)
	if query := ftsQuery(o.Query); query != "" && o.SearchText {
		return "b.id NOT IN (SELECT book_id FROM books_fts WHERE books_fts MATCH ?), " + order, []any{query}
	}
	return order, nil
}

func listOrder(sort string) string {
	if order := listOrders[sort]; order != "" {
		return order
	}
	return listOrders["recent"]
}

var listOrders = map[string]string{
	"recent":   "COALESCE(ub.last_opened_at, 0) DESC, b.added_at DESC, b.sort_title",
	"added":    "b.added_at DESC, b.sort_title",
	"title":    "b.sort_title COLLATE NOCASE",
	"author":   "b.sort_author COLLATE NOCASE, b.series COLLATE NOCASE, b.series_index, b.sort_title COLLATE NOCASE",
	"progress": "COALESCE(ub.total_progression, 0) DESC, b.sort_title COLLATE NOCASE",
	"series":   seriesOrder,
	// As published, which is the chronology's reading order.
	"published": "b.year IS NULL, b.year, COALESCE(b.month, 0), b.series COLLATE NOCASE, b.series_index, b.sort_title COLLATE NOCASE",
	// Each series together, its issues in order.
	"grouped": "b.series = '', b.series COLLATE NOCASE, " + seriesOrder,
}

// BookAfter is the book that follows id in the listing o describes, or ErrNotFound at
// its end or when the listing doesn't hold it.
func (s *Store) BookAfter(ctx context.Context, o ListOptions, id string) (*BookWithState, error) {
	where, args := listWhere(ctx, o)
	where, args = o.dates(where, args)
	order, orderArgs := o.order()
	args = append(orderArgs, args...) // the order comes before the filters here
	var next sql.NullString
	err := s.DB.QueryRowContext(ctx, `SELECT next FROM (SELECT b.id, LEAD(b.id) OVER (ORDER BY `+order+`, b.id) AS next
		FROM books b LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ? WHERE `+strings.Join(where, " AND ")+`) WHERE id = ?`,
		append(args, id)...).Scan(&next)
	if errors.Is(err, sql.ErrNoRows) || err == nil && !next.Valid {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	return s.BookForUser(ctx, o.UserID, next.String)
}

const comicFormats = "b.format IN ('cbz', 'cbr', 'cb7', 'cbt', 'images')"

// listWhere is what every listing shares: present, listed once, accessible, and the
// shelf, collection, library, series and search filters. Its args start with the user id
// for the LEFT JOIN on user_books.
func listWhere(ctx context.Context, o ListOptions) ([]string, []any) {
	// A copy of an issue that's listed under another book isn't listed itself (C2.3).
	where := []string{"b.missing_since IS NULL", "b.duplicate_of IS NULL", listed(ctx, o.UserID)}
	args := []any{o.UserID}
	if o.Status == "unread" {
		where = append(where, "COALESCE(ub.status, 'want') = 'want' AND ub.last_opened_at IS NULL AND COALESCE(ub.total_progression, 0) = 0")
	} else if o.Status != "" {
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
	if o.SeriesID == NoSeries {
		where = append(where, "COALESCE(b.series_id, '') = ''")
	} else if o.SeriesID != "" {
		where = append(where, "b.series_id = ?")
		args = append(args, o.SeriesID)
	}
	if o.ListID != "" {
		where = append(where, "b.id IN (SELECT book_id FROM reading_list_entries WHERE list_id = ?)")
		args = append(args, o.ListID)
	}
	where, args = o.filter(where, args)
	if o.Home {
		where = append(where, "b.library_id NOT IN (SELECT id FROM libraries WHERE on_home = 0)")
	}
	if query := ftsQuery(o.Query); query != "" {
		match := "b.id IN (SELECT book_id FROM books_fts WHERE books_fts MATCH ?)"
		args = append(args, query)
		if o.SearchText {
			match = "(" + match + ` OR b.id IN (SELECT p.book_id FROM book_text_fts
				JOIN book_passages p ON p.id = book_text_fts.rowid WHERE book_text_fts MATCH ?))`
			args = append(args, query)
		}
		where = append(where, match)
		if o.LibraryID == 0 { // a search of every library skips those set to stay out of it
			where = append(where, "b.library_id NOT IN (SELECT id FROM libraries WHERE in_search = 0)")
		}
	}
	return where, args
}

// DecadeCount is how many comics a decade (1960 = 1960–1969) holds.
type DecadeCount struct {
	Decade int `json:"decade"`
	Count  int `json:"count"`
}

// Decades counts the comics a listing with o's shelf, collection, library,
// series and search filters would show, by decade, and those without a date (C3.1). Only
// decades with comics in them are returned, earliest first.
func (s *Store) Decades(ctx context.Context, o ListOptions) ([]DecadeCount, int, error) {
	where, args := listWhere(ctx, o)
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

// BookForUser returns a book with the user's state, or ErrNotFound if missing or not accessible.
func (s *Store) BookForUser(ctx context.Context, userID int64, id string) (*BookWithState, error) {
	row := s.DB.QueryRowContext(ctx, `SELECT `+bookColumns+`, COALESCE(ub.status, ''), COALESCE(ub.locator, ''),
		COALESCE(ub.total_progression, 0), ub.last_opened_at, ub.progress_updated_at
		FROM books b LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ?
		WHERE b.id = ? AND b.missing_since IS NULL AND `+visibleTo(userID), userID, id)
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

// AddedBook is a book that just arrived.
type AddedBook struct{ ID, Title, Series, Library string }

// LatestAdded marks a point after which new books come, for AddedSince.
func (s *Store) LatestAdded(ctx context.Context) (int64, error) {
	var last int64
	err := s.DB.QueryRowContext(ctx, `SELECT COALESCE(MAX(rowid), 0) FROM books`).Scan(&last)
	return last, err
}

// AddedSince lists the books of a library that came after LatestAdded, in their order.
func (s *Store) AddedSince(ctx context.Context, libraryID, since int64) ([]AddedBook, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT b.id, b.title, COALESCE(b.series, ''), l.name FROM books b JOIN libraries l ON l.id = b.library_id
		WHERE b.library_id = ? AND b.rowid > ? AND b.missing_since IS NULL AND b.hidden = 0 AND b.duplicate_of IS NULL
		ORDER BY b.sort_title COLLATE NOCASE`, libraryID, since)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []AddedBook
	for rows.Next() {
		var b AddedBook
		if err := rows.Scan(&b.ID, &b.Title, &b.Series, &b.Library); err != nil {
			return nil, err
		}
		out = append(out, b)
	}
	return out, rows.Err()
}
