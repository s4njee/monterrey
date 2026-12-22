package store

import (
	"cmp"
	"context"
	"database/sql"
	"slices"
	"strings"
	"unicode"
)

// Copy is one of several books that are likely the same (B10.11).
type Copy struct {
	ID      string `json:"id"`
	Title   string `json:"title"`
	Library string `json:"library"`
	Path    string `json:"path"`
	Format  string `json:"format"`
	Pages   int    `json:"pages"`
	Size    int64  `json:"size"`
	Shown   bool   `json:"shown"`
	choice  *string
	// why it's likely a copy: what these say must match
	fingerprint, series, place, name, duplicateOf string
}

// Duplicates lists groups of books that are likely copies: the same file, the same place
// in a series, or the same title by the same author. Groups an admin has settled are
// left out unless settled is set.
func (s *Store) Duplicates(ctx context.Context, settled bool) ([][]Copy, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT b.id, b.title, l.name, CASE WHEN b.part = '' THEN b.rel_path ELSE b.rel_path || ' › ' || b.part END,
		b.format, b.page_count, b.size, COALESCE(b.duplicate_of, ''), b.fingerprint, COALESCE(b.series_id, ''),
		COALESCE(b.volume, ''), COALESCE(b.chapter, ''), COALESCE(b.series_index, ''), b.special, b.sort_author, COALESCE(b.year, ''), c.shown_as
		FROM books b JOIN libraries l ON l.id = b.library_id LEFT JOIN duplicate_choices c ON c.book_id = b.id
		WHERE b.missing_since IS NULL AND b.hidden = 0 AND l.removed_at IS NULL ORDER BY b.added_at, b.id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var all []Copy
	for rows.Next() {
		var c Copy
		var volume, chapter, number, author, year string
		var special bool
		if err := rows.Scan(&c.ID, &c.Title, &c.Library, &c.Path, &c.Format, &c.Pages, &c.Size, &c.duplicateOf, &c.fingerprint, &c.series,
			&volume, &chapter, &number, &special, &author, &year, &c.choice); err != nil {
			return nil, err
		}
		if c.series != "" && volume+chapter+number != "" && !special {
			c.place = strings.Join([]string{c.series, volume, chapter, number}, "|")
		}
		if title := lettersOf(c.Title); title != "" && author != "" {
			c.name = title + "|" + lettersOf(author)
			if comicFormat(c.Format) { // a series' issues can share a title
				c.name += "|" + number + "|" + year
			}
		}
		c.Shown = c.duplicateOf == ""
		all = append(all, c)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}

	// Join books that share any of the reasons.
	group := make([]int, len(all))
	var root func(i int) int
	root = func(i int) int {
		if group[i] != i {
			group[i] = root(group[i])
		}
		return group[i]
	}
	byID, first := map[string]int{}, map[string]int{}
	for i := range all {
		group[i] = i
		byID[all[i].ID] = i
	}
	for i, c := range all {
		for _, key := range []string{"f" + c.fingerprint, "p" + c.place, "n" + c.name} {
			if len(key) == 1 {
				continue
			}
			if j, ok := first[key]; ok {
				group[root(i)] = root(j)
			} else {
				first[key] = i
			}
		}
		if j, ok := byID[c.duplicateOf]; ok {
			group[root(i)] = root(j)
		}
	}
	groups := map[int][]Copy{}
	for i, c := range all {
		groups[root(i)] = append(groups[root(i)], c)
	}
	out := [][]Copy{}
	for _, g := range groups {
		done := !slices.ContainsFunc(g, func(c Copy) bool { return c.choice == nil })
		if len(g) > 1 && (settled || !done) {
			out = append(out, g)
		}
	}
	slices.SortFunc(out, func(a, b []Copy) int {
		return cmp.Or(cmp.Compare(strings.ToLower(a[0].Title), strings.ToLower(b[0].Title)), cmp.Compare(a[0].ID, b[0].ID))
	})
	return out, nil
}

func lettersOf(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsNumber(r) {
			return unicode.ToLower(r)
		}
		return -1
	}, s)
}

// ChooseCopy lists shown and hides the other books as copies of it, whatever scans think.
// With shown "", every one of them is listed.
func (s *Store) ChooseCopy(ctx context.Context, shown string, books []string) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		for _, id := range books {
			as := shown
			if id == shown {
				as = ""
			}
			var exists bool
			if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM books WHERE id = ?)`, id).Scan(&exists); err != nil {
				return err
			}
			if !exists {
				return ErrNotFound
			}
			if _, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO duplicate_choices (book_id, shown_as) VALUES (?, ?)`, id, as); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, `UPDATE books SET duplicate_of = NULLIF(?, '') WHERE id = ?`, as, id); err != nil {
				return err
			}
		}
		return nil
	})
}

// DuplicateChoices maps books to the one an admin lists instead, or to "" when they're
// always listed.
func (s *Store) DuplicateChoices(ctx context.Context, libraryID int64) (map[string]string, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT c.book_id, c.shown_as FROM duplicate_choices c JOIN books b ON b.id = c.book_id WHERE b.library_id = ?`, libraryID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]string{}
	for rows.Next() {
		var id, as string
		if err := rows.Scan(&id, &as); err != nil {
			return nil, err
		}
		out[id] = as
	}
	return out, rows.Err()
}

// ShowOrphanedCopies lists copies again when the book listed instead of them is gone or hidden.
func (s *Store) ShowOrphanedCopies(ctx context.Context) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE books SET duplicate_of = NULL WHERE duplicate_of IS NOT NULL
		AND NOT EXISTS (SELECT 1 FROM books k WHERE k.id = books.duplicate_of AND k.missing_since IS NULL AND k.hidden = 0)`)
	return err
}

// SetHidden keeps books out of every list, or shows them again (B10.12).
func (s *Store) SetHidden(ctx context.Context, ids []string, hidden bool) error {
	if err := s.tx(ctx, func(tx *sql.Tx) error {
		for _, id := range ids {
			res, err := tx.ExecContext(ctx, `UPDATE books SET hidden = ? WHERE id = ?`, hidden, id)
			if err != nil {
				return err
			}
			if n, _ := res.RowsAffected(); n == 0 {
				return ErrNotFound
			}
		}
		return nil
	}); err != nil {
		return err
	}
	return s.ShowOrphanedCopies(ctx)
}

// HiddenBook is a book kept out of every list.
type HiddenBook struct {
	ID      string `json:"id"`
	Title   string `json:"title"`
	Library string `json:"library"`
	Path    string `json:"path"`
}

// HiddenBooks lists the books kept out of every list.
func (s *Store) HiddenBooks(ctx context.Context) ([]HiddenBook, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT b.id, b.title, l.name, b.rel_path FROM books b JOIN libraries l ON l.id = b.library_id
		WHERE b.hidden = 1 AND b.missing_since IS NULL ORDER BY b.sort_title COLLATE NOCASE LIMIT 1000`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []HiddenBook{}
	for rows.Next() {
		var b HiddenBook
		if err := rows.Scan(&b.ID, &b.Title, &b.Library, &b.Path); err != nil {
			return nil, err
		}
		out = append(out, b)
	}
	return out, rows.Err()
}

// DeleteBook removes a book and everyone's place and notes in it.
func (s *Store) DeleteBook(ctx context.Context, id string) error {
	err := s.tx(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `DELETE FROM books_fts WHERE book_id = ?`, id); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `DELETE FROM books WHERE id = ?`, id)
		return err
	})
	if err == nil {
		err = s.ShowOrphanedCopies(ctx)
	}
	return err
}

// MoveBook gives a book another file in its library, before the file is read.
func (s *Store) MoveBook(ctx context.Context, id, relPath string) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE books SET rel_path = ?, part = '', extract_version = 0 WHERE id = ?`, relPath, id)
	return err
}
