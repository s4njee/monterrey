package store

import (
	"context"
	"database/sql"
)

// TaskRun is the last time one of the server's tasks ran (B14.1).
type TaskRun struct {
	StartedAt int64  `json:"startedAt"` // Unix seconds
	TookMS    int64  `json:"tookMs"`
	Error     string `json:"error,omitempty"`
}

// SaveTaskRun keeps a task's latest run in place of the one before it.
func (s *Store) SaveTaskRun(ctx context.Context, task string, run TaskRun) error {
	_, err := s.DB.ExecContext(ctx, `INSERT INTO task_runs (task, started_at, took_ms, error) VALUES (?, ?, ?, ?)
		ON CONFLICT (task) DO UPDATE SET started_at = excluded.started_at, took_ms = excluded.took_ms, error = excluded.error`,
		task, run.StartedAt, run.TookMS, run.Error)
	return err
}

// TaskRuns are the last runs, by task.
func (s *Store) TaskRuns(ctx context.Context) (map[string]TaskRun, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT task, started_at, took_ms, error FROM task_runs`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]TaskRun{}
	for rows.Next() {
		var task string
		var run TaskRun
		if err := rows.Scan(&task, &run.StartedAt, &run.TookMS, &run.Error); err != nil {
			return nil, err
		}
		out[task] = run
	}
	return out, rows.Err()
}

// RebuildSearch makes the search indexes again from the books and text in the database.
func (s *Store) RebuildSearch(ctx context.Context) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		for _, q := range []string{
			`DELETE FROM books_fts`,
			`INSERT INTO books_fts (book_id, title, authors, series) ` + searchedBooks,
			`INSERT INTO book_text_fts(book_text_fts) VALUES ('rebuild')`,
		} {
			if _, err := tx.ExecContext(ctx, q); err != nil {
				return err
			}
		}
		return nil
	})
}

// Totals count what the server holds, for Admin and /metrics.
type Totals struct {
	Libraries  int   `json:"libraries"`
	Books      int   `json:"books"` // present, with copies of one issue counted once
	Missing    int   `json:"missing"`
	Unreadable int   `json:"unreadable"`
	Bytes      int64 `json:"bytes"` // the present books' files
	Readers    int   `json:"readers"`
	Admins     int   `json:"admins"` // of the readers
	Devices    int   `json:"devices"`
	Browsers   int   `json:"browsers"` // signed-in web sessions
}

func (s *Store) Totals(ctx context.Context) (Totals, error) {
	var t Totals
	const inLibrary = `library_id IN (SELECT id FROM libraries WHERE removed_at IS NULL)`
	const valid = `t.revoked_at IS NULL AND (t.expires_at IS NULL OR t.expires_at > ?) AND u.disabled = 0`
	now := s.nowUnix()
	err := s.DB.QueryRowContext(ctx, `SELECT
		(SELECT COUNT(*) FROM libraries WHERE removed_at IS NULL),
		(SELECT COUNT(*) FROM books WHERE missing_since IS NULL AND duplicate_of IS NULL AND `+inLibrary+`),
		(SELECT COUNT(*) FROM books WHERE missing_since IS NOT NULL AND `+inLibrary+`),
		(SELECT COUNT(*) FROM scan_errors WHERE `+inLibrary+`),
		-- an archive of several issues is one file
		(SELECT COALESCE(SUM(size), 0) FROM (SELECT MAX(size) AS size FROM books WHERE missing_since IS NULL AND `+inLibrary+` GROUP BY library_id, rel_path)),
		(SELECT COUNT(*) FROM users WHERE disabled = 0),
		(SELECT COUNT(*) FROM users WHERE disabled = 0 AND is_admin = 1),
		(SELECT COUNT(*) FROM tokens t JOIN users u ON u.id = t.user_id WHERE t.kind = 'device' AND `+valid+`),
		(SELECT COUNT(*) FROM tokens t JOIN users u ON u.id = t.user_id WHERE t.kind = 'session' AND `+valid+`)`, now, now).
		Scan(&t.Libraries, &t.Books, &t.Missing, &t.Unreadable, &t.Bytes, &t.Readers, &t.Admins, &t.Devices, &t.Browsers)
	return t, err
}

// CoverBook is a book whose cover comes from its file.
type CoverBook struct {
	ID, RelPath, Part, Format, Fingerprint, Kind string
	LibraryID, Size, MTime                       int64
	HasCover                                     bool
}

// CoverBooks lists the present books whose covers no admin chose, a file's books together.
func (s *Store) CoverBooks(ctx context.Context) ([]CoverBook, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT b.id, b.library_id, b.rel_path, b.part, b.format, b.fingerprint, l.kind, b.size, b.mtime, b.has_cover
		FROM books b JOIN libraries l ON l.id = b.library_id
		WHERE b.missing_since IS NULL AND l.removed_at IS NULL
			AND NOT EXISTS (SELECT 1 FROM book_edits e WHERE e.book_id = b.id AND e.field = 'cover')
		ORDER BY b.library_id, b.rel_path, b.part`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []CoverBook
	for rows.Next() {
		var b CoverBook
		if err := rows.Scan(&b.ID, &b.LibraryID, &b.RelPath, &b.Part, &b.Format, &b.Fingerprint, &b.Kind, &b.Size, &b.MTime, &b.HasCover); err != nil {
			return nil, err
		}
		out = append(out, b)
	}
	return out, rows.Err()
}

// CoverChanged records that a book's cover was made again and differs, so clients ask
// for it anew. A cover an admin chose meanwhile is left alone.
func (s *Store) CoverChanged(ctx context.Context, id string, has bool) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE books SET has_cover = ?, updated_at = MAX(updated_at + 1, ?) WHERE id = ?
		AND NOT EXISTS (SELECT 1 FROM book_edits WHERE book_id = books.id AND field = 'cover')`, has, s.nowUnix(), id)
	return err
}
