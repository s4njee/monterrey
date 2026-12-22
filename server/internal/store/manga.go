package store

import (
	"context"
	"strings"
	"time"
)

// Follow is a series a reader follows on the Manga page.
type Follow struct {
	Series string
	// Seen is the newest issue the reader knew of.
	Seen int
}

// MangaFollows returns a reader's follows, newest first.
func (s *Store) MangaFollows(ctx context.Context, userID int64) ([]Follow, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT series, seen FROM manga_follows WHERE user_id = ?
		ORDER BY followed_at DESC, series`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Follow
	for rows.Next() {
		var f Follow
		if err := rows.Scan(&f.Series, &f.Seen); err != nil {
			return nil, err
		}
		out = append(out, f)
	}
	return out, rows.Err()
}

// FollowManga follows a series, or updates the newest issue seen of one.
func (s *Store) FollowManga(ctx context.Context, userID int64, series string, seen int) error {
	_, err := s.DB.ExecContext(ctx, `INSERT INTO manga_follows (user_id, series, seen, followed_at) VALUES (?, ?, ?, ?)
		ON CONFLICT (user_id, series) DO UPDATE SET seen = max(seen, excluded.seen)`,
		userID, series, seen, time.Now().UnixMilli())
	return err
}

func (s *Store) UnfollowManga(ctx context.Context, userID int64, series string) error {
	_, err := s.DB.ExecContext(ctx, `DELETE FROM manga_follows WHERE user_id = ? AND series = ?`, userID, series)
	return err
}

func (s *Store) MangaCountry(ctx context.Context, userID int64) (country string, err error) {
	err = s.DB.QueryRowContext(ctx, `SELECT manga_country FROM users WHERE id = ?`, userID).Scan(&country)
	return country, err
}

func (s *Store) SetMangaCountry(ctx context.Context, userID int64, country string) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE users SET manga_country = ? WHERE id = ?`, country, userID)
	return err
}

// BooksByFile finds the books at paths in a library that a reader may open: path to id.
func (s *Store) BooksByFile(ctx context.Context, userID, libraryID int64, paths []string) (map[string]string, error) {
	found := map[string]string{}
	if len(paths) == 0 {
		return found, nil
	}
	args := []any{libraryID, userID, userID}
	for _, p := range paths {
		args = append(args, p)
	}
	rows, err := s.DB.QueryContext(ctx, `SELECT b.rel_path, b.id FROM books b WHERE b.library_id = ? AND b.missing_since IS NULL AND `+
		accessClause+` AND b.rel_path IN (?`+strings.Repeat(", ?", len(paths)-1)+`) ORDER BY b.part DESC`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var path, id string
		if err := rows.Scan(&path, &id); err != nil {
			return nil, err
		}
		found[path] = id
	}
	return found, rows.Err()
}
