package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
)

type Progress struct {
	Locator          json.RawMessage `json:"locator,omitempty"`
	TotalProgression float64         `json:"totalProgression"`
	ProgressUpdated  int64           `json:"progressUpdatedAt"`
	ReceivedAt       int64           `json:"receivedAt,omitempty"`
	DeviceID         int64           `json:"deviceId,omitempty"`
	DeviceName       string          `json:"deviceName,omitempty"`
}

type SyncBook struct {
	Progress
	Status        string `json:"status"`
	StatusUpdated int64  `json:"statusUpdatedAt"`
	LastOpenedAt  *int64 `json:"lastOpenedAt"`
	OpenedUpdated int64  `json:"openedUpdatedAt"`
}

type SyncItem struct {
	Seq       int64           `json:"seq"`
	BookID    string          `json:"bookId"`
	Kind      string          `json:"kind"`
	ID        string          `json:"id"`
	UpdatedAt int64           `json:"updatedAt"`
	Value     json.RawMessage `json:"value"`
}

const syncBookColumns = `COALESCE(locator, ''), total_progression,
	COALESCE(progress_updated_at, 0), progress_received_at, progress_device_id, progress_device_name,
	COALESCE(status, ''), status_updated_at, last_opened_at, opened_updated_at`

type rowQuerier interface {
	QueryRowContext(context.Context, string, ...any) *sql.Row
}

func readSyncBook(ctx context.Context, db rowQuerier, userID int64, bookID string) (SyncBook, error) {
	var state SyncBook
	var locator string
	err := db.QueryRowContext(ctx, `SELECT `+syncBookColumns+` FROM user_books WHERE user_id = ? AND book_id = ?`, userID, bookID).
		Scan(&locator, &state.TotalProgression, &state.ProgressUpdated, &state.ReceivedAt, &state.DeviceID,
			&state.DeviceName, &state.Status, &state.StatusUpdated, &state.LastOpenedAt, &state.OpenedUpdated)
	if locator != "" {
		state.Locator = json.RawMessage(locator)
	}
	if errors.Is(err, sql.ErrNoRows) {
		err = nil
	}
	return state, err
}

func (s *Store) Progress(ctx context.Context, userID int64, bookID string) (Progress, error) {
	state, err := readSyncBook(ctx, s.DB, userID, bookID)
	return state.Progress, err
}

func writeBookSync(ctx context.Context, tx *sql.Tx, userID int64, bookID string, updatedAt int64, state SyncBook) error {
	payload, err := json.Marshal(state)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `INSERT OR REPLACE INTO sync_items
		(user_id, book_id, kind, item_id, updated_at, payload) VALUES (?, ?, 'book', '', ?, ?)`,
		userID, bookID, updatedAt, string(payload))
	return err
}

// UpdateProgress commits the winning position and its feed revision together.
func (s *Store) UpdateProgress(ctx context.Context, userID int64, bookID string, progress Progress) (SyncBook, error) {
	progress.ReceivedAt = s.now().UnixMilli()
	return s.updateSyncBook(ctx, userID, bookID, progress.ProgressUpdated, `
		INSERT INTO user_books (user_id, book_id, locator, total_progression, progress_updated_at,
			progress_received_at, progress_device_id, progress_device_name)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT (user_id, book_id) DO UPDATE SET
			locator = excluded.locator, total_progression = excluded.total_progression,
			progress_updated_at = excluded.progress_updated_at, progress_received_at = excluded.progress_received_at,
			progress_device_id = excluded.progress_device_id, progress_device_name = excluded.progress_device_name
		WHERE excluded.progress_updated_at > COALESCE(user_books.progress_updated_at, 0)`,
		userID, bookID, string(progress.Locator), progress.TotalProgression, progress.ProgressUpdated,
		progress.ReceivedAt, progress.DeviceID, progress.DeviceName)
}

// SetSyncedBookState orders status and open events independently of each other and progress.
func (s *Store) SetSyncedBookState(ctx context.Context, userID int64, bookID string, status *string, opened, setStatus bool, updatedAt int64) (SyncBook, error) {
	legacy := updatedAt == 0
	if legacy {
		updatedAt = s.now().UnixMilli()
	}
	var openedAt any
	var statusAt, openedClock int64
	if opened {
		openedAt = updatedAt / 1000
		openedClock = updatedAt
	}
	if setStatus {
		statusAt = updatedAt
	}
	if !opened && !setStatus {
		return readSyncBook(ctx, s.DB, userID, bookID)
	}
	return s.updateSyncBook(ctx, userID, bookID, updatedAt, `
		INSERT INTO user_books (user_id, book_id, status, last_opened_at, status_updated_at, opened_updated_at)
		VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT (user_id, book_id) DO UPDATE SET
			status = CASE WHEN (excluded.status_updated_at > user_books.status_updated_at OR (?7 AND excluded.status_updated_at > 0)) THEN excluded.status ELSE user_books.status END,
			last_opened_at = CASE WHEN (excluded.opened_updated_at > user_books.opened_updated_at OR (?7 AND excluded.opened_updated_at > 0)) THEN excluded.last_opened_at ELSE user_books.last_opened_at END,
			status_updated_at = MAX(excluded.status_updated_at, user_books.status_updated_at + CASE WHEN ?7 AND excluded.status_updated_at > 0 THEN 1 ELSE 0 END),
			opened_updated_at = MAX(excluded.opened_updated_at, user_books.opened_updated_at + CASE WHEN ?7 AND excluded.opened_updated_at > 0 THEN 1 ELSE 0 END)
		WHERE (excluded.status_updated_at > user_books.status_updated_at OR (?7 AND excluded.status_updated_at > 0)) OR (excluded.opened_updated_at > user_books.opened_updated_at OR (?7 AND excluded.opened_updated_at > 0))`,
		userID, bookID, status, openedAt, statusAt, openedClock, legacy)
}

func (s *Store) updateSyncBook(ctx context.Context, userID int64, bookID string, updatedAt int64, query string, args ...any) (SyncBook, error) {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return SyncBook{}, err
	}
	defer tx.Rollback()
	was, err := readSyncBook(ctx, tx, userID, bookID)
	if err != nil {
		return SyncBook{}, err
	}
	result, err := tx.ExecContext(ctx, query, args...)
	if err != nil {
		return SyncBook{}, err
	}
	state, err := readSyncBook(ctx, tx, userID, bookID)
	if err != nil {
		return state, err
	}
	if count, err := result.RowsAffected(); err != nil {
		return state, err
	} else if count > 0 {
		// Opening a book that was stopped takes it up again (B10.8).
		if state.Status == "stopped" && was.Status == "stopped" && state.OpenedUpdated > max(was.OpenedUpdated, state.StatusUpdated) {
			state.Status, state.StatusUpdated = "reading", state.OpenedUpdated
			if _, err := tx.ExecContext(ctx, `UPDATE user_books SET status = 'reading', status_updated_at = ? WHERE user_id = ? AND book_id = ?`,
				state.StatusUpdated, userID, bookID); err != nil {
				return state, err
			}
		}
		if err := s.keepDiary(ctx, tx, userID, bookID, was, state, updatedAt); err != nil {
			return state, err
		}
		if state.Status == "finished" && was.Status != "finished" {
			if err := s.trackFinished(ctx, tx, userID, bookID); err != nil {
				return state, err
			}
		}
		if err := writeBookSync(ctx, tx, userID, bookID, updatedAt, state); err != nil {
			return state, err
		}
	}
	return state, tx.Commit()
}

// PutSyncItem replaces an annotation or membership only for a newer client clock.
// Removing an item writes a tombstone, so a delayed offline edit cannot recreate it.
// Of the current value, the fields in keep stay: the client that sent this one doesn't know them.
func (s *Store) PutSyncItem(ctx context.Context, userID int64, item SyncItem, keep ...string) (SyncItem, error) {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return item, err
	}
	defer tx.Rollback()
	var current SyncItem
	err = scanSyncItem(tx.QueryRowContext(ctx, `SELECT seq, book_id, kind, item_id, updated_at, payload FROM sync_items
		WHERE user_id = ? AND book_id = ? AND kind = ? AND item_id = ?`,
		userID, item.BookID, item.Kind, item.ID), &current)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return item, err
	}
	if err == nil && current.UpdatedAt >= item.UpdatedAt {
		return current, tx.Commit()
	}
	if err == nil && len(keep) > 0 {
		var was, now map[string]json.RawMessage
		if err := errors.Join(json.Unmarshal(current.Value, &was), json.Unmarshal(item.Value, &now)); err != nil {
			return item, err
		}
		for _, field := range keep {
			if value, ok := was[field]; ok {
				now[field] = value
			}
		}
		if item.Value, err = json.Marshal(now); err != nil {
			return item, err
		}
	}
	result, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO sync_items
		(user_id, book_id, kind, item_id, updated_at, payload) VALUES (?, ?, ?, ?, ?, ?)`,
		userID, item.BookID, item.Kind, item.ID, item.UpdatedAt, string(item.Value))
	if err != nil {
		return item, err
	}
	item.Seq, err = result.LastInsertId()
	if err != nil {
		return item, err
	}
	return item, tx.Commit()
}

func scanSyncItem(row scanner, item *SyncItem) error {
	var payload string
	err := row.Scan(&item.Seq, &item.BookID, &item.Kind, &item.ID, &item.UpdatedAt, &payload)
	item.Value = json.RawMessage(payload)
	return err
}

// SyncChanges lists changes after the cursor since. Bookmarks and page notes
// (kind "mark") are left out unless marks is set, and kept words (kind "word")
// unless words is: older clients stop at a kind they don't know. Without diary, reviews
// and readings are left out and a stopped book has no status.
func (s *Store) SyncChanges(ctx context.Context, userID, since int64, limit int, marks, words, diary bool) ([]SyncItem, error) {
	return s.syncItems(ctx, `SELECT i.seq, i.book_id, i.kind, i.item_id, i.updated_at,
		CASE WHEN NOT ? AND i.kind = 'book' AND json_extract(i.payload, '$.status') = 'stopped' THEN json_set(i.payload, '$.status', '') ELSE i.payload END
		FROM sync_items i JOIN books b ON b.id = i.book_id
		WHERE i.user_id = ? AND i.seq > ? AND (? OR i.kind != 'mark') AND (? OR i.kind != 'word')
		AND (? OR i.kind NOT IN ('review', 'reading')) AND `+visibleTo(userID)+` ORDER BY i.seq LIMIT ?`,
		diary, userID, since, marks, words, diary, limit)
}

// BookItems lists a user's highlights or marks (kind) in one book, including deletions.
func (s *Store) BookItems(ctx context.Context, userID int64, bookID, kind string) ([]SyncItem, error) {
	return s.syncItems(ctx, `SELECT seq, book_id, kind, item_id, updated_at, payload FROM sync_items
		WHERE user_id = ? AND book_id = ? AND kind = ? ORDER BY seq`, userID, bookID, kind)
}

// Notes lists a user's highlights and page notes in every book they can open (B7.1),
// by book title.
func (s *Store) Notes(ctx context.Context, userID int64) ([]SyncItem, error) {
	return s.syncItems(ctx, `SELECT i.seq, i.book_id, i.kind, i.item_id, i.updated_at, i.payload
		FROM sync_items i JOIN books b ON b.id = i.book_id
		WHERE i.user_id = ? AND (i.kind = 'highlight' OR i.kind = 'mark' AND json_extract(i.payload, '$.kind') = 'pageNote')
		AND json_extract(i.payload, '$.deleted') IS NOT 1 AND b.missing_since IS NULL AND `+listed(ctx, userID)+`
		ORDER BY b.sort_title, b.id, i.seq`, userID)
}

// Word is a kept word (B4.7) with the title of the book it was found in.
type Word struct {
	SyncItem
	BookTitle string `json:"bookTitle"`
}

// Words lists a user's kept words, newest first.
func (s *Store) Words(ctx context.Context, userID int64) ([]Word, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT i.seq, i.book_id, i.kind, i.item_id, i.updated_at, i.payload, b.title
		FROM sync_items i JOIN books b ON b.id = i.book_id
		WHERE i.user_id = ? AND i.kind = 'word' AND json_extract(i.payload, '$.deleted') IS NOT 1 AND `+listed(ctx, userID)+`
		ORDER BY json_extract(i.payload, '$.createdAt') DESC, i.seq DESC`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	words := []Word{}
	for rows.Next() {
		var word Word
		var payload string
		if err := rows.Scan(&word.Seq, &word.BookID, &word.Kind, &word.ID, &word.UpdatedAt, &payload, &word.BookTitle); err != nil {
			return nil, err
		}
		word.Value = json.RawMessage(payload)
		words = append(words, word)
	}
	return words, rows.Err()
}

func (s *Store) HighlightCount(ctx context.Context, userID int64, bookID string) (int, error) {
	var count int
	err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM sync_items WHERE user_id = ? AND book_id = ?
		AND kind = 'highlight' AND json_extract(payload, '$.deleted') IS NOT 1`, userID, bookID).Scan(&count)
	return count, err
}

func (s *Store) syncItems(ctx context.Context, query string, args ...any) ([]SyncItem, error) {
	rows, err := s.DB.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []SyncItem{}
	for rows.Next() {
		var item SyncItem
		if err := scanSyncItem(rows, &item); err != nil {
			return nil, err
		}
		items = append(items, item)
	}
	return items, rows.Err()
}

// HistoryKey is the server setting that holds Store.History. backup.Restore removes it.
const HistoryKey = "sync.history"

func (s *Store) loadHistory(ctx context.Context) error {
	if _, err := s.DB.ExecContext(ctx, `INSERT OR IGNORE INTO server_settings (key, value) VALUES (?, ?)`, HistoryKey, randomID()); err != nil {
		return err
	}
	var err error
	s.History, err = s.Setting(ctx, HistoryKey)
	return err
}

// LatestSeq is the newest cursor the sync feed has given out, to anyone.
func (s *Store) LatestSeq(ctx context.Context) (int64, error) {
	var seq int64
	err := s.DB.QueryRowContext(ctx, `SELECT COALESCE(MAX(seq), 0) FROM sqlite_sequence WHERE name = 'sync_items'`).Scan(&seq)
	return seq, err
}
