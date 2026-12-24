package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"time"
)

// Reading is one time through a book (B10.8), in Unix milliseconds. One without an end
// is under way.
type Reading struct {
	Deleted    bool  `json:"deleted"`
	StartedAt  int64 `json:"startedAt,omitempty"`
	FinishedAt int64 `json:"finishedAt,omitempty"`
	StoppedAt  int64 `json:"stoppedAt,omitempty"`
}

func (r Reading) open() bool { return r.FinishedAt == 0 && r.StoppedAt == 0 }

// changedMind is how soon after marking a book finished or stopped a change back means
// it was a slip, and not another reading.
const changedMind = int64(time.Hour / time.Millisecond)

// keepDiary records where a change to a book's state starts or ends a reading.
func (s *Store) keepDiary(ctx context.Context, tx *sql.Tx, userID int64, bookID string, was, now SyncBook, at int64) error {
	ended := func(status string) bool { return status == "finished" || status == "stopped" }
	read := now.ProgressUpdated > was.ProgressUpdated
	// Only opening a book, even one read before, isn't reading it: a page has to turn.
	opened := now.OpenedUpdated > was.OpenedUpdated
	if was.Status == now.Status && !read || ended(now.Status) && was.Status == now.Status {
		return nil
	}
	id, last, err := lastReading(ctx, tx, userID, bookID)
	if err != nil {
		return err
	}
	save := func(id string, r Reading) error {
		_, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO sync_items (user_id, book_id, kind, item_id, updated_at, payload)
			VALUES (?, ?, 'reading', ?, ?, ?)`, userID, bookID, id, at, mustJSON(r))
		return err
	}
	if !ended(now.Status) {
		if ended(was.Status) && id != "" && !last.open() && at-max(last.FinishedAt, last.StoppedAt) < changedMind {
			last.FinishedAt, last.StoppedAt = 0, 0
			last.Deleted = last.StartedAt == 0
			return save(id, last)
		}
		// A place from before the last reading ended belongs to it, such as one that a
		// device sends late.
		if (read || now.Status == "reading" && !opened) && (id == "" || !last.open() && at > max(last.FinishedAt, last.StoppedAt)) {
			return save(randomID(), Reading{StartedAt: at})
		}
		return nil
	}
	if id == "" || !last.open() {
		if ended(was.Status) && id != "" { // finished after all, or stopped after all
			last.FinishedAt, last.StoppedAt = 0, 0
		} else if id != "" || was.LastOpenedAt == nil && was.ProgressUpdated == 0 {
			return nil // marked without a page being read: there's no reading to date
		} else {
			id, last = randomID(), Reading{}
		}
	}
	if now.Status == "finished" {
		last.FinishedAt = at
	} else {
		last.StoppedAt = at
	}
	return save(id, last)
}

func lastReading(ctx context.Context, tx *sql.Tx, userID int64, bookID string) (id string, r Reading, err error) {
	var payload string
	err = tx.QueryRowContext(ctx, `SELECT item_id, payload FROM sync_items WHERE user_id = ? AND book_id = ? AND kind = 'reading'
		AND json_extract(payload, '$.deleted') IS NOT 1
		ORDER BY COALESCE(json_extract(payload, '$.finishedAt'), json_extract(payload, '$.stoppedAt'), 9e15) DESC, seq DESC LIMIT 1`,
		userID, bookID).Scan(&id, &payload)
	if errors.Is(err, sql.ErrNoRows) {
		return "", r, nil
	}
	if err == nil {
		err = json.Unmarshal([]byte(payload), &r)
	}
	return id, r, err
}

// Diary lists what a user has noted about a book: its review and its readings.
func (s *Store) Diary(ctx context.Context, userID int64, bookID string) ([]SyncItem, error) {
	return s.syncItems(ctx, `SELECT seq, book_id, kind, item_id, updated_at, payload FROM sync_items
		WHERE user_id = ? AND book_id = ? AND kind IN ('review', 'reading') AND json_extract(payload, '$.deleted') IS NOT 1
		ORDER BY kind DESC, COALESCE(json_extract(payload, '$.startedAt'), json_extract(payload, '$.finishedAt'), json_extract(payload, '$.stoppedAt')), seq`,
		userID, bookID)
}

// RenameCollection moves every book of a collection to another name, or takes them all
// out of it when to is empty. It reports whether there was such a collection.
func (s *Store) RenameCollection(ctx context.Context, userID int64, from, to string) (bool, error) {
	found := false
	err := s.tx(ctx, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT book_id, updated_at, payload FROM sync_items WHERE user_id = ? AND kind = 'collection' AND item_id = ?
			AND json_extract(payload, '$.deleted') IS NOT 1`, userID, from)
		if err != nil {
			return err
		}
		type member struct {
			book, payload string
			at            int64
		}
		var members []member
		for rows.Next() {
			var m member
			if err := rows.Scan(&m.book, &m.at, &m.payload); err != nil {
				rows.Close()
				return err
			}
			members = append(members, m)
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		found = len(members) > 0
		save := func(book, name, payload string, at int64) error {
			_, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO sync_items (user_id, book_id, kind, item_id, updated_at, payload)
				VALUES (?, ?, 'collection', ?, MAX(?, 1 + COALESCE((SELECT updated_at FROM sync_items WHERE user_id = ? AND book_id = ?
				AND kind = 'collection' AND item_id = ?), 0)), ?)`, userID, book, name, at, userID, book, name, payload)
			return err
		}
		for _, m := range members {
			at := max(s.now().UnixMilli(), m.at+1)
			if err := save(m.book, from, `{"deleted":true}`, at); err != nil {
				return err
			}
			if to != "" {
				if err := save(m.book, to, m.payload, at); err != nil {
					return err
				}
			}
		}
		return nil
	})
	return found, err
}

// UserItem is something a reader keeps, such as a saved filter. With kind "reading" it's the
// reading settings of the book it's named after.
type UserItem struct {
	Kind      string          `json:"kind"`
	ID        string          `json:"id"`
	UpdatedAt int64           `json:"updatedAt"`
	Value     json.RawMessage `json:"value"`
}

// UserItems lists what a user keeps, of one kind or of all, and with deleted what they
// deleted too, for a client that keeps its own copy. A client asks for one book's by id.
func (s *Store) UserItems(ctx context.Context, userID int64, kind, id string, deleted bool) ([]UserItem, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT kind, item_id, updated_at, payload FROM user_items
		WHERE user_id = ? AND (? = '' OR kind = ?) AND (? = '' OR item_id = ?)
		AND (? OR json_extract(payload, '$.deleted') IS NOT 1) ORDER BY kind, json_extract(payload, '$.name') COLLATE NOCASE, item_id`,
		userID, kind, kind, id, id, deleted)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []UserItem{}
	for rows.Next() {
		var i UserItem
		var payload string
		if err := rows.Scan(&i.Kind, &i.ID, &i.UpdatedAt, &payload); err != nil {
			return nil, err
		}
		i.Value = json.RawMessage(payload)
		out = append(out, i)
	}
	return out, rows.Err()
}

// PutUserItem saves an item unless a newer edit of it is stored, and returns the one kept.
func (s *Store) PutUserItem(ctx context.Context, userID int64, item UserItem) (UserItem, error) {
	if _, err := s.DB.ExecContext(ctx, `INSERT INTO user_items (user_id, kind, item_id, updated_at, payload) VALUES (?, ?, ?, ?, ?)
		ON CONFLICT (user_id, kind, item_id) DO UPDATE SET updated_at = excluded.updated_at, payload = excluded.payload
		WHERE excluded.updated_at > user_items.updated_at`, userID, item.Kind, item.ID, item.UpdatedAt, string(item.Value)); err != nil {
		return item, err
	}
	var payload string
	err := s.DB.QueryRowContext(ctx, `SELECT updated_at, payload FROM user_items WHERE user_id = ? AND kind = ? AND item_id = ?`,
		userID, item.Kind, item.ID).Scan(&item.UpdatedAt, &payload)
	item.Value = json.RawMessage(payload)
	return item, err
}

// BooksForUser returns the books of ids the user is shown, by id.
func (s *Store) BooksForUser(ctx context.Context, userID int64, ids []string) (map[string]*BookWithState, error) {
	out := map[string]*BookWithState{}
	hidden, err := s.LockedAway(ctx, ids)
	if err != nil {
		return nil, err
	}
	for _, id := range ids {
		if out[id] != nil || id == "" || hidden[id] {
			continue
		}
		b, err := s.BookForUser(ctx, userID, id)
		if errors.Is(err, ErrNotFound) {
			continue
		}
		if err != nil {
			return nil, err
		}
		out[id] = b
	}
	return out, nil
}

// OnDeck lists what to read next in each series the user is partway through and has no
// book open in, latest first (B10.3). A series whose last book was stopped isn't there.
func (s *Store) OnDeck(ctx context.Context, userID int64, limit int) ([]BookWithState, error) {
	list, err := s.ListSeries(ctx, SeriesOptions{ListOptions: ListOptions{UserID: userID, Status: "reading", Home: true, Limit: 100}})
	if err != nil {
		return nil, err
	}
	out := []BookWithState{}
	for _, x := range list.Series {
		if len(out) == limit {
			break
		}
		if x.Finished == 0 || x.Started > 0 {
			continue
		}
		books, err := s.seriesStates(ctx, userID, x.ID)
		if err != nil {
			return nil, err
		}
		last := -1
		for i, b := range books {
			if b.State.LastOpenedAt != nil && (last < 0 || *b.State.LastOpenedAt >= *books[last].State.LastOpenedAt) {
				last = i
			}
		}
		if last >= 0 && books[last].State.Status == "stopped" {
			continue
		}
		if i := ContinueSeries(books); i >= 0 {
			b, err := s.BookForUser(ctx, userID, books[i].ID)
			if err != nil {
				return nil, err
			}
			out = append(out, *b)
		}
	}
	return out, nil
}

// seriesStates lists a series' books in reading order with only their ids and states.
func (s *Store) seriesStates(ctx context.Context, userID int64, seriesID string) ([]BookWithState, error) {
	where, args := listWhere(ctx, ListOptions{UserID: userID, SeriesID: seriesID})
	rows, err := s.DB.QueryContext(ctx, `SELECT b.id, COALESCE(ub.status, ''), ub.last_opened_at FROM books b
		LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ? WHERE `+strings.Join(where, " AND ")+` ORDER BY `+seriesOrder, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []BookWithState
	for rows.Next() {
		b := BookWithState{Book: &Book{}}
		if err := rows.Scan(&b.ID, &b.State.Status, &b.State.LastOpenedAt); err != nil {
			return nil, err
		}
		out = append(out, b)
	}
	return out, rows.Err()
}

// SeeSeries notes that a user has looked at a series, so its books stop being new.
func (s *Store) SeeSeries(ctx context.Context, userID int64, seriesID string) error {
	_, err := s.DB.ExecContext(ctx, `INSERT OR REPLACE INTO series_seen (user_id, series_id, seen_at) VALUES (?, ?, ?)`, userID, seriesID, s.nowUnix())
	return err
}

// newBooks counts a series' books that arrived since the user last read or looked at it.
func (s *Store) newBooks(ctx context.Context, userID int64, x *Series) error {
	if x.LastOpenedAt == nil {
		return nil
	}
	where, args := listWhere(ctx, ListOptions{UserID: userID, SeriesID: x.ID})
	where = append(where, `b.added_at > MAX(?, COALESCE((SELECT seen_at FROM series_seen WHERE user_id = ? AND series_id = b.series_id), 0))`,
		`ub.last_opened_at IS NULL`, `ub.status IS NULL`)
	args = append(args, *x.LastOpenedAt, userID)
	return s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM books b LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ?
		WHERE `+strings.Join(where, " AND "), args...).Scan(&x.New)
}

// Setting returns a server setting, or "".
func (s *Store) Setting(ctx context.Context, key string) (string, error) {
	var v string
	err := s.DB.QueryRowContext(ctx, `SELECT value FROM server_settings WHERE key = ?`, key).Scan(&v)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return v, err
}

// SetSettings saves server settings; an empty value removes one.
func (s *Store) SetSettings(ctx context.Context, values map[string]string) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		for key, v := range values {
			q, args := `INSERT OR REPLACE INTO server_settings (key, value) VALUES (?, ?)`, []any{key, v}
			if v == "" {
				q, args = `DELETE FROM server_settings WHERE key = ?`, []any{key}
			}
			if _, err := tx.ExecContext(ctx, q, args...); err != nil {
				return err
			}
		}
		return nil
	})
}

// TakeRatings gives the ratings that came with a Calibre library (B11.6) to the first
// admin, whose library it is, for books they haven't rated or reviewed. A rating they
// have since cleared stays cleared.
func (s *Store) TakeRatings(ctx context.Context) error {
	_, err := s.DB.ExecContext(ctx, `INSERT INTO sync_items (user_id, book_id, kind, item_id, updated_at, payload)
		SELECT u.id, b.id, 'review', '', ?, json_object('deleted', json('false'), 'rating', json_extract(b.tagged, '$.rating'), 'text', '')
		FROM books b, (SELECT id FROM users WHERE is_admin ORDER BY id LIMIT 1) u
		WHERE json_extract(b.tagged, '$.rating') BETWEEN 1 AND 5
		AND NOT EXISTS (SELECT 1 FROM sync_items i WHERE i.user_id = u.id AND i.book_id = b.id AND i.kind = 'review')`, s.now().UnixMilli())
	return err
}
