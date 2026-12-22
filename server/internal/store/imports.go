package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"time"
)

// A reader's state brought from another server (backlog B11.7).

// ImportedPlace is where they are in a book, and when they got there.
type ImportedPlace struct {
	BookID    string
	Locator   json.RawMessage
	Total     float64
	Finished  bool
	Started   int64 // Unix milliseconds
	Moved     int64
	ReadingID string // names this reading in the diary, the same every time
}

type Imported struct {
	From   string // shown as the device a place came from
	Places []ImportedPlace
	Want   []string
	// Items are ratings, notes and collections. One that is there already stays.
	Items []SyncItem
	Lists []ReadingList
}

// ImportCounts is how much of an import was new.
type ImportCounts struct {
	Places      int `json:"places"`
	Finished    int `json:"finished"` // of those places
	Want        int `json:"want"`
	Ratings     int `json:"ratings"`
	Notes       int `json:"notes"`
	Collections int `json:"collections"` // books in them
	Lists       int `json:"lists"`
}

var errDryRun = errors.New("dry run")

// ImportReading adds another server's state to a reader's, all or none of it. A newer
// place here stays, as does anything they already noted, so doing it twice changes
// nothing more. Without write it only counts. userID 0 counts for a reader to come.
func (s *Store) ImportReading(ctx context.Context, userID int64, x Imported, write bool) (ImportCounts, error) {
	var n ImportCounts
	err := s.tx(ctx, func(tx *sql.Tx) error {
		if userID == 0 {
			if write {
				return ErrNotFound
			}
			// Usernames can't have spaces, so this one is free. It goes with the rest.
			res, err := tx.ExecContext(ctx, `INSERT INTO users (username, password_hash, is_admin, created_at) VALUES ('a dry run', '', 0, 0)`)
			if err != nil {
				return err
			}
			userID, _ = res.LastInsertId()
		}
		for _, p := range x.Places {
			changed, err := s.importPlace(ctx, tx, userID, x.From, p)
			if err != nil {
				return err
			}
			if changed {
				n.Places++
				if p.Finished {
					n.Finished++
				}
			}
		}
		now := s.now().UnixMilli()
		for _, id := range x.Want {
			res, err := tx.ExecContext(ctx, `INSERT INTO user_books (user_id, book_id, status, status_updated_at) VALUES (?, ?, 'want', ?)
				ON CONFLICT (user_id, book_id) DO NOTHING`, userID, id, now)
			if err != nil {
				return err
			}
			if added, _ := res.RowsAffected(); added > 0 {
				n.Want++
				if err := writeBookSync(ctx, tx, userID, id, now, SyncBook{Status: "want", StatusUpdated: now}); err != nil {
					return err
				}
			}
		}
		for _, i := range x.Items {
			at := i.UpdatedAt
			if at == 0 {
				at = now
			}
			res, err := tx.ExecContext(ctx, `INSERT INTO sync_items (user_id, book_id, kind, item_id, updated_at, payload) VALUES (?, ?, ?, ?, ?, ?)
				ON CONFLICT (user_id, book_id, kind, item_id) DO NOTHING`, userID, i.BookID, i.Kind, i.ID, at, string(i.Value))
			if err != nil {
				return err
			}
			if added, _ := res.RowsAffected(); added == 0 {
				continue
			}
			switch i.Kind {
			case "review":
				n.Ratings++
			case "collection":
				n.Collections++
			default:
				n.Notes++
			}
		}
		for i := range x.Lists {
			l := &x.Lists[i]
			var there bool
			if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM reading_lists WHERE id = ?)`, l.ID).Scan(&there); err != nil || there {
				if err != nil {
					return err
				}
				continue
			}
			if _, err := tx.ExecContext(ctx, `INSERT INTO reading_lists (id, user_id, name, description, shared, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)`,
				l.ID, userID, l.Name, l.Description, l.Shared, s.nowUnix(), s.nowUnix()); err != nil {
				return err
			}
			for pos, e := range l.Entries {
				if _, err := tx.ExecContext(ctx, `INSERT INTO reading_list_entries (list_id, pos, book_id, series, number, volume, year) VALUES (?, ?, NULLIF(?, ''), ?, ?, ?, ?)`,
					l.ID, pos, e.BookID, e.Series, e.Number, e.Volume, e.Year); err != nil {
					return err
				}
			}
			n.Lists++
		}
		if !write {
			return errDryRun
		}
		return nil
	})
	if errors.Is(err, errDryRun) {
		err = nil
	}
	return n, err
}

func (s *Store) importPlace(ctx context.Context, tx *sql.Tx, userID int64, from string, p ImportedPlace) (bool, error) {
	state, err := readSyncBook(ctx, tx, userID, p.BookID)
	if err != nil || p.Moved <= state.ProgressUpdated {
		return false, err
	}
	state.Progress = Progress{Locator: p.Locator, TotalProgression: p.Total, ProgressUpdated: p.Moved, ReceivedAt: s.now().UnixMilli(), DeviceName: from}
	if p.Moved > state.StatusUpdated {
		state.Status, state.StatusUpdated = "reading", p.Moved
		if p.Finished {
			state.Status = "finished"
		}
	}
	if p.Moved > state.OpenedUpdated {
		opened := p.Moved / 1000
		state.LastOpenedAt, state.OpenedUpdated = &opened, p.Moved
	}
	if _, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO user_books (user_id, book_id, status, locator, total_progression, progress_updated_at,
		last_opened_at, status_updated_at, opened_updated_at, progress_received_at, progress_device_id, progress_device_name)
		VALUES (?, ?, NULLIF(?, ''), ?, ?, ?, ?, ?, ?, ?, 0, ?)`, userID, p.BookID, state.Status, string(p.Locator), p.Total, p.Moved,
		state.LastOpenedAt, state.StatusUpdated, state.OpenedUpdated, state.ReceivedAt, from); err != nil {
		return false, err
	}
	if err := writeBookSync(ctx, tx, userID, p.BookID, p.Moved, state); err != nil {
		return false, err
	}
	reading := Reading{StartedAt: p.Started}
	if p.Started == 0 || p.Started > p.Moved {
		reading.StartedAt = p.Moved
	}
	if p.Finished {
		reading.FinishedAt = p.Moved
	}
	// A reading of the same days that is here already is the same one.
	day := int64(24 * time.Hour / time.Millisecond)
	_, err = tx.ExecContext(ctx, `INSERT INTO sync_items (user_id, book_id, kind, item_id, updated_at, payload)
		SELECT ?1, ?2, 'reading', ?3, ?4, ?5 WHERE NOT EXISTS (SELECT 1 FROM sync_items WHERE user_id = ?1 AND book_id = ?2 AND kind = 'reading' AND item_id <> ?3
			AND json_extract(payload, '$.deleted') IS NOT 1 AND abs(COALESCE(json_extract(payload, '$.finishedAt'), 0) - ?6) < ?7)
		ON CONFLICT (user_id, book_id, kind, item_id) DO UPDATE SET updated_at = excluded.updated_at, payload = excluded.payload
		WHERE json_extract(payload, '$.deleted') IS NOT 1`,
		userID, p.BookID, p.ReadingID, p.Moved, mustJSON(reading), reading.FinishedAt, day)
	return true, err
}

// FileRef is a book's place on disk.
type FileRef struct {
	ID, RelPath, Format string
	LibraryID           int64
	Size                int64
	Pages               int
}

// FileRefs lists every book on disk, an archive's issues in their order.
func (s *Store) FileRefs(ctx context.Context) ([]FileRef, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id, library_id, rel_path, format, size, COALESCE(page_count, 0) FROM books
		WHERE missing_since IS NULL AND library_id IN (SELECT id FROM libraries WHERE removed_at IS NULL) ORDER BY library_id, rel_path, series_index, part`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []FileRef
	for rows.Next() {
		var f FileRef
		if err := rows.Scan(&f.ID, &f.LibraryID, &f.RelPath, &f.Format, &f.Size, &f.Pages); err != nil {
			return nil, err
		}
		out = append(out, f)
	}
	return out, rows.Err()
}

// PassageOf finds the indexed passage of an EPUB that holds a text: the one in the file
// named by href, if several do. ok is false when none does.
func (s *Store) PassageOf(ctx context.Context, bookID, href, text string) (p Passage, ok bool, err error) {
	err = s.DB.QueryRowContext(ctx, `SELECT href, position, positions, start, span, body FROM book_passages
		WHERE book_id = ? AND instr(body, ?) > 0 ORDER BY href <> ?, id LIMIT 1`, bookID, text, href).
		Scan(&p.Href, &p.Position, &p.Positions, &p.Start, &p.Span, &p.Body)
	if errors.Is(err, sql.ErrNoRows) {
		return p, false, nil
	}
	return p, err == nil, err
}

// SetInvite gives a user a new invite, by its digest. The last one stops working.
func (s *Store) SetInvite(ctx context.Context, userID int64, hash string, expiresAt int64) error {
	_, err := s.DB.ExecContext(ctx, `INSERT OR REPLACE INTO invites (user_id, token_hash, expires_at) VALUES (?, ?, ?)`, userID, hash, expiresAt)
	return err
}

// Invited returns the user an invite is for, or ErrNotFound when it isn't valid.
func (s *Store) Invited(ctx context.Context, hash string) (*User, error) {
	var id int64
	err := s.DB.QueryRowContext(ctx, `SELECT i.user_id FROM invites i JOIN users u ON u.id = i.user_id
		WHERE i.token_hash = ? AND i.expires_at > ? AND u.disabled = 0`, hash, s.nowUnix()).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	} else if err != nil {
		return nil, err
	}
	return s.User(ctx, id)
}

// UseInvite spends an invite: its reader gets this password, and is signed out elsewhere.
func (s *Store) UseInvite(ctx context.Context, hash, passwordHash string) (*User, error) {
	var id int64
	err := s.tx(ctx, func(tx *sql.Tx) error {
		err := tx.QueryRowContext(ctx, `DELETE FROM invites WHERE token_hash = ? AND expires_at > ? RETURNING user_id`, hash, s.nowUnix()).Scan(&id)
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		} else if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE users SET password_hash = ? WHERE id = ? AND disabled = 0`, passwordHash, id); err != nil {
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

// FreeName is a username like name that nobody has, with characters usernames can't have
// left out.
func (s *Store) FreeName(ctx context.Context, name string, taken []string) (string, error) {
	var b []rune
	for _, r := range name {
		if r < 128 && (r >= '0' && r <= '9' || r >= 'A' && r <= 'Z' || r >= 'a' && r <= 'z' || slices.Contains([]rune("._-"), r)) {
			b = append(b, r)
		}
	}
	base := string(b)
	if len(base) > 28 {
		base = base[:28]
	}
	if len(base) < 2 {
		base = "reader"
	}
	for i := 1; ; i++ {
		try := base
		if i > 1 {
			try = fmt.Sprintf("%s%d", base, i)
		}
		if _, err := s.UserByName(ctx, try); errors.Is(err, ErrNotFound) && !slices.Contains(taken, try) {
			return try, nil
		} else if err != nil && !errors.Is(err, ErrNotFound) {
			return "", err
		}
	}
}
