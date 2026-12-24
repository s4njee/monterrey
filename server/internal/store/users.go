package store

import (
	"context"
	"database/sql"
	"errors"
)

type User struct {
	ID           int64  `json:"id"`
	Username     string `json:"username"`
	PasswordHash string `json:"-"`
	IsAdmin      bool   `json:"isAdmin"`
	Disabled     bool   `json:"disabled"`
	CreatedAt    int64  `json:"createdAt"`
	Access
	// Invited is set until they choose their first password or sign in another way.
	Invited bool `json:"invited,omitempty"`
	// TwoFactor asks for a code from an authenticator app after the password (B14.3).
	TwoFactor bool `json:"twoFactor"`
}

// ErrConflict is returned on unique-constraint violations (e.g. username taken).
var ErrConflict = errors.New("already exists")

func (s *Store) UserCount(ctx context.Context) (int, error) {
	var n int
	err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM users`).Scan(&n)
	return n, err
}

func (s *Store) CreateUser(ctx context.Context, username, passwordHash string, admin bool) (*User, error) {
	return s.CreateUserWith(ctx, username, passwordHash, admin, ReaderAccess())
}

// CreateUserWith creates a user with what they may do and see. All of it is written
// together, so a failure never leaves the user unlimited.
func (s *Store) CreateUserWith(ctx context.Context, username, passwordHash string, admin bool, access Access) (*User, error) {
	var id int64
	err := s.tx(ctx, func(tx *sql.Tx) (err error) {
		id, err = createUser(ctx, tx, username, passwordHash, admin, access, s.nowUnix())
		return err
	})
	if err != nil {
		return nil, err
	}
	return s.User(ctx, id)
}

// CreateFirstAdmin creates the initial admin only if no users exist (atomic).
func (s *Store) CreateFirstAdmin(ctx context.Context, username, passwordHash string) (*User, error) {
	var id int64
	err := s.tx(ctx, func(tx *sql.Tx) error {
		var n int
		if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM users`).Scan(&n); err != nil {
			return err
		}
		if n > 0 {
			return ErrConflict
		}
		res, err := tx.ExecContext(ctx, `INSERT INTO users (username, password_hash, is_admin, created_at) VALUES (?, ?, 1, ?)`,
			username, passwordHash, s.nowUnix())
		if err != nil {
			return err
		}
		id, err = res.LastInsertId()
		return err
	})
	if err != nil {
		return nil, err
	}
	if err := s.TakeRatings(ctx); err != nil { // the first scan may be done already
		return nil, err
	}
	return s.User(ctx, id)
}

func (s *Store) scanUsers(ctx context.Context, where string, args ...any) ([]User, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id, username, password_hash, is_admin, disabled, created_at,
		can_download, can_upload, can_edit, max_age, hide_unrated, totp_secret IS NOT NULL,
		password_hash = '' AND NOT EXISTS (SELECT 1 FROM identities WHERE user_id = users.id) FROM users `+where, args...)
	if err != nil {
		return nil, err
	}
	var out []User
	for rows.Next() {
		var u User
		if err := rows.Scan(&u.ID, &u.Username, &u.PasswordHash, &u.IsAdmin, &u.Disabled, &u.CreatedAt,
			&u.CanDownload, &u.CanUpload, &u.CanEdit, &u.MaxAge, &u.HideUnrated, &u.TwoFactor, &u.Invited); err != nil {
			rows.Close()
			return nil, err
		}
		u.LibraryIDs = []int64{}
		if u.IsAdmin {
			u.Access = u.Everything()
		}
		out = append(out, u)
	}
	rows.Close()
	for i := range out {
		lrows, err := s.DB.QueryContext(ctx, `SELECT library_id FROM user_libraries WHERE user_id = ? ORDER BY library_id`, out[i].ID)
		if err != nil {
			return nil, err
		}
		for lrows.Next() {
			var id int64
			if err := lrows.Scan(&id); err != nil {
				lrows.Close()
				return nil, err
			}
			out[i].LibraryIDs = append(out[i].LibraryIDs, id)
		}
		lrows.Close()
	}
	return out, nil
}

func (s *Store) User(ctx context.Context, id int64) (*User, error) {
	us, err := s.scanUsers(ctx, `WHERE id = ?`, id)
	if err != nil {
		return nil, err
	}
	if len(us) == 0 {
		return nil, ErrNotFound
	}
	return &us[0], nil
}

func (s *Store) UserByName(ctx context.Context, username string) (*User, error) {
	us, err := s.scanUsers(ctx, `WHERE username = ?`, username)
	if err != nil {
		return nil, err
	}
	if len(us) == 0 {
		return nil, ErrNotFound
	}
	return &us[0], nil
}

func (s *Store) Users(ctx context.Context) ([]User, error) {
	us, err := s.scanUsers(ctx, `ORDER BY username COLLATE NOCASE`)
	if us == nil {
		us = []User{}
	}
	return us, err
}

// UpdateUser changes admin/disabled flags, and what the user may do and see.
func (s *Store) UpdateUser(ctx context.Context, id int64, admin, disabled bool, access Access) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx, `UPDATE users SET is_admin = ?, disabled = ? WHERE id = ?`, admin, disabled, id)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ErrNotFound
		}
		if disabled {
			if _, err := tx.ExecContext(ctx, `UPDATE tokens SET revoked_at = ? WHERE user_id = ? AND revoked_at IS NULL`, s.nowUnix(), id); err != nil {
				return err
			}
		}
		return setAccess(ctx, tx, id, admin, access)
	})
}

// SetPassword replaces the hash and revokes all of the user's tokens.
func (s *Store) SetPassword(ctx context.Context, id int64, hash string) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx, `UPDATE users SET password_hash = ? WHERE id = ?`, hash, id)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ErrNotFound
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM invites WHERE user_id = ?`, id); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM koreader_keys WHERE user_id = ?`, id); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `UPDATE tokens SET revoked_at = ? WHERE user_id = ? AND revoked_at IS NULL`, s.nowUnix(), id)
		return err
	})
}

func (s *Store) DeleteUser(ctx context.Context, id int64) error {
	res, err := s.DB.ExecContext(ctx, `DELETE FROM users WHERE id = ?`, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

// AdminCount counts enabled admins (to stop the last one being removed).
func (s *Store) AdminCount(ctx context.Context) (int, error) {
	var n int
	err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM users WHERE is_admin = 1 AND disabled = 0`).Scan(&n)
	return n, err
}
