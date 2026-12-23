package store

import (
	"context"
	"database/sql"
	"errors"
)

// Tracker is a reader's sign-in at AniList (B12.8).
type Tracker struct {
	Token     string
	Name      string
	ExpiresAt int64
	Refused   bool
}

// TrackedSeries is a series whose finished volumes a reader sends to AniList.
type TrackedSeries struct {
	UserID   int64  `json:"-"`
	SeriesID string `json:"seriesId"`
	Series   string `json:"series"`
	MediaID  int    `json:"mediaId"`
	Title    string `json:"title"`
	Page     string `json:"page"`
	// Volumes and Chapters are the last sent, at SentAt.
	Volumes  int    `json:"volumes"`
	Chapters int    `json:"chapters"`
	SentAt   int64  `json:"sentAt"`
	Due      int64  `json:"due"` // when it's sent next, 0 when it's all sent
	Error    string `json:"error"`
}

// undoTime is how long a finished book waits before it's sent, in case it was a slip.
const undoTime = 60

func (s *Store) Tracker(ctx context.Context, userID int64) (*Tracker, error) {
	var t Tracker
	err := s.DB.QueryRowContext(ctx, `SELECT token, name, expires_at, refused FROM trackers WHERE user_id = ?`, userID).
		Scan(&t.Token, &t.Name, &t.ExpiresAt, &t.Refused)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return &t, err
}

// SetTracker signs a reader in at AniList, or again. As someone else there, they choose
// their series again.
func (s *Store) SetTracker(ctx context.Context, userID int64, t Tracker) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `DELETE FROM trackers WHERE user_id = ? AND name <> ?`, userID, t.Name); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO trackers (user_id, token, name, expires_at) VALUES (?, ?, ?, ?)
			ON CONFLICT (user_id) DO UPDATE SET token = excluded.token, expires_at = excluded.expires_at, refused = 0`,
			userID, t.Token, t.Name, t.ExpiresAt)
		return err
	})
}

// RemoveTracker forgets the token, and which series were sent.
func (s *Store) RemoveTracker(ctx context.Context, userID int64) error {
	_, err := s.DB.ExecContext(ctx, `DELETE FROM trackers WHERE user_id = ?`, userID)
	return err
}

// TrackerRefused stops sending for a reader until they connect again.
func (s *Store) TrackerRefused(ctx context.Context, userID int64, token string) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE trackers SET refused = 1 WHERE user_id = ? AND token = ?`, userID, token)
	return err
}

// Track sends a series from now on, beginning with what's finished already.
func (s *Store) Track(ctx context.Context, t TrackedSeries) error {
	_, err := s.DB.ExecContext(ctx, `INSERT OR REPLACE INTO tracked_series (user_id, series_id, media_id, title, page, due) VALUES (?, ?, ?, ?, ?, ?)`,
		t.UserID, t.SeriesID, t.MediaID, t.Title, t.Page, s.nowUnix())
	return err
}

func (s *Store) Untrack(ctx context.Context, userID int64, seriesID string) error {
	_, err := s.DB.ExecContext(ctx, `DELETE FROM tracked_series WHERE user_id = ? AND series_id = ?`, userID, seriesID)
	return err
}

const trackedColumns = `SELECT t.user_id, t.series_id, s.name, t.media_id, t.title, t.page, t.volumes, t.chapters, t.sent_at, t.due, t.error
	FROM tracked_series t JOIN series s ON s.id = t.series_id `

func (s *Store) tracked(ctx context.Context, where string, args ...any) ([]TrackedSeries, error) {
	rows, err := s.DB.QueryContext(ctx, trackedColumns+where, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []TrackedSeries{}
	for rows.Next() {
		var t TrackedSeries
		if err := rows.Scan(&t.UserID, &t.SeriesID, &t.Series, &t.MediaID, &t.Title, &t.Page, &t.Volumes, &t.Chapters, &t.SentAt, &t.Due, &t.Error); err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// Tracked is every series a reader sends, less those with only private books when the
// request is locked.
func (s *Store) Tracked(ctx context.Context, userID int64) ([]TrackedSeries, error) {
	return s.tracked(ctx, `WHERE t.user_id = ? AND EXISTS (SELECT 1 FROM books b WHERE b.series_id = t.series_id AND `+unlessPrivate(ctx)+`)
		ORDER BY s.sort_name`, userID)
}

// TrackedDue is what's to be sent now, for readers whose sign-in still works.
func (s *Store) TrackedDue(ctx context.Context) ([]TrackedSeries, error) {
	return s.tracked(ctx, `JOIN trackers r ON r.user_id = t.user_id JOIN users u ON u.id = t.user_id
		WHERE t.due > 0 AND t.due <= ? AND r.refused = 0 AND u.disabled = 0 ORDER BY t.due LIMIT 50`, s.nowUnix())
}

// FinishedIn is the last whole volume, and the last whole chapter, a reader finished in a series.
// A chapter's file may say which volume it's in, which doesn't finish the volume. Private
// books don't count: this is what leaves the server.
func (s *Store) FinishedIn(ctx context.Context, userID int64, seriesID string) (volumes, chapters int, err error) {
	ctx = Locked(ctx, userID)
	err = s.DB.QueryRowContext(ctx, `SELECT
		COALESCE(MAX(CASE WHEN b.chapter IS NULL THEN CAST(COALESCE(b.volume, b.series_index) AS INTEGER) END), 0),
		COALESCE(MAX(CAST(b.chapter AS INTEGER)), 0)
		FROM books b JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ?
		WHERE b.series_id = ? AND b.special = 0 AND ub.status = 'finished' AND `+unlessPrivate(ctx), userID, seriesID).Scan(&volumes, &chapters)
	return volumes, chapters, err
}

// TrackedSent records what was sent for t. A book finished meanwhile is still due.
func (s *Store) TrackedSent(ctx context.Context, t TrackedSeries) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE tracked_series SET volumes = ?, chapters = ?, sent_at = ?, error = '', due = CASE WHEN due = ? THEN 0 ELSE due END
		WHERE user_id = ? AND series_id = ? AND media_id = ?`, t.Volumes, t.Chapters, s.nowUnix(), t.Due, t.UserID, t.SeriesID, t.MediaID)
	return err
}

// TrackedFailed tries t again after so many seconds, or with 0 not until more is finished.
func (s *Store) TrackedFailed(ctx context.Context, t TrackedSeries, why string, after int64) error {
	due := int64(0)
	if after > 0 {
		due = s.nowUnix() + after
	}
	_, err := s.DB.ExecContext(ctx, `UPDATE tracked_series SET error = ?, due = ? WHERE user_id = ? AND series_id = ? AND media_id = ?`,
		why, due, t.UserID, t.SeriesID, t.MediaID)
	return err
}

// trackFinished has a book that was just finished sent, if its series is.
func (s *Store) trackFinished(ctx context.Context, tx *sql.Tx, userID int64, bookID string) error {
	_, err := tx.ExecContext(ctx, `UPDATE tracked_series SET due = ? WHERE user_id = ? AND series_id = (SELECT series_id FROM books WHERE id = ?)`,
		s.nowUnix()+undoTime, userID, bookID)
	return err
}
