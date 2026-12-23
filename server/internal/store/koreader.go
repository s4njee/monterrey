package store

import (
	"context"
	"database/sql"
	"errors"
)

// KoreaderPlace is where KOReader last was in a file (B12.2).
type KoreaderPlace struct {
	Document   string // the file's hash
	Progress   string // a page number, or a path into an EPUB
	Percentage float64
	Device     string
	DeviceID   string
	UpdatedAt  int64 // Unix seconds, by the server's clock
}

// KoreaderKey is when a reader made their KOReader password and when it was last used.
type KoreaderKey struct {
	CreatedAt  int64  `json:"createdAt"`
	LastUsedAt *int64 `json:"lastUsedAt,omitempty"`
}

// maxKoreaderPlaces is how many files' places are kept for a reader; the oldest go first.
const maxKoreaderPlaces = 5000

// SetKoreaderKey makes hash the reader's KOReader password, in place of any other.
func (s *Store) SetKoreaderKey(ctx context.Context, userID int64, hash string) error {
	_, err := s.DB.ExecContext(ctx, `INSERT OR REPLACE INTO koreader_keys (user_id, key_hash, created_at) VALUES (?, ?, ?)`,
		userID, hash, s.nowUnix())
	return err
}

// RemoveKoreaderKey stops KOReader signing in. The places it sent stay.
func (s *Store) RemoveKoreaderKey(ctx context.Context, userID int64) error {
	_, err := s.DB.ExecContext(ctx, `DELETE FROM koreader_keys WHERE user_id = ?`, userID)
	return err
}

func (s *Store) KoreaderKey(ctx context.Context, userID int64) (*KoreaderKey, error) {
	var key KoreaderKey
	err := s.DB.QueryRowContext(ctx, `SELECT created_at, last_used_at FROM koreader_keys WHERE user_id = ?`, userID).
		Scan(&key.CreatedAt, &key.LastUsedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return &key, err
}

// KoreaderUser is the enabled user of that name whose KOReader password has this hash.
func (s *Store) KoreaderUser(ctx context.Context, username, hash string) (*User, error) {
	u, err := s.UserByName(ctx, username)
	if err != nil {
		return nil, err
	}
	if u.Disabled {
		return nil, ErrNotFound
	}
	result, err := s.DB.ExecContext(ctx, `UPDATE koreader_keys SET last_used_at = ? WHERE user_id = ? AND key_hash = ?`, s.nowUnix(), u.ID, hash)
	if err != nil {
		return nil, err
	}
	if n, err := result.RowsAffected(); err != nil || n == 0 {
		return nil, errors.Join(err, ErrNotFound)
	}
	return u, nil
}

// PutKoreaderPlace keeps the latest place sent, and returns when it was received.
func (s *Store) PutKoreaderPlace(ctx context.Context, userID int64, p KoreaderPlace) (int64, error) {
	now := s.nowUnix()
	return now, s.tx(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO koreader_places
			(user_id, document, progress, percentage, device, device_id, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)`,
			userID, p.Document, p.Progress, p.Percentage, p.Device, p.DeviceID, now); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `DELETE FROM koreader_places WHERE user_id = ?1 AND document IN
			(SELECT document FROM koreader_places WHERE user_id = ?1 ORDER BY updated_at DESC, document LIMIT -1 OFFSET ?2)`,
			userID, maxKoreaderPlaces)
		return err
	})
}

func (s *Store) KoreaderPlace(ctx context.Context, userID int64, document string) (*KoreaderPlace, error) {
	p := KoreaderPlace{Document: document}
	err := s.DB.QueryRowContext(ctx, `SELECT progress, percentage, device, device_id, updated_at FROM koreader_places
		WHERE user_id = ? AND document = ?`, userID, document).
		Scan(&p.Progress, &p.Percentage, &p.Device, &p.DeviceID, &p.UpdatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return &p, err
}
