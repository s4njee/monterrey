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
		if err := writeBookSync(ctx, tx, userID, bookID, updatedAt, state); err != nil {
			return state, err
		}
	}
	return state, tx.Commit()
}

// PutSyncItem replaces an annotation or membership only for a newer client clock.
// Removing an item writes a tombstone, so a delayed offline edit cannot recreate it.
func (s *Store) PutSyncItem(ctx context.Context, userID int64, item SyncItem) (SyncItem, error) {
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
// (kind "mark") are left out unless marks is set: clients from before PR-8
// stop at a kind they don't know.
func (s *Store) SyncChanges(ctx context.Context, userID, since int64, limit int, marks bool) ([]SyncItem, error) {
	return s.syncItems(ctx, `SELECT i.seq, i.book_id, i.kind, i.item_id, i.updated_at, i.payload
		FROM sync_items i JOIN books b ON b.id = i.book_id
		WHERE i.user_id = ? AND i.seq > ? AND (? OR i.kind != 'mark') AND `+accessClause+` ORDER BY i.seq LIMIT ?`,
		userID, since, marks, userID, userID, limit)
}

func (s *Store) BookHighlights(ctx context.Context, userID int64, bookID string) ([]SyncItem, error) {
	return s.syncItems(ctx, `SELECT seq, book_id, kind, item_id, updated_at, payload FROM sync_items
		WHERE user_id = ? AND book_id = ? AND kind = 'highlight' ORDER BY seq`, userID, bookID)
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
