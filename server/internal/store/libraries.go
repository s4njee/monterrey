package store

import (
	"context"
	"database/sql"
	"errors"
	"strings"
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

type Library struct {
	ID             int64  `json:"id"`
	Name           string `json:"name"`
	Root           string `json:"root"`
	Source         string `json:"source"` // "env" or "web"
	Kind           string `json:"kind"`   // "books", "comics" or "manga"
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

// notIn is " AND column NOT IN (?, ...)" for n values, or "" when n is 0.
func notIn(column string, n int) string {
	if n == 0 {
		return ""
	}
	return " AND " + column + " NOT IN (" + strings.TrimSuffix(strings.Repeat("?, ", n), ", ") + ")"
}

// WebLibraries lists the libraries set up in the browser that aren't removed: id, name
// and folders (as Spec writes them).
func (s *Store) WebLibraries(ctx context.Context) ([]Library, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id, name, root, kind FROM libraries WHERE source = 'web' AND removed_at IS NULL ORDER BY id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Library
	for rows.Next() {
		l := Library{Source: SourceWeb}
		if err := rows.Scan(&l.ID, &l.Name, &l.Root, &l.Kind); err != nil {
			return nil, err
		}
		out = append(out, l)
	}
	return out, rows.Err()
}

// Library returns one library that isn't removed (without counts).
func (s *Store) Library(ctx context.Context, id int64) (*Library, error) {
	l := Library{ID: id}
	err := s.DB.QueryRowContext(ctx, `SELECT name, root, source, kind FROM libraries WHERE id = ? AND removed_at IS NULL`, id).
		Scan(&l.Name, &l.Root, &l.Source, &l.Kind)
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
func (s *Store) CreateLibrary(ctx context.Context, name, root, kind string) (*Library, error) {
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
			_, err = tx.ExecContext(ctx, `UPDATE libraries SET name = ?, kind = ?, source = 'web', removed_at = NULL WHERE id = ?`, name, kind, id)
			return err
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		return tx.QueryRowContext(ctx, `INSERT INTO libraries (name, root, source, kind) VALUES (?, ?, 'web', ?) RETURNING id`,
			name, root, kind).Scan(&id)
	})
	if err != nil {
		return nil, err
	}
	return s.Library(ctx, id)
}

// UpdateLibrary renames a library and changes its kind (nil leaves either as it is).
func (s *Store) UpdateLibrary(ctx context.Context, id int64, name, kind *string) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		if name != nil {
			var taken int64
			err := tx.QueryRowContext(ctx, `SELECT id FROM libraries WHERE name = ? COLLATE NOCASE AND id != ? AND removed_at IS NULL`, *name, id).Scan(&taken)
			if err == nil {
				return ErrConflict
			}
			if !errors.Is(err, sql.ErrNoRows) {
				return err
			}
			if _, err := tx.ExecContext(ctx, `UPDATE libraries SET name = name || ' (removed ' || id || ')'
				WHERE name = ? COLLATE NOCASE AND id != ? AND removed_at IS NOT NULL`, *name, id); err != nil {
				return err
			}
		}
		res, err := tx.ExecContext(ctx, `UPDATE libraries SET name = COALESCE(?, name), kind = COALESCE(?, kind)
			WHERE id = ? AND removed_at IS NULL`, name, kind, id)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ErrNotFound
		}
		return nil
	})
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
	rows, err := s.DB.QueryContext(ctx, `SELECT l.id, l.name, l.root, l.source, l.kind, l.scan_started_at, l.scan_finished_at, COALESCE(l.scan_error, ''),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND missing_since IS NULL AND duplicate_of IS NULL),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND missing_since IS NOT NULL),
		(SELECT COUNT(*) FROM scan_errors WHERE library_id = l.id),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND format IN ('cbz', 'cbr') AND missing_since IS NULL AND duplicate_of IS NULL AND year IS NULL),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND missing_since IS NULL AND duplicate_of IS NOT NULL)
		FROM libraries l
		WHERE l.removed_at IS NULL AND (? = 0 OR NOT EXISTS (SELECT 1 FROM user_libraries WHERE user_id = ?)
		   OR l.id IN (SELECT library_id FROM user_libraries WHERE user_id = ?))
		ORDER BY l.name`, userID, userID, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Library{}
	for rows.Next() {
		var l Library
		if err := rows.Scan(&l.ID, &l.Name, &l.Root, &l.Source, &l.Kind, &l.ScanStartedAt, &l.ScanFinishedAt, &l.ScanError, &l.Books, &l.Missing, &l.Errors, &l.Undated, &l.Duplicates); err != nil {
			return nil, err
		}
		out = append(out, l)
	}
	return out, rows.Err()
}
