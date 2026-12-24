package store

import (
	"context"
	"database/sql"
	"slices"
	"strings"
)

// Roles a book's terms have (B10.5): people, subjects and publisher.
var termRoles = []string{"author", "artist", "crew", "genre", "tag", "publisher", "character", "team", "arc"}

// Term is a name in a role. Role "person" is anyone who made the book.
type Term struct{ Role, Name string }

// ValidTermRole reports a role to browse and filter by.
func ValidTermRole(role string) bool { return role == "person" || slices.Contains(termRoles, role) }

// Terms lists who made the book and what it's about, by role.
func (b *Book) Terms() map[string][]string {
	c := &b.Credits
	authors := slices.Clone(c.Writers)
	for _, a := range b.Authors {
		// A comic's authors are its writers and pencillers; those count as artists.
		if !slices.Contains(c.Pencillers, a.Name) {
			authors = append(authors, a.Name)
		}
	}
	return map[string][]string{
		"author": authors, "artist": slices.Concat(c.Pencillers, c.Inkers, c.Colorists, c.Letterers, c.CoverArtists),
		"crew": slices.Concat(c.Editors, c.Translators), "genre": c.Genres, "tag": c.Tags, "publisher": {b.Publisher},
		"character": c.Characters, "team": c.Teams, "arc": c.StoryArcs,
	}
}

// indexBook writes what a book is found, browsed and filtered by.
func indexBook(ctx context.Context, tx *sql.Tx, b *Book) error {
	if err := indexTitle(ctx, tx, b.ID); err != nil {
		return err
	}
	return indexTerms(ctx, tx, b)
}

// indexTerms writes the names a book can be browsed by.
func indexTerms(ctx context.Context, tx *sql.Tx, b *Book) error {
	if _, err := tx.ExecContext(ctx, `DELETE FROM book_terms WHERE book_id = ?`, b.ID); err != nil {
		return err
	}
	for role, names := range b.Terms() {
		for _, name := range names {
			if name = strings.TrimSpace(name); name == "" {
				continue
			}
			if _, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO book_terms (book_id, role, name) VALUES (?, ?, ?)`, b.ID, role, name); err != nil {
				return err
			}
		}
	}
	return nil
}

// TermCount is a name to browse by and how many books it leads to.
type TermCount struct {
	Name  string `json:"name"`
	Books int    `json:"books"`
}

// Browse lists the names of a role, or the languages, among the books a listing with o's
// filters would show. prefix narrows it to names with a word that starts with it.
func (s *Store) Browse(ctx context.Context, role string, o ListOptions, find string, limit, offset int) ([]TermCount, int, error) {
	where, args := listWhere(ctx, o)
	from := ` FROM books b LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ?`
	name := "t.name"
	switch role {
	case "language":
		name = "lower(b.language)"
		where = append(where, "COALESCE(b.language, '') <> ''")
	case "person":
		from += ` JOIN book_terms t ON t.book_id = b.id AND t.role IN ('author', 'artist', 'crew')`
	default:
		from += ` JOIN book_terms t ON t.book_id = b.id AND t.role = '` + role + `'` // one of termRoles
	}
	if find = strings.TrimSpace(find); find != "" {
		like := strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`).Replace(find) + "%"
		where = append(where, "("+name+` LIKE ? ESCAPE '\' OR `+name+` LIKE ? ESCAPE '\')`)
		args = append(args, like, "% "+like)
	}
	from += ` WHERE ` + strings.Join(where, " AND ") + ` GROUP BY ` + name
	var total int
	if err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM (SELECT 1`+from+`)`, args...).Scan(&total); err != nil {
		return nil, 0, err
	}
	rows, err := s.DB.QueryContext(ctx, `SELECT MIN(`+name+`), COUNT(DISTINCT b.id)`+from+` ORDER BY 1 COLLATE NOCASE LIMIT ? OFFSET ?`, append(args, limit, offset)...)
	if err != nil {
		return nil, 0, err
	}
	defer rows.Close()
	out := []TermCount{}
	for rows.Next() {
		var t TermCount
		if err := rows.Scan(&t.Name, &t.Books); err != nil {
			return nil, 0, err
		}
		out = append(out, t)
	}
	return out, total, rows.Err()
}

// filter adds the filters of B10.5.
func (o ListOptions) filter(where []string, args []any) ([]string, []any) {
	add := func(clause string, values ...any) {
		where = append(where, clause)
		args = append(args, values...)
	}
	if o.Kind != "" {
		add("b.library_id IN (SELECT id FROM libraries WHERE kind = ?)", o.Kind)
	}
	switch o.Format {
	case "":
	case "comics":
		add(comicFormats)
	default:
		add("b.format = ?", o.Format)
	}
	for _, t := range o.Terms {
		if t.Role == "person" {
			add("EXISTS (SELECT 1 FROM book_terms t WHERE t.book_id = b.id AND t.role IN ('author', 'artist', 'crew') AND t.name = ?)", t.Name)
		} else {
			add("EXISTS (SELECT 1 FROM book_terms t WHERE t.book_id = b.id AND t.role = ? AND t.name = ?)", t.Role, t.Name)
		}
	}
	if o.YearFrom != 0 {
		add("b.year >= ?", o.YearFrom)
	}
	if o.YearTo != 0 {
		add("b.year <= ?", o.YearTo)
	}
	if o.Language != "" { // "en" finds "en-GB" too
		add("(lower(b.language) = lower(?) OR lower(b.language) LIKE lower(?) || '-%')", o.Language, o.Language)
	}
	if o.PagesMin != 0 {
		add("b.page_count >= ?", o.PagesMin)
	}
	if o.PagesMax != 0 {
		add("b.page_count <= ?", o.PagesMax)
	}
	if o.Rating != 0 {
		add(`EXISTS (SELECT 1 FROM sync_items r WHERE r.user_id = ? AND r.book_id = b.id AND r.kind = 'review'
			AND json_extract(r.payload, '$.deleted') IS NOT 1 AND json_extract(r.payload, '$.rating') >= ?)`, o.UserID, o.Rating)
	}
	return where, args
}
