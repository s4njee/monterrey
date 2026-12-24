package store

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"slices"
	"strconv"
	"strings"
)

// ReadingList is an ordered list of books from any series (B10.6).
type ReadingList struct {
	ID          string
	UserID      int64
	Owner       string
	Name        string
	Description string
	Shared      bool
	UpdatedAt   int64
	Entries     []ListEntry
}

// ListEntry is one place in a reading list. BookID is empty for one that isn't in the
// library; the rest is what an imported list called it.
type ListEntry struct {
	BookID string `json:"bookId"`
	Series string `json:"series"`
	Number string `json:"number"`
	Volume string `json:"volume"`
	Year   string `json:"year"`
}

// MaxListEntries is how many books a reading list holds.
const MaxListEntries = 5000

// ReadingLists lists a user's own reading lists and those shared with everyone, with
// their entries.
func (s *Store) ReadingLists(ctx context.Context, userID int64) ([]ReadingList, error) {
	return s.readingLists(ctx, `WHERE l.user_id = ? OR l.shared = 1`, userID)
}

// ReadingList returns a list the user can see, or ErrNotFound.
func (s *Store) ReadingList(ctx context.Context, userID int64, id string) (*ReadingList, error) {
	lists, err := s.readingLists(ctx, `WHERE (l.user_id = ? OR l.shared = 1) AND l.id = ?`, userID, id)
	if err != nil {
		return nil, err
	}
	if len(lists) == 0 {
		return nil, ErrNotFound
	}
	return &lists[0], nil
}

func (s *Store) readingLists(ctx context.Context, where string, args ...any) ([]ReadingList, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT l.id, l.user_id, u.username, l.name, l.description, l.shared, l.updated_at
		FROM reading_lists l JOIN users u ON u.id = l.user_id `+where+` ORDER BY l.name COLLATE NOCASE, l.id`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []ReadingList{}
	at := map[string]int{}
	for rows.Next() {
		l := ReadingList{Entries: []ListEntry{}}
		if err := rows.Scan(&l.ID, &l.UserID, &l.Owner, &l.Name, &l.Description, &l.Shared, &l.UpdatedAt); err != nil {
			return nil, err
		}
		at[l.ID] = len(out)
		out = append(out, l)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	rows.Close()
	rows, err = s.DB.QueryContext(ctx, `SELECT e.list_id, COALESCE(e.book_id, ''), e.series, e.number, e.volume, e.year FROM reading_list_entries e
		JOIN reading_lists l ON l.id = e.list_id `+where+` ORDER BY e.list_id, e.pos`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var id string
		var e ListEntry
		if err := rows.Scan(&id, &e.BookID, &e.Series, &e.Number, &e.Volume, &e.Year); err != nil {
			return nil, err
		}
		l := &out[at[id]]
		l.Entries = append(l.Entries, e)
	}
	return out, rows.Err()
}

// SaveReadingList creates a list (with no ID) or replaces one the user owns. A nil
// Entries leaves the entries as they are.
func (s *Store) SaveReadingList(ctx context.Context, l *ReadingList) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		if l.ID == "" {
			l.ID = randomID()
			if _, err := tx.ExecContext(ctx, `INSERT INTO reading_lists (id, user_id, name, description, shared, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)`,
				l.ID, l.UserID, l.Name, l.Description, l.Shared, s.nowUnix(), s.nowUnix()); err != nil {
				return err
			}
		} else {
			res, err := tx.ExecContext(ctx, `UPDATE reading_lists SET name = ?, description = ?, shared = ?, updated_at = ? WHERE id = ? AND user_id = ?`,
				l.Name, l.Description, l.Shared, s.nowUnix(), l.ID, l.UserID)
			if err != nil {
				return err
			}
			if n, _ := res.RowsAffected(); n == 0 {
				return ErrNotFound
			}
		}
		if l.Entries == nil {
			return nil
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM reading_list_entries WHERE list_id = ?`, l.ID); err != nil {
			return err
		}
		seen := map[string]bool{}
		for i, e := range l.Entries {
			if e.BookID != "" && seen[e.BookID] {
				continue // a book has one place in a list
			}
			seen[e.BookID] = true
			if _, err := tx.ExecContext(ctx, `INSERT INTO reading_list_entries (list_id, pos, book_id, series, number, volume, year)
				VALUES (?, ?, (SELECT id FROM books WHERE id = ?), ?, ?, ?, ?)`, l.ID, i, e.BookID, e.Series, e.Number, e.Volume, e.Year); err != nil {
				return err
			}
		}
		return nil
	})
}

// DeleteReadingList removes a list the user owns.
func (s *Store) DeleteReadingList(ctx context.Context, userID int64, id string) error {
	res, err := s.DB.ExecContext(ctx, `DELETE FROM reading_lists WHERE id = ? AND user_id = ?`, id, userID)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

// NextInList is the first book after b in a list that the user can open.
func (s *Store) NextInList(ctx context.Context, userID int64, listID, bookID string) (*BookWithState, error) {
	l, err := s.ReadingList(ctx, userID, listID)
	if err != nil {
		return nil, err
	}
	at := slices.IndexFunc(l.Entries, func(e ListEntry) bool { return e.BookID == bookID })
	if at < 0 {
		return nil, ErrNotFound
	}
	rest := make([]string, 0, len(l.Entries)-at)
	for _, e := range l.Entries[at+1:] {
		rest = append(rest, e.BookID)
	}
	hidden, err := s.LockedAway(ctx, rest)
	if err != nil {
		return nil, err
	}
	for _, e := range l.Entries[at+1:] {
		if e.BookID == "" {
			continue
		}
		if hidden[e.BookID] {
			continue
		}
		if b, err := s.BookForUser(ctx, userID, e.BookID); !errors.Is(err, ErrNotFound) {
			return b, err
		}
	}
	return nil, ErrNotFound
}

// MatchEntries finds the books an imported list's entries mean, among those the user can
// see (or all of them, for userID 0). It fills in BookID where it's sure.
func (s *Store) MatchEntries(ctx context.Context, userID int64, entries []ListEntry) error {
	for i := range entries {
		e := &entries[i]
		if e.BookID != "" || e.Series == "" {
			continue
		}
		number, err := strconv.ParseFloat(strings.TrimSpace(e.Number), 64)
		if err != nil {
			continue
		}
		year, _ := strconv.Atoi(strings.TrimSpace(e.Year))
		volume, _ := strconv.Atoi(strings.TrimSpace(e.Volume))
		// A volume is the year its series began, or its number.
		keys := []string{seriesKey(e.Series)}
		if volume >= 1000 {
			keys = append(keys, seriesKey(fmt.Sprintf("%s (%d)", e.Series, volume)))
		} else if volume > 1 {
			keys = append(keys, seriesKey(fmt.Sprintf("%s v%d", e.Series, volume)))
		}
		access, args := "b.missing_since IS NULL AND b.hidden = 0 AND b.duplicate_of IS NULL", []any{number}
		q := `SELECT b.id, COALESCE(b.year, 0), k.key, b.library_id FROM books b JOIN series_keys k ON k.series_id = b.series_id
			WHERE b.series_index = ? AND b.special = 0 AND k.key IN (?` + strings.Repeat(", ?", len(keys)-1) + `) AND `
		args = append(args, anys(keys)...)
		if userID != 0 {
			access += " AND " + visibleTo(userID)
		}
		rows, err := s.DB.QueryContext(ctx, q+access, args...)
		if err != nil {
			return err
		}
		type match struct {
			id    string
			score int
		}
		var found []match
		for rows.Next() {
			var id, key string
			var y int
			var library int64
			if err := rows.Scan(&id, &y, &key, &library); err != nil {
				rows.Close()
				return err
			}
			if year != 0 && y != 0 && max(year-y, y-year) > 1 {
				continue // another series of the same name
			}
			score := 0
			if key != keys[0] {
				score += 4 // the volume says which
			}
			if y != 0 && y == year {
				score += 2
			}
			found = append(found, match{id, score})
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		slices.SortFunc(found, func(a, b match) int { return cmp.Or(cmp.Compare(b.score, a.score), cmp.Compare(a.id, b.id)) })
		if len(found) == 1 || len(found) > 1 && found[0].score > found[1].score {
			e.BookID = found[0].id
		}
	}
	return nil
}

// MatchLists looks again for the books missing from reading lists, after a scan.
func (s *Store) MatchLists(ctx context.Context) error {
	lists, err := s.readingLists(ctx, `WHERE EXISTS (SELECT 1 FROM reading_list_entries m WHERE m.list_id = l.id AND m.book_id IS NULL)`)
	if err != nil {
		return err
	}
	for i := range lists {
		l := &lists[i]
		had := map[string]bool{}
		for _, e := range l.Entries {
			had[e.BookID] = true
		}
		was := slices.Clone(l.Entries)
		if err := s.MatchEntries(ctx, l.UserID, l.Entries); err != nil {
			return err
		}
		for pos, e := range l.Entries {
			if was[pos].BookID != "" || e.BookID == "" || had[e.BookID] {
				continue
			}
			if _, err := s.DB.ExecContext(ctx, `UPDATE reading_list_entries SET book_id = ? WHERE list_id = ? AND book_id IS NULL
				AND series = ? AND number = ? AND volume = ? AND year = ?`, e.BookID, l.ID, e.Series, e.Number, e.Volume, e.Year); err != nil {
				return err
			}
		}
	}
	return nil
}
