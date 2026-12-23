package store

import (
	"context"
	"database/sql"
	"errors"
	"strings"
)

type User struct {
	ID           int64  `json:"id"`
	Username     string `json:"username"`
	PasswordHash string `json:"-"`
	IsAdmin      bool   `json:"isAdmin"`
	Disabled     bool   `json:"disabled"`
	CreatedAt    int64  `json:"createdAt"`
	// Libraries the user is limited to; empty means all.
	LibraryIDs []int64 `json:"libraryIds"`
	// Invited is set until they choose their first password.
	Invited bool `json:"invited,omitempty"`
}

// ErrConflict is returned on unique-constraint violations (e.g. username taken).
var ErrConflict = errors.New("already exists")

func (s *Store) UserCount(ctx context.Context) (int, error) {
	var n int
	err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM users`).Scan(&n)
	return n, err
}

func (s *Store) CreateUser(ctx context.Context, username, passwordHash string, admin bool) (*User, error) {
	return s.CreateUserIn(ctx, username, passwordHash, admin, nil)
}

// CreateUserIn creates a user limited to libraryIDs (none = all libraries). The user
// and the limit are written together, so a failure never leaves the user unlimited.
func (s *Store) CreateUserIn(ctx context.Context, username, passwordHash string, admin bool, libraryIDs []int64) (*User, error) {
	var id int64
	err := s.tx(ctx, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx, `INSERT INTO users (username, password_hash, is_admin, created_at) VALUES (?, ?, ?, ?)`,
			username, passwordHash, admin, s.nowUnix())
		if err != nil {
			if strings.Contains(err.Error(), "UNIQUE") {
				return ErrConflict
			}
			return err
		}
		id, _ = res.LastInsertId()
		for _, lid := range libraryIDs {
			if _, err := tx.ExecContext(ctx, `INSERT INTO user_libraries (user_id, library_id) VALUES (?, ?)`, id, lid); err != nil {
				return err
			}
		}
		return nil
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
	rows, err := s.DB.QueryContext(ctx, `SELECT id, username, password_hash, is_admin, disabled, created_at FROM users `+where, args...)
	if err != nil {
		return nil, err
	}
	var out []User
	for rows.Next() {
		var u User
		if err := rows.Scan(&u.ID, &u.Username, &u.PasswordHash, &u.IsAdmin, &u.Disabled, &u.CreatedAt); err != nil {
			rows.Close()
			return nil, err
		}
		u.LibraryIDs, u.Invited = []int64{}, u.PasswordHash == ""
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

// UpdateUser changes admin/disabled flags and, if non-nil, the library restriction.
func (s *Store) UpdateUser(ctx context.Context, id int64, admin, disabled bool, libraryIDs []int64) error {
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
		if libraryIDs == nil {
			return nil
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM user_libraries WHERE user_id = ?`, id); err != nil {
			return err
		}
		for _, lid := range libraryIDs {
			if _, err := tx.ExecContext(ctx, `INSERT INTO user_libraries (user_id, library_id) VALUES (?, ?)`, id, lid); err != nil {
				return err
			}
		}
		return nil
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
