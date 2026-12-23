package store

import (
	"context"
	"database/sql"
	"fmt"
	"regexp"
	"strconv"
	"strings"
)

// Access is what a reader may do and see (backlog B14.2). An admin's is always Everything.
type Access struct {
	// Libraries the user is limited to; empty means all.
	LibraryIDs  []int64 `json:"libraryIds"`
	CanDownload bool    `json:"canDownload"`
	CanUpload   bool    `json:"canUpload"`
	CanEdit     bool    `json:"canEdit"` // books' details and covers
	// MaxAge hides books rated for older readers; nil is no limit. With one,
	// HideUnrated also hides books without a rating that's understood.
	MaxAge      *int `json:"maxAge"`
	HideUnrated bool `json:"hideUnrated"`
}

// ReaderAccess is what a new reader gets unless an admin says otherwise.
func ReaderAccess() Access {
	return Access{LibraryIDs: []int64{}, CanDownload: true, HideUnrated: true}
}

// Everything is an admin's access. Only their libraries can be limited.
func (a Access) Everything() Access {
	return Access{LibraryIDs: a.LibraryIDs, CanDownload: true, CanUpload: true, CanEdit: true, HideUnrated: true}
}

func setAccess(ctx context.Context, tx *sql.Tx, userID int64, admin bool, a Access) error {
	if admin {
		a = a.Everything()
	}
	if _, err := tx.ExecContext(ctx, `UPDATE users SET can_download = ?, can_upload = ?, can_edit = ?, max_age = ?, hide_unrated = ? WHERE id = ?`,
		a.CanDownload, a.CanUpload, a.CanEdit, a.MaxAge, a.HideUnrated, userID); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM user_libraries WHERE user_id = ?`, userID); err != nil {
		return err
	}
	for _, id := range a.LibraryIDs {
		if _, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO user_libraries (user_id, library_id) VALUES (?, ?)`, userID, id); err != nil {
			return err
		}
	}
	return nil
}

// visibleTo is the condition on books b that a user may see them: in their libraries (no
// user_libraries rows = all), within their age limit, and neither hidden nor in a library
// removed in Admin. Every query that shows a user books needs it. User 0 has no limits.
func visibleTo(userID int64) string {
	return strings.ReplaceAll(`((NOT EXISTS (SELECT 1 FROM user_libraries WHERE user_id = @user)
	OR b.library_id IN (SELECT library_id FROM user_libraries WHERE user_id = @user))
	AND CASE WHEN b.min_age IS NULL
		THEN NOT EXISTS (SELECT 1 FROM users WHERE id = @user AND max_age IS NOT NULL AND hide_unrated)
		ELSE b.min_age <= COALESCE((SELECT max_age FROM users WHERE id = @user), 1000) END
	AND b.library_id NOT IN (SELECT id FROM libraries WHERE removed_at IS NOT NULL) AND b.hidden = 0)`,
		"@user", strconv.FormatInt(userID, 10))
}

// ageRatings are the ratings without an age in their name: ComicInfo's, and those
// publishers print. The youngest reader each is for.
var ageRatings = map[string]int{
	"early childhood": 0, "everyone": 0, "e": 0, "g": 0, "all ages": 0, "a": 0, "kids to adults": 6, "pg": 8,
	"teen": 13, "teens": 13, "t": 13, "teen+": 15, "t+": 15, "m": 17, "mature": 17, "mature readers": 17,
	"parental advisory": 17, "explicit content": 17, "r": 17, "adult": 18, "adults": 18, "adults only": 18, "max": 18, "x": 18,
}

var agePattern = regexp.MustCompile(`\d+`)

// MinAge is the youngest age a rating such as "Teen", "MA15+" or "Ages 9-12" is for, or
// nil when it isn't one that's understood, as for "Rating Pending".
func MinAge(rating string) *int {
	rating = strings.TrimPrefix(strings.ToLower(strings.TrimSpace(rating)), "rated ")
	age, ok := ageRatings[rating]
	if !ok {
		var err error
		if age, err = strconv.Atoi(agePattern.FindString(rating)); err != nil || age > 21 {
			return nil
		}
	}
	return &age
}

// fillAges works out min_age for the books there were before migration 25.
func fillAges(ctx context.Context, tx *sql.Tx) error {
	rows, err := tx.QueryContext(ctx, `SELECT DISTINCT json_extract(credits, '$.ageRating') FROM books
		WHERE json_valid(credits) AND json_extract(credits, '$.ageRating') <> ''`)
	if err != nil {
		return err
	}
	defer rows.Close()
	var ratings []string
	for rows.Next() {
		var rating string
		if err := rows.Scan(&rating); err != nil {
			return err
		}
		ratings = append(ratings, rating)
	}
	if err := rows.Err(); err != nil {
		return err
	}
	for _, rating := range ratings {
		if _, err := tx.ExecContext(ctx, `UPDATE books SET min_age = ? WHERE json_valid(credits) AND json_extract(credits, '$.ageRating') = ?`,
			MinAge(rating), rating); err != nil {
			return fmt.Errorf("age rating %q: %w", rating, err)
		}
	}
	return nil
}
