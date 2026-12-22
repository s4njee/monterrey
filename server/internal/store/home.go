package store

import (
	"context"
	"database/sql"
	"errors"
)

// ContinueReading returns the user's most recently opened unfinished book, or nil.
func (s *Store) ContinueReading(ctx context.Context, userID int64) (*BookWithState, error) {
	var id string
	err := s.DB.QueryRowContext(ctx, `SELECT ub.book_id FROM user_books ub JOIN books b ON b.id = ub.book_id
		WHERE ub.user_id = ? AND ub.last_opened_at IS NOT NULL AND COALESCE(ub.status, '') NOT IN ('finished', 'stopped') AND b.missing_since IS NULL AND `+accessClause+`
		ORDER BY ub.last_opened_at DESC, ub.opened_updated_at DESC, b.id LIMIT 1`, userID, userID, userID).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	b, err := s.BookForUser(ctx, userID, id)
	if errors.Is(err, ErrNotFound) {
		return nil, nil // no longer accessible
	}
	return b, err
}

// StatusCounts returns how many accessible books the user has per status.
func (s *Store) StatusCounts(ctx context.Context, userID int64) (map[string]int, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT ub.status, COUNT(*) FROM user_books ub JOIN books b ON b.id = ub.book_id
		WHERE ub.user_id = ? AND ub.status IS NOT NULL AND b.missing_since IS NULL AND `+accessClause+` GROUP BY ub.status`,
		userID, userID, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]int{"reading": 0, "want": 0, "finished": 0, "stopped": 0}
	for rows.Next() {
		var st string
		var n int
		if err := rows.Scan(&st, &n); err != nil {
			return nil, err
		}
		out[st] = n
	}
	return out, rows.Err()
}

type CollectionSummary struct {
	Name  string `json:"name"`
	Books int    `json:"books"`
}

// Collections lists memberships visible in the user's current libraries.
func (s *Store) Collections(ctx context.Context, userID int64) ([]CollectionSummary, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT c.item_id, COUNT(*)
		FROM sync_items c JOIN books b ON b.id = c.book_id
		WHERE c.user_id = ? AND c.kind = 'collection' AND b.missing_since IS NULL
		AND json_extract(c.payload, '$.deleted') IS NOT 1 AND `+accessClause+`
		GROUP BY c.item_id ORDER BY c.item_id COLLATE NOCASE, c.item_id`, userID, userID, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	collections := []CollectionSummary{}
	for rows.Next() {
		var collection CollectionSummary
		if err := rows.Scan(&collection.Name, &collection.Books); err != nil {
			return nil, err
		}
		collections = append(collections, collection)
	}
	return collections, rows.Err()
}

// SetUserBook applies a local server operation using the server clock.
func (s *Store) SetUserBook(ctx context.Context, userID int64, bookID string, status *string, opened, setStatus bool) error {
	_, err := s.SetSyncedBookState(ctx, userID, bookID, status, opened, setStatus, 0)
	return err
}
