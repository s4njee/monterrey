package store

import (
	"context"
	"database/sql"
	"errors"
	"path/filepath"
	"strings"
	"time"
)

// Kinds of library (SRV-8).
const (
	KindBooks  = "books"
	KindComics = "comics"
	KindManga  = "manga"
)

// ValidKind reports whether kind is one of the kinds of library.
func ValidKind(kind string) bool { return kind == KindBooks || kind == KindComics || kind == KindManga }

// Where a library is set up: MONTERREY_LIBRARIES, or Admin in the browser (SRV-2).
const (
	SourceEnv = "env"
	SourceWeb = "web"
)

// EnvLibrary is a library named in MONTERREY_LIBRARIES.
type EnvLibrary struct {
	Name, Root, Kind string
}

// LibraryOptions are a library's settings in Admin besides its name, folders and kind,
// like Kavita's.
type LibraryOptions struct {
	// Formats are the formats the library lists (epub, pdf, cbz, cbr); empty lists every one.
	Formats []string `json:"formats"`
	// Exclude holds patterns of files and folders the scan skips.
	Exclude []string `json:"exclude"`
	// Watch starts a scan when files change; periodic scans run either way.
	Watch bool `json:"watch"`
	// OnHome puts the library's books on Home's shelf.
	OnHome bool `json:"onHome"`
	// InSearch has a search across every library look in this one.
	InSearch bool `json:"inSearch"`
	// ScanInterval is the seconds between scans: ScanDefault follows the server's setting
	// (MONTERREY_SCAN_INTERVAL), and 0 is never.
	ScanInterval int64 `json:"scanInterval"`
}

// ScanDefault has a library scanned as often as the server's setting says.
const ScanDefault = -1

// DefaultLibraryOptions lists every format, skips nothing, watches for changes, and
// shows the library on Home and in search.
func DefaultLibraryOptions() LibraryOptions {
	return LibraryOptions{Formats: []string{}, Exclude: []string{}, Watch: true, OnHome: true, InSearch: true, ScanInterval: ScanDefault}
}

type Library struct {
	ID     int64  `json:"id"`
	Name   string `json:"name"`
	Root   string `json:"root"`
	Source string `json:"source"` // "env" or "web"
	Kind   string `json:"kind"`   // "books", "comics" or "manga"
	// Folders are the library's folders: Root split at each ";".
	Folders []string `json:"folders"`
	LibraryOptions
	// CoverAt is when its own cover was last set; 0 without one.
	CoverAt        int64  `json:"coverAt,omitempty"`
	ScanStartedAt  *int64 `json:"scanStartedAt,omitempty"`
	ScanFinishedAt *int64 `json:"scanFinishedAt,omitempty"`
	ScanError      string `json:"scanError,omitempty"`
	Books          int    `json:"books"`
	Missing        int    `json:"missing"`
	Errors         int    `json:"errors"`
	// Undated comics have no cover date; duplicates are copies of an issue that is
	// listed once (backlog-comics C2.2, C2.3). Neither counts for non-comics.
	Undated    int `json:"undated"`
	Duplicates int `json:"duplicates"`
}

// SyncLibraries makes the libraries from MONTERREY_LIBRARIES match configuration (by
// name) and returns name -> id. A new one gets its kind from configuration; after that the
// kind is changed in Admin. A library dropped from configuration isn't deleted: it becomes
// a library managed in the browser, with its books and everyone's reading history, and an
// admin can remove it there (SRV-2).
func (s *Store) SyncLibraries(ctx context.Context, libs []EnvLibrary) (map[string]int64, error) {
	ids := map[string]int64{}
	err := s.tx(ctx, func(tx *sql.Tx) error {
		names := make([]any, 0, len(libs))
		for _, lib := range libs {
			kind := lib.Kind
			if !ValidKind(kind) {
				kind = KindBooks
			}
			if _, err := tx.ExecContext(ctx, `INSERT INTO libraries (name, root, source, kind) VALUES (?, ?, 'env', ?)
				ON CONFLICT (name) DO UPDATE SET root = excluded.root, source = 'env', removed_at = NULL,
					-- a comics-only library (MONTERREY_COMIC_LIBRARIES) is never kept as Books
					kind = CASE WHEN libraries.kind = 'books' AND excluded.kind = 'comics' THEN 'comics' ELSE libraries.kind END`,
				lib.Name, lib.Root, kind); err != nil {
				return err
			}
			var id int64
			if err := tx.QueryRowContext(ctx, `SELECT id FROM libraries WHERE name = ?`, lib.Name).Scan(&id); err != nil {
				return err
			}
			ids[lib.Name] = id
			names = append(names, lib.Name)
		}
		_, err := tx.ExecContext(ctx, `UPDATE libraries SET source = 'web' WHERE source = 'env'`+
			notIn("name", len(names)), names...)
		return err
	})
	return ids, err
}

// libraryColumns are read by scanLibrary.
const libraryColumns = `l.id, l.name, l.root, l.source, l.kind, l.formats, l.exclude, l.watch, l.on_home, l.in_search, l.scan_interval, l.cover_at`

type rowScanner interface{ Scan(...any) error }

// scanLibrary reads libraryColumns, then extra.
func scanLibrary(row rowScanner, l *Library, extra ...any) error {
	var formats, exclude string
	dest := append([]any{&l.ID, &l.Name, &l.Root, &l.Source, &l.Kind, &formats, &exclude, &l.Watch, &l.OnHome, &l.InSearch, &l.ScanInterval, &l.CoverAt}, extra...)
	if err := row.Scan(dest...); err != nil {
		return err
	}
	l.Folders = splitList(l.Root, ";")
	l.Formats = splitList(formats, ",")
	l.Exclude = splitList(exclude, "\n")
	return nil
}

// splitList splits s at sep, trimmed, without empty items.
func splitList(s, sep string) []string {
	out := []string{}
	for _, item := range strings.Split(s, sep) {
		if item = strings.TrimSpace(item); item != "" {
			out = append(out, item)
		}
	}
	return out
}

// notIn is " AND column NOT IN (?, ...)" for n values, or "" when n is 0.
func notIn(column string, n int) string {
	if n == 0 {
		return ""
	}
	return " AND " + column + " NOT IN (" + strings.TrimSuffix(strings.Repeat("?, ", n), ", ") + ")"
}

// WebLibraries lists the libraries set up in the browser that aren't removed, with their
// folders (as Spec writes them) and settings.
func (s *Store) WebLibraries(ctx context.Context) ([]Library, error) {
	return s.activeLibraries(ctx, `l.source = 'web'`)
}

// ActiveLibraries lists every library that isn't removed, with its settings but without
// counts.
func (s *Store) ActiveLibraries(ctx context.Context) ([]Library, error) {
	return s.activeLibraries(ctx, "1")
}

func (s *Store) activeLibraries(ctx context.Context, where string) ([]Library, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT `+libraryColumns+` FROM libraries l WHERE `+where+` AND l.removed_at IS NULL ORDER BY l.id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Library
	for rows.Next() {
		var l Library
		if err := scanLibrary(rows, &l); err != nil {
			return nil, err
		}
		out = append(out, l)
	}
	return out, rows.Err()
}

// Library returns one library that isn't removed (without counts).
func (s *Store) Library(ctx context.Context, id int64) (*Library, error) {
	var l Library
	err := scanLibrary(s.DB.QueryRowContext(ctx, `SELECT `+libraryColumns+` FROM libraries l WHERE l.id = ? AND l.removed_at IS NULL`, id), &l)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	return &l, nil
}

// CreateLibrary adds a library set up in the browser. A removed library with the same
// folders comes back instead, with its books and reading history. ErrConflict means the
// name is taken.
func (s *Store) CreateLibrary(ctx context.Context, name, root, kind string, o LibraryOptions) (*Library, error) {
	formats, exclude := strings.Join(o.Formats, ","), strings.Join(o.Exclude, "\n")
	var id int64
	err := s.tx(ctx, func(tx *sql.Tx) error {
		var taken int64
		err := tx.QueryRowContext(ctx, `SELECT id FROM libraries WHERE name = ? COLLATE NOCASE AND removed_at IS NULL`, name).Scan(&taken)
		if err == nil {
			return ErrConflict
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		// A removed library keeps its name until it's back; free it for this one.
		if _, err := tx.ExecContext(ctx, `UPDATE libraries SET name = name || ' (removed ' || id || ')'
			WHERE name = ? COLLATE NOCASE AND removed_at IS NOT NULL AND root != ?`, name, root); err != nil {
			return err
		}
		err = tx.QueryRowContext(ctx, `SELECT id FROM libraries WHERE root = ? AND removed_at IS NOT NULL ORDER BY removed_at DESC LIMIT 1`, root).Scan(&id)
		if err == nil {
			_, err = tx.ExecContext(ctx, `UPDATE libraries SET name = ?, kind = ?, source = 'web', removed_at = NULL,
				formats = ?, exclude = ?, watch = ?, on_home = ?, in_search = ?, scan_interval = ? WHERE id = ?`,
				name, kind, formats, exclude, o.Watch, o.OnHome, o.InSearch, o.ScanInterval, id)
			return err
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		return tx.QueryRowContext(ctx, `INSERT INTO libraries (name, root, source, kind, formats, exclude, watch, on_home, in_search, scan_interval)
			VALUES (?, ?, 'web', ?, ?, ?, ?, ?, ?, ?) RETURNING id`,
			name, root, kind, formats, exclude, o.Watch, o.OnHome, o.InSearch, o.ScanInterval).Scan(&id)
	})
	if err != nil {
		return nil, err
	}
	return s.Library(ctx, id)
}

// LibraryUpdate is a change to a library; nil fields stay as they are.
type LibraryUpdate struct {
	Name, Kind *string
	// Root is the library's new folders, as Spec writes them. When the folder its book
	// paths are relative to moves from OldBase to NewBase, the paths are rewritten, so
	// adding or removing a folder keeps every book's id and reading history.
	Root             *string
	OldBase, NewBase string
	Options          *LibraryOptions
}

// UpdateLibrary changes a library's name, kind, folders and settings.
func (s *Store) UpdateLibrary(ctx context.Context, id int64, u LibraryUpdate) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		if u.Name != nil {
			var taken int64
			err := tx.QueryRowContext(ctx, `SELECT id FROM libraries WHERE name = ? COLLATE NOCASE AND id != ? AND removed_at IS NULL`, *u.Name, id).Scan(&taken)
			if err == nil {
				return ErrConflict
			}
			if !errors.Is(err, sql.ErrNoRows) {
				return err
			}
			if _, err := tx.ExecContext(ctx, `UPDATE libraries SET name = name || ' (removed ' || id || ')'
				WHERE name = ? COLLATE NOCASE AND id != ? AND removed_at IS NOT NULL`, *u.Name, id); err != nil {
				return err
			}
		}
		var formats, exclude *string
		var watch, onHome, inSearch *bool
		var every *int64
		if o := u.Options; o != nil {
			f, e := strings.Join(o.Formats, ","), strings.Join(o.Exclude, "\n")
			formats, exclude, watch, onHome, inSearch, every = &f, &e, &o.Watch, &o.OnHome, &o.InSearch, &o.ScanInterval
		}
		res, err := tx.ExecContext(ctx, `UPDATE libraries SET name = COALESCE(?, name), kind = COALESCE(?, kind),
			root = COALESCE(?, root), formats = COALESCE(?, formats), exclude = COALESCE(?, exclude),
			watch = COALESCE(?, watch), on_home = COALESCE(?, on_home), in_search = COALESCE(?, in_search),
			scan_interval = COALESCE(?, scan_interval)
			WHERE id = ? AND removed_at IS NULL`, u.Name, u.Kind, u.Root, formats, exclude, watch, onHome, inSearch, every, id)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ErrNotFound
		}
		if u.Root != nil && u.OldBase != u.NewBase && u.OldBase != "" && u.NewBase != "" {
			return rebase(ctx, tx, id, u.OldBase, u.NewBase)
		}
		return nil
	})
}

// rebase rewrites a library's book paths, relative to from, to be relative to to. A book
// that is no longer under to gets a path starting "../", which no scan sees, so it is
// marked missing; if its folder comes back, its path does too.
func rebase(ctx context.Context, tx *sql.Tx, id int64, from, to string) error {
	for _, table := range []string{"books", "scan_errors"} {
		rows, err := tx.QueryContext(ctx, `SELECT DISTINCT rel_path FROM `+table+` WHERE library_id = ?`, id)
		if err != nil {
			return err
		}
		var paths []string
		for rows.Next() {
			var p string
			if err := rows.Scan(&p); err != nil {
				rows.Close()
				return err
			}
			paths = append(paths, p)
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		// Each path is first written with a \x01 in front, so a new path never meets an old
		// one that hasn't moved yet (UNIQUE), then the marks are taken off together.
		for _, p := range paths {
			moved, err := filepath.Rel(to, filepath.Join(from, filepath.FromSlash(p)))
			if err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, `UPDATE `+table+` SET rel_path = ? WHERE library_id = ? AND rel_path = ?`,
				"\x01"+filepath.ToSlash(moved), id, p); err != nil {
				return err
			}
		}
		if _, err := tx.ExecContext(ctx, `UPDATE `+table+` SET rel_path = substr(rel_path, 2)
			WHERE library_id = ? AND substr(rel_path, 1, 1) = char(1)`, id); err != nil {
			return err
		}
	}
	return nil
}

// SetLibraryCover records that a library's own cover was set just now, or removed.
func (s *Store) SetLibraryCover(ctx context.Context, id int64, has bool) error {
	at := int64(0)
	if has {
		at = time.Now().UnixMilli() // covers replaced within a second need different addresses
	}
	res, err := s.DB.ExecContext(ctx, `UPDATE libraries SET cover_at = ? WHERE id = ? AND removed_at IS NULL`, at, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

// RemoveLibrary hides a library. Its books are marked missing, not deleted, so adding the
// same folder again (CreateLibrary) brings them back with everyone's reading history.
func (s *Store) RemoveLibrary(ctx context.Context, id int64) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		now := s.nowUnix()
		res, err := tx.ExecContext(ctx, `UPDATE libraries SET removed_at = ? WHERE id = ? AND removed_at IS NULL`, now, id)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ErrNotFound
		}
		// Access rows stay: deleting a reader's only one would show them every library.
		_, err = tx.ExecContext(ctx, `UPDATE books SET missing_since = ? WHERE library_id = ? AND missing_since IS NULL`, now, id)
		return err
	})
}

func (s *Store) ScanStarted(ctx context.Context, id int64) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE libraries SET scan_started_at = ?, scan_error = NULL WHERE id = ?`, s.nowUnix(), id)
	return err
}

func (s *Store) ScanFinished(ctx context.Context, id int64, scanErr error) error {
	var msg any
	if scanErr != nil {
		msg = scanErr.Error()
	}
	_, err := s.DB.ExecContext(ctx, `UPDATE libraries SET scan_finished_at = ?, scan_error = ? WHERE id = ?`, s.nowUnix(), msg, id)
	return err
}

// Libraries lists libraries with book, missing and error counts. If userID is
// non-zero, only libraries that user can access are returned.
func (s *Store) Libraries(ctx context.Context, userID int64) ([]Library, error) {
	visible := ""
	if userID != 0 {
		visible = " AND " + listed(ctx, userID)
	}
	rows, err := s.DB.QueryContext(ctx, `SELECT `+libraryColumns+`, l.scan_started_at, l.scan_finished_at, COALESCE(l.scan_error, ''),
		(SELECT COUNT(*) FROM books b WHERE library_id = l.id AND missing_since IS NULL AND duplicate_of IS NULL`+visible+`),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND missing_since IS NOT NULL),
		(SELECT COUNT(*) FROM scan_errors WHERE library_id = l.id),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND format IN ('cbz', 'cbr', 'cb7', 'cbt', 'images') AND missing_since IS NULL AND duplicate_of IS NULL AND year IS NULL),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND missing_since IS NULL AND duplicate_of IS NOT NULL)
		FROM libraries l
		WHERE l.removed_at IS NULL AND NOT EXISTS (SELECT 1 FROM private_libraries WHERE user_id = ? AND library_id = l.id) AND (? = 0 OR NOT EXISTS (SELECT 1 FROM user_libraries WHERE user_id = ?)
		   OR l.id IN (SELECT library_id FROM user_libraries WHERE user_id = ?))
		ORDER BY l.name`, lockedFor(ctx, userID), userID, userID, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Library{}
	for rows.Next() {
		var l Library
		if err := scanLibrary(rows, &l, &l.ScanStartedAt, &l.ScanFinishedAt, &l.ScanError, &l.Books, &l.Missing, &l.Errors, &l.Undated, &l.Duplicates); err != nil {
			return nil, err
		}
		out = append(out, l)
	}
	return out, rows.Err()
}
