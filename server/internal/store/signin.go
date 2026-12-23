package store

import (
	"context"
	"database/sql"
	"errors"
	"strings"
)

// Identity is an account at an OpenID Connect provider that signs in as a user (B14.3).
type Identity struct {
	ID        int64  `json:"id"`
	Issuer    string `json:"-"`
	Subject   string `json:"-"`
	Name      string `json:"name"`
	CreatedAt int64  `json:"createdAt"`
}

// SetSecondFactor asks for codes from this secret at sign-in, or for none when it's "".
// step is the code that proved the secret works, and codes are the recovery codes' digests.
func (s *Store) SetSecondFactor(ctx context.Context, userID int64, secret string, step int64, codes []string) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `UPDATE users SET totp_secret = NULLIF(?, ''), totp_step = ? WHERE id = ?`, secret, step, userID); err != nil {
			return err
		}
		return setRecoveryCodes(ctx, tx, userID, codes)
	})
}

// SetRecoveryCodes replaces a user's recovery codes, by their digests.
func (s *Store) SetRecoveryCodes(ctx context.Context, userID int64, codes []string) error {
	return s.tx(ctx, func(tx *sql.Tx) error { return setRecoveryCodes(ctx, tx, userID, codes) })
}

func setRecoveryCodes(ctx context.Context, tx *sql.Tx, userID int64, codes []string) error {
	if _, err := tx.ExecContext(ctx, `DELETE FROM recovery_codes WHERE user_id = ?`, userID); err != nil {
		return err
	}
	for _, hash := range codes {
		if _, err := tx.ExecContext(ctx, `INSERT INTO recovery_codes (user_id, code_hash) VALUES (?, ?)`, userID, hash); err != nil {
			return err
		}
	}
	return nil
}

// SecondFactor returns the secret a user's codes come from ("" when it's off), and how many
// recovery codes they have left.
func (s *Store) SecondFactor(ctx context.Context, userID int64) (secret string, left int, err error) {
	err = s.DB.QueryRowContext(ctx, `SELECT COALESCE(totp_secret, ''), (SELECT COUNT(*) FROM recovery_codes WHERE user_id = users.id)
		FROM users WHERE id = ?`, userID).Scan(&secret, &left)
	if errors.Is(err, sql.ErrNoRows) {
		err = ErrNotFound
	}
	return secret, left, err
}

// SpendStep uses up a code, and those before it; false when it was used already.
func (s *Store) SpendStep(ctx context.Context, userID, step int64) (bool, error) {
	return changed(s.DB.ExecContext(ctx, `UPDATE users SET totp_step = ? WHERE id = ? AND totp_step < ?`, step, userID, step))
}

// SpendRecoveryCode uses up a recovery code, by its digest; false when there's no such code.
func (s *Store) SpendRecoveryCode(ctx context.Context, userID int64, hash string) (bool, error) {
	return changed(s.DB.ExecContext(ctx, `DELETE FROM recovery_codes WHERE user_id = ? AND code_hash = ?`, userID, hash))
}

func changed(res sql.Result, err error) (bool, error) {
	if err != nil {
		return false, err
	}
	n, err := res.RowsAffected()
	return n > 0, err
}

// UserByIdentity finds whom an account at a provider signs in as.
func (s *Store) UserByIdentity(ctx context.Context, issuer, subject string) (*User, error) {
	var id int64
	err := s.DB.QueryRowContext(ctx, `SELECT user_id FROM identities WHERE issuer = ? AND subject = ?`, issuer, subject).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	} else if err != nil {
		return nil, err
	}
	return s.User(ctx, id)
}

// AddIdentity lets an account at a provider sign in as a user, or returns ErrConflict when
// it signs in as someone already.
func (s *Store) AddIdentity(ctx context.Context, userID int64, v Identity) error {
	return s.tx(ctx, func(tx *sql.Tx) error { return addIdentity(ctx, tx, userID, v, s.nowUnix()) })
}

func addIdentity(ctx context.Context, tx *sql.Tx, userID int64, v Identity, now int64) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO identities (user_id, issuer, subject, name, created_at) VALUES (?, ?, ?, ?, ?)`,
		userID, v.Issuer, v.Subject, v.Name, now)
	if err != nil && strings.Contains(err.Error(), "UNIQUE") {
		return ErrConflict
	}
	return err
}

// CreateUserFrom makes a reader who signs in with an account at a provider and has no
// password, or returns ErrConflict when the name is taken.
func (s *Store) CreateUserFrom(ctx context.Context, username string, v Identity) (*User, error) {
	var id int64
	err := s.tx(ctx, func(tx *sql.Tx) (err error) {
		if id, err = createUser(ctx, tx, username, "", false, ReaderAccess(), s.nowUnix()); err != nil {
			return err
		}
		return addIdentity(ctx, tx, id, v, s.nowUnix())
	})
	if err != nil {
		return nil, err
	}
	return s.User(ctx, id)
}

// Identities lists the accounts that sign in as a user, oldest first.
func (s *Store) Identities(ctx context.Context, userID int64) ([]Identity, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id, issuer, subject, name, created_at FROM identities WHERE user_id = ? ORDER BY id`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Identity{}
	for rows.Next() {
		var v Identity
		if err := rows.Scan(&v.ID, &v.Issuer, &v.Subject, &v.Name, &v.CreatedAt); err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, rows.Err()
}

// RemoveIdentity stops an account at a provider signing in as a user.
func (s *Store) RemoveIdentity(ctx context.Context, userID, id int64) error {
	ok, err := changed(s.DB.ExecContext(ctx, `DELETE FROM identities WHERE id = ? AND user_id = ?`, id, userID))
	if err == nil && !ok {
		return ErrNotFound
	}
	return err
}
