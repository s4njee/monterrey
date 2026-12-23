package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
)

// Invite is a link that lets someone in once (B11.7, B14.2). Only a digest of its secret
// is kept, as for tokens. UserID is the reader it's for, or 0 when it makes a new one.
type Invite struct {
	ID        int64  `json:"id"`
	UserID    int64  `json:"-"`
	Username  string `json:"-"`
	Note      string `json:"note"`
	CreatedAt int64  `json:"createdAt"`
	ExpiresAt int64  `json:"expiresAt"`
	Access
}

// SetInvite gives a user a new invite, by its digest. The last one stops working.
func (s *Store) SetInvite(ctx context.Context, userID int64, hash string, expiresAt int64) error {
	_, err := s.DB.ExecContext(ctx, `INSERT OR REPLACE INTO invites (user_id, token_hash, created_at, expires_at) VALUES (?, ?, ?, ?)`,
		userID, hash, s.nowUnix(), expiresAt)
	return err
}

// AddInvite keeps an invite for a new reader, who gets access when they join.
func (s *Store) AddInvite(ctx context.Context, hash, note string, access Access, expiresAt int64) (*Invite, error) {
	now := s.nowUnix()
	res, err := s.DB.ExecContext(ctx, `INSERT INTO invites (token_hash, note, access, created_at, expires_at) VALUES (?, ?, ?, ?, ?)`,
		hash, note, mustJSON(access), now, expiresAt)
	if err != nil {
		return nil, err
	}
	id, err := res.LastInsertId()
	return &Invite{ID: id, Note: note, CreatedAt: now, ExpiresAt: expiresAt, Access: access}, err
}

const inviteColumns = `SELECT i.id, COALESCE(i.user_id, 0), COALESCE(u.username, ''), i.note, i.access, i.created_at, i.expires_at
	FROM invites i LEFT JOIN users u ON u.id = i.user_id `

func scanInvite(row interface{ Scan(...any) error }) (*Invite, error) {
	v := &Invite{Access: ReaderAccess()}
	var access string
	err := row.Scan(&v.ID, &v.UserID, &v.Username, &v.Note, &access, &v.CreatedAt, &v.ExpiresAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	} else if err != nil {
		return nil, err
	}
	return v, json.Unmarshal([]byte(access), &v.Access)
}

// Invites lists the invites for new readers that still work, newest first.
func (s *Store) Invites(ctx context.Context) ([]Invite, error) {
	rows, err := s.DB.QueryContext(ctx, inviteColumns+`WHERE i.user_id IS NULL AND i.expires_at > ? ORDER BY i.id DESC`, s.nowUnix())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Invite{}
	for rows.Next() {
		v, err := scanInvite(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, *v)
	}
	return out, rows.Err()
}

// RemoveInvite withdraws an invite for a new reader.
func (s *Store) RemoveInvite(ctx context.Context, id int64) error {
	res, err := s.DB.ExecContext(ctx, `DELETE FROM invites WHERE id = ? AND user_id IS NULL`, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

const inviteWorks = `WHERE i.token_hash = ? AND i.expires_at > ? AND COALESCE(u.disabled, 0) = 0`

// Invited returns what an invite is for, or ErrNotFound when it isn't valid.
func (s *Store) Invited(ctx context.Context, hash string) (*Invite, error) {
	return scanInvite(s.DB.QueryRowContext(ctx, inviteColumns+inviteWorks, hash, s.nowUnix()))
}

// UseInvite spends an invite. Its reader gets this password and is signed out elsewhere;
// an invite for a new reader makes them, called username, or returns ErrConflict when that
// name is taken, and can then be tried again.
func (s *Store) UseInvite(ctx context.Context, hash, username, passwordHash string) (*User, error) {
	var id int64
	err := s.tx(ctx, func(tx *sql.Tx) error {
		v, err := scanInvite(tx.QueryRowContext(ctx, inviteColumns+inviteWorks, hash, s.nowUnix()))
		if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM invites WHERE id = ?`, v.ID); err != nil {
			return err
		}
		if v.UserID == 0 {
			id, err = createUser(ctx, tx, username, passwordHash, false, v.Access, s.nowUnix())
			return err
		}
		id = v.UserID
		if _, err := tx.ExecContext(ctx, `UPDATE users SET password_hash = ? WHERE id = ?`, passwordHash, id); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `UPDATE tokens SET revoked_at = ? WHERE user_id = ? AND revoked_at IS NULL`, s.nowUnix(), id)
		return err
	})
	if err != nil {
		return nil, err
	}
	return s.User(ctx, id)
}

func createUser(ctx context.Context, tx *sql.Tx, username, passwordHash string, admin bool, access Access, now int64) (int64, error) {
	res, err := tx.ExecContext(ctx, `INSERT INTO users (username, password_hash, is_admin, created_at) VALUES (?, ?, ?, ?)`,
		username, passwordHash, admin, now)
	if err != nil {
		if strings.Contains(err.Error(), "UNIQUE") {
			return 0, ErrConflict
		}
		return 0, err
	}
	id, err := res.LastInsertId()
	if err != nil {
		return 0, err
	}
	return id, setAccess(ctx, tx, id, admin, access)
}
