package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strconv"
	"strings"
)

type lockedKey struct{}

// Locked marks a request that leaves out what its reader keeps private (B14.10): in lists,
// searches, history and statistics. A book opened by its id, and what devices sync, go on
// working, so that nobody's place or notes are lost while it's hidden.
func Locked(ctx context.Context, userID int64) context.Context {
	return context.WithValue(ctx, lockedKey{}, userID)
}

// unlessPrivate is the condition that a book b isn't one its reader keeps private, or 1
// when the request isn't locked. It's true of no book at all, as in a LEFT JOIN.
func unlessPrivate(ctx context.Context) string {
	userID, _ := ctx.Value(lockedKey{}).(int64)
	if userID == 0 {
		return "1"
	}
	return strings.ReplaceAll(`(NOT EXISTS (SELECT 1 FROM private_books p WHERE p.user_id = @user AND p.book_id = b.id)
		AND NOT EXISTS (SELECT 1 FROM private_libraries p WHERE p.user_id = @user AND p.library_id = b.library_id))`,
		"@user", strconv.FormatInt(userID, 10))
}

// lockedFor is the user whose private libraries are left out: userID, or 0 for none.
func lockedFor(ctx context.Context, userID int64) int64 {
	if locked, _ := ctx.Value(lockedKey{}).(int64); locked == userID {
		return userID
	}
	return 0
}

// listed is the condition on books b that they're shown to a user in lists: visibleTo, less
// what they keep private.
func listed(ctx context.Context, userID int64) string {
	return visibleTo(userID) + " AND " + unlessPrivate(ctx)
}

// LockedAway are the ids of books that a locked request leaves out.
func (s *Store) LockedAway(ctx context.Context, ids []string) (map[string]bool, error) {
	hidden := map[string]bool{}
	if unlessPrivate(ctx) == "1" || len(ids) == 0 {
		return hidden, nil
	}
	list, err := json.Marshal(ids)
	if err != nil {
		return nil, err
	}
	return hidden, each(ctx, s.DB, func(rows *sql.Rows) error {
		var id string
		err := rows.Scan(&id)
		hidden[id] = true
		return err
	}, `SELECT b.id FROM books b WHERE b.id IN (SELECT value FROM json_each(?)) AND NOT `+unlessPrivate(ctx), string(list))
}

// Private is what a reader keeps private.
type Private struct {
	Books     []string `json:"books"`
	Libraries []int64  `json:"libraries"`
}

// PrivatePIN returns the hash of a reader's PIN, "" when they don't use private shelves.
func (s *Store) PrivatePIN(ctx context.Context, userID int64) (string, error) {
	var pin string
	err := s.DB.QueryRowContext(ctx, `SELECT COALESCE(private_pin, '') FROM users WHERE id = ?`, userID).Scan(&pin)
	if errors.Is(err, sql.ErrNoRows) {
		err = ErrNotFound
	}
	return pin, err
}

// SetPrivatePIN sets a reader's PIN by its hash. "" turns private shelves off, and nothing
// is private any more.
func (s *Store) SetPrivatePIN(ctx context.Context, userID int64, hash string) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `UPDATE users SET private_pin = NULLIF(?, '') WHERE id = ?`, hash, userID); err != nil || hash != "" {
			return err
		}
		for _, table := range []string{"private_books", "private_libraries"} {
			if _, err := tx.ExecContext(ctx, `DELETE FROM `+table+` WHERE user_id = ?`, userID); err != nil {
				return err
			}
		}
		return nil
	})
}

// PrivateItems lists what a reader keeps private.
func (s *Store) PrivateItems(ctx context.Context, userID int64) (Private, error) {
	p := Private{Books: []string{}, Libraries: []int64{}}
	err := each(ctx, s.DB, func(rows *sql.Rows) error {
		var id string
		err := rows.Scan(&id)
		p.Books = append(p.Books, id)
		return err
	}, `SELECT book_id FROM private_books WHERE user_id = ? ORDER BY book_id`, userID)
	if err != nil {
		return p, err
	}
	err = each(ctx, s.DB, func(rows *sql.Rows) error {
		var id int64
		err := rows.Scan(&id)
		p.Libraries = append(p.Libraries, id)
		return err
	}, `SELECT library_id FROM private_libraries WHERE user_id = ? ORDER BY library_id`, userID)
	return p, err
}

func each(ctx context.Context, db *sql.DB, read func(*sql.Rows) error, query string, args ...any) error {
	rows, err := db.QueryContext(ctx, query, args...)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		if err := read(rows); err != nil {
			return err
		}
	}
	return rows.Err()
}

// SetPrivate makes books and libraries private, or shows them again. Ones the reader can't
// see are passed over.
func (s *Store) SetPrivate(ctx context.Context, userID int64, items Private, private bool) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		for _, id := range items.Books {
			q := `DELETE FROM private_books WHERE user_id = ? AND book_id = ?`
			if private {
				q = `INSERT OR IGNORE INTO private_books (user_id, book_id) SELECT ?, b.id FROM books b WHERE b.id = ? AND ` + visibleTo(userID)
			}
			if _, err := tx.ExecContext(ctx, q, userID, id); err != nil {
				return err
			}
		}
		for _, id := range items.Libraries {
			q := `DELETE FROM private_libraries WHERE user_id = ? AND library_id = ?`
			if private {
				q = `INSERT OR IGNORE INTO private_libraries (user_id, library_id) SELECT ?1, l.id FROM libraries l WHERE l.id = ?2 AND l.removed_at IS NULL
					AND (NOT EXISTS (SELECT 1 FROM user_libraries WHERE user_id = ?1) OR l.id IN (SELECT library_id FROM user_libraries WHERE user_id = ?1))`
			}
			if _, err := tx.ExecContext(ctx, q, userID, id); err != nil {
				return err
			}
		}
		return nil
	})
}
