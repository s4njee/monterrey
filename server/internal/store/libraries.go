package store

import (
	"context"
	"database/sql"
)

type Library struct {
	ID             int64  `json:"id"`
	Name           string `json:"name"`
	Root           string `json:"root"`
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

// SyncLibraries makes the libraries table match configuration (by name) and returns
// name -> id. Libraries removed from config are deleted with their books.
func (s *Store) SyncLibraries(ctx context.Context, libs map[string]string) (map[string]int64, error) {
	ids := map[string]int64{}
	err := s.tx(ctx, func(tx *sql.Tx) error {
		for name, root := range libs {
			if _, err := tx.ExecContext(ctx, `INSERT INTO libraries (name, root) VALUES (?, ?)
				ON CONFLICT (name) DO UPDATE SET root = excluded.root`, name, root); err != nil {
				return err
			}
			var id int64
			if err := tx.QueryRowContext(ctx, `SELECT id FROM libraries WHERE name = ?`, name).Scan(&id); err != nil {
				return err
			}
			ids[name] = id
		}
		rows, err := tx.QueryContext(ctx, `SELECT id, name FROM libraries`)
		if err != nil {
			return err
		}
		var stale []int64
		for rows.Next() {
			var id int64
			var name string
			if err := rows.Scan(&id, &name); err != nil {
				rows.Close()
				return err
			}
			if _, ok := libs[name]; !ok {
				stale = append(stale, id)
			}
		}
		rows.Close()
		for _, id := range stale {
			if _, err := tx.ExecContext(ctx, `DELETE FROM books_fts WHERE book_id IN (SELECT id FROM books WHERE library_id = ?)`, id); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, `DELETE FROM libraries WHERE id = ?`, id); err != nil {
				return err
			}
		}
		return nil
	})
	return ids, err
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
	rows, err := s.DB.QueryContext(ctx, `SELECT l.id, l.name, l.root, l.scan_started_at, l.scan_finished_at, COALESCE(l.scan_error, ''),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND missing_since IS NULL AND duplicate_of IS NULL),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND missing_since IS NOT NULL),
		(SELECT COUNT(*) FROM scan_errors WHERE library_id = l.id),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND format IN ('cbz', 'cbr') AND missing_since IS NULL AND duplicate_of IS NULL AND year IS NULL),
		(SELECT COUNT(*) FROM books WHERE library_id = l.id AND missing_since IS NULL AND duplicate_of IS NOT NULL)
		FROM libraries l
		WHERE ? = 0 OR NOT EXISTS (SELECT 1 FROM user_libraries WHERE user_id = ?)
		   OR l.id IN (SELECT library_id FROM user_libraries WHERE user_id = ?)
		ORDER BY l.name`, userID, userID, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Library{}
	for rows.Next() {
		var l Library
		if err := rows.Scan(&l.ID, &l.Name, &l.Root, &l.ScanStartedAt, &l.ScanFinishedAt, &l.ScanError, &l.Books, &l.Missing, &l.Errors, &l.Undated, &l.Duplicates); err != nil {
			return nil, err
		}
		out = append(out, l)
	}
	return out, rows.Err()
}
