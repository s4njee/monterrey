package store

import (
	"context"
	"database/sql"
	"errors"
)

type Token struct {
	ID         int64  `json:"id"`
	UserID     int64  `json:"-"`
	Kind       string `json:"kind"` // device | session
	Name       string `json:"name"`
	Platform   string `json:"platform"`
	Scope      string `json:"scope,omitempty"` // empty for regular sessions and devices
	CreatedAt  int64  `json:"createdAt"`
	LastUsedAt *int64 `json:"lastUsedAt,omitempty"`
	ExpiresAt  *int64 `json:"expiresAt,omitempty"`
}

// CreateToken stores the hash of a new secret.
func (s *Store) CreateToken(ctx context.Context, userID int64, kind, hash, name, platform string, expiresAt *int64) (*Token, error) {
	return s.createToken(ctx, userID, kind, hash, name, platform, "", expiresAt)
}

// CreateOPDSToken issues a catalog-only token. It is revocable as a device.
func (s *Store) CreateOPDSToken(ctx context.Context, userID int64, hash, name string) (*Token, error) {
	return s.createToken(ctx, userID, "device", hash, name, "opds", "opds", nil)
}

// What a script's token may do (its scope).
const (
	ScopeRead  = "read"
	ScopeWrite = "write"
)

// CreateAPIToken issues a token for a script, which may only read or also change things. It is
// revocable as a device.
func (s *Store) CreateAPIToken(ctx context.Context, userID int64, hash, name, scope string) (*Token, error) {
	return s.createToken(ctx, userID, "device", hash, name, "script", scope, nil)
}

func (s *Store) createToken(ctx context.Context, userID int64, kind, hash, name, platform, scope string, expiresAt *int64) (*Token, error) {
	now := s.nowUnix()
	res, err := s.DB.ExecContext(ctx, `INSERT INTO tokens (user_id, kind, token_hash, name, platform, scope, created_at, last_used_at, expires_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`, userID, kind, hash, name, platform, scope, now, now, expiresAt)
	if err != nil {
		return nil, err
	}
	id, _ := res.LastInsertId()
	return &Token{ID: id, UserID: userID, Kind: kind, Name: name, Platform: platform, Scope: scope, CreatedAt: now, LastUsedAt: &now, ExpiresAt: expiresAt}, nil
}

// Authenticate resolves a token hash to its (enabled) user and token, and bumps last_used_at.
func (s *Store) Authenticate(ctx context.Context, hash string) (*User, *Token, error) {
	now := s.nowUnix()
	var t Token
	err := s.DB.QueryRowContext(ctx, `SELECT t.id, t.user_id, t.kind, t.name, t.platform, t.scope, t.created_at, t.last_used_at, t.expires_at
		FROM tokens t JOIN users u ON u.id = t.user_id
		WHERE t.token_hash = ? AND t.revoked_at IS NULL AND (t.expires_at IS NULL OR t.expires_at > ?) AND u.disabled = 0`,
		hash, now).Scan(&t.ID, &t.UserID, &t.Kind, &t.Name, &t.Platform, &t.Scope, &t.CreatedAt, &t.LastUsedAt, &t.ExpiresAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil, ErrNotFound
	}
	if err != nil {
		return nil, nil, err
	}
	// Coarse last-used tracking: at most one write per minute per token.
	if t.LastUsedAt == nil || now-*t.LastUsedAt > 60 {
		_, _ = s.DB.ExecContext(ctx, `UPDATE tokens SET last_used_at = ? WHERE id = ?`, now, t.ID)
		t.LastUsedAt = &now
	}
	u, err := s.User(ctx, t.UserID)
	if err != nil {
		return nil, nil, err
	}
	return u, &t, nil
}

// Tokens lists a user's active tokens.
func (s *Store) Tokens(ctx context.Context, userID int64) ([]Token, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id, user_id, kind, name, platform, scope, created_at, last_used_at, expires_at FROM tokens
		WHERE user_id = ? AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?) ORDER BY COALESCE(last_used_at, created_at) DESC`,
		userID, s.nowUnix())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Token{}
	for rows.Next() {
		var t Token
		if err := rows.Scan(&t.ID, &t.UserID, &t.Kind, &t.Name, &t.Platform, &t.Scope, &t.CreatedAt, &t.LastUsedAt, &t.ExpiresAt); err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// RenameToken renames one of the user's active tokens, and the reading
// positions it saved, so "Continue from" prompts use the new name (PR-3).
func (s *Store) RenameToken(ctx context.Context, userID, tokenID int64, name string) error {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	res, err := tx.ExecContext(ctx, `UPDATE tokens SET name = ? WHERE id = ? AND user_id = ? AND revoked_at IS NULL`, name, tokenID, userID)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	if _, err := tx.ExecContext(ctx, `UPDATE user_books SET progress_device_name = ? WHERE user_id = ? AND progress_device_id = ?`, name, userID, tokenID); err != nil {
		return err
	}
	return tx.Commit()
}

// RevokeToken revokes one of the user's tokens.
func (s *Store) RevokeToken(ctx context.Context, userID, tokenID int64) error {
	res, err := s.DB.ExecContext(ctx, `UPDATE tokens SET revoked_at = ? WHERE id = ? AND user_id = ? AND revoked_at IS NULL`, s.nowUnix(), tokenID, userID)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}
