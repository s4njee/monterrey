package store

import (
	"context"
	"database/sql"
	"errors"
)

// Kindle is the address a reader's books are sent to (B12.3), or "".
func (s *Store) Kindle(ctx context.Context, userID int64) (string, error) {
	var address string
	err := s.DB.QueryRowContext(ctx, `SELECT address FROM kindles WHERE user_id = ?`, userID).Scan(&address)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return address, err
}

// SetKindle keeps the address; "" forgets it.
func (s *Store) SetKindle(ctx context.Context, userID int64, address string) error {
	q, args := `INSERT OR REPLACE INTO kindles (user_id, address) VALUES (?, ?)`, []any{userID, address}
	if address == "" {
		q, args = `DELETE FROM kindles WHERE user_id = ?`, []any{userID}
	}
	_, err := s.DB.ExecContext(ctx, q, args...)
	return err
}
