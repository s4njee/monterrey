package store

import (
	"context"
	"database/sql"
	"errors"
)

// Recognition states: waiting covers a book whose turn it is too, so work that
// was cut off by a restart goes on from the page it had reached.
const (
	RecognitionWaiting = "waiting"
	RecognitionStopped = "stopped"
	RecognitionDone    = "done"
	RecognitionFailed  = "failed"
)

// Recognition is how far reading a scanned PDF's text has come (B6.8).
type Recognition struct {
	State    string `json:"state"`
	Page     int    `json:"page"`
	Language string `json:"language,omitempty"`
	Error    string `json:"error,omitempty"`
	// Found counts the pages text was found on.
	Found int `json:"found"`
}

// Recognition returns ErrNotFound for a book that was never asked for.
func (s *Store) Recognition(ctx context.Context, bookID string) (*Recognition, error) {
	var r Recognition
	err := s.DB.QueryRowContext(ctx, `SELECT state, page, language, error,
		(SELECT COUNT(*) FROM recognised_pages p WHERE p.book_id = r.book_id AND p.body <> '')
		FROM recognitions r WHERE book_id = ?`, bookID).Scan(&r.State, &r.Page, &r.Language, &r.Error, &r.Found)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return &r, err
}

// RequestRecognition queues a book, going on after a stop. Another language, or
// a changed file, starts again from the first page.
func (s *Store) RequestRecognition(ctx context.Context, b *Book, language string) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		var fingerprint, was, state string
		err := tx.QueryRowContext(ctx, "SELECT fingerprint, language, state FROM recognitions WHERE book_id = ?", b.ID).
			Scan(&fingerprint, &was, &state)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		if err == nil && (fingerprint != b.Fingerprint || was != language || state == RecognitionDone) {
			if err := removeRecognised(ctx, tx, b.ID); err != nil {
				return err
			}
		}
		_, err = tx.ExecContext(ctx, `INSERT INTO recognitions (book_id, fingerprint, language, state, updated_at)
			VALUES (?, ?, ?, 'waiting', ?)
			ON CONFLICT (book_id) DO UPDATE SET state = 'waiting', error = '', updated_at = excluded.updated_at`,
			b.ID, b.Fingerprint, language, s.nowUnix())
		return err
	})
}

// NextRecognition is the waiting book asked for first.
func (s *Store) NextRecognition(ctx context.Context) (bookID, language string, page int, err error) {
	err = s.DB.QueryRowContext(ctx, `SELECT r.book_id, r.language, r.page FROM recognitions r JOIN books b ON b.id = r.book_id
		WHERE r.state = 'waiting' AND b.missing_since IS NULL AND b.fingerprint = r.fingerprint
		ORDER BY r.updated_at, r.rowid LIMIT 1`).Scan(&bookID, &language, &page)
	if errors.Is(err, sql.ErrNoRows) {
		err = ErrNotFound
	}
	return
}

// SaveRecognised keeps a page's text and makes it searchable. It returns false
// when the book is no longer wanted: stopped, deleted or changed meanwhile.
func (s *Store) SaveRecognised(ctx context.Context, b *Book, page int, body string, passages []Passage) (bool, error) {
	wanted := true
	err := s.tx(ctx, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx, `UPDATE recognitions SET page = ? WHERE book_id = ? AND state = 'waiting'
			AND fingerprint = ? AND EXISTS (SELECT 1 FROM books WHERE id = ? AND fingerprint = ?)`,
			page, b.ID, b.Fingerprint, b.ID, b.Fingerprint)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			wanted = false
			return nil
		}
		if body == "" {
			return nil
		}
		if _, err := tx.ExecContext(ctx, "INSERT OR REPLACE INTO recognised_pages (book_id, page, body) VALUES (?, ?, ?)",
			b.ID, page, body); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM book_passages WHERE book_id = ? AND position = ? AND recognised = 1",
			b.ID, page); err != nil {
			return err
		}
		return insertPassages(ctx, tx, b.ID, passages, true)
	})
	return wanted, err
}

// EndRecognition ends a waiting book's turn; one stopped meanwhile stays so.
func (s *Store) EndRecognition(ctx context.Context, bookID, state, message string) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE recognitions SET state = ?, error = ?, updated_at = ?
		WHERE book_id = ? AND state = 'waiting'`, state, message, s.nowUnix(), bookID)
	return err
}

// RemoveRecognition deletes a book's recognised text and forgets it was asked for.
func (s *Store) RemoveRecognition(ctx context.Context, bookID string) error {
	return s.tx(ctx, func(tx *sql.Tx) error { return removeRecognised(ctx, tx, bookID) })
}

func removeRecognised(ctx context.Context, tx *sql.Tx, bookID string) error {
	for _, q := range []string{
		"DELETE FROM book_passages WHERE book_id = ? AND recognised = 1",
		"DELETE FROM recognised_pages WHERE book_id = ?",
		"DELETE FROM recognitions WHERE book_id = ?",
	} {
		if _, err := tx.ExecContext(ctx, q, bookID); err != nil {
			return err
		}
	}
	return nil
}

// RecognisedPage is the text recognised on a page, "" when there's none.
func (s *Store) RecognisedPage(ctx context.Context, bookID string, page int) (string, error) {
	var body string
	err := s.DB.QueryRowContext(ctx, "SELECT body FROM recognised_pages WHERE book_id = ? AND page = ?", bookID, page).Scan(&body)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return body, err
}
