package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"unicode"
)

// Details are a book's editable details by field name, as JSON values (B10.4).
type Details map[string]any

// peopleFields are the roles of Credits, by the field that edits them.
func (c *Credits) lists() map[string]*[]string {
	return map[string]*[]string{
		"writers": &c.Writers, "pencillers": &c.Pencillers, "inkers": &c.Inkers, "colorists": &c.Colorists,
		"letterers": &c.Letterers, "coverArtists": &c.CoverArtists, "editors": &c.Editors, "translators": &c.Translators,
		"genres": &c.Genres, "tags": &c.Tags, "characters": &c.Characters, "teams": &c.Teams, "storyArcs": &c.StoryArcs,
	}
}

// Details lists the book's editable details.
func (b *Book) Details() Details {
	authors := []string{}
	for _, a := range b.Authors {
		authors = append(authors, a.Name)
	}
	d := Details{
		"title": b.Title, "subtitle": b.Subtitle, "authors": authors, "description": b.Description, "series": b.Series,
		"number": b.SeriesIndex, "volume": b.Volume, "chapter": b.Chapter, "special": b.Special, "publisher": b.Publisher,
		"year": b.Year, "month": b.Month, "language": b.Language, "ageRating": b.Credits.AgeRating,
	}
	for name, list := range b.Credits.lists() {
		d[name] = slices.Concat([]string{}, *list)
	}
	return d
}

// ErrBadDetail is a field or value EditBooks doesn't take; its text says which.
type ErrBadDetail string

func (e ErrBadDetail) Error() string { return string(e) }

const maxDetail = 20000

// setDetail changes one of the book's details.
func (b *Book) setDetail(field string, raw json.RawMessage) error {
	text := func(dst *string, limit int, required bool) error {
		var s string
		if json.Unmarshal(raw, &s) != nil {
			return ErrBadDetail(field + " must be text")
		}
		if s = strings.TrimSpace(s); len(s) > limit || required && s == "" {
			return ErrBadDetail(fmt.Sprintf("%s must be 1 to %d characters", field, limit))
		}
		*dst = s
		return nil
	}
	list := func(dst *[]string) error {
		var in []string
		if json.Unmarshal(raw, &in) != nil || len(in) > 200 {
			return ErrBadDetail(field + " must be a list of at most 200 names")
		}
		out := cleanNames(in)
		if slices.ContainsFunc(out, func(s string) bool { return len(s) > 300 }) {
			return ErrBadDetail(field + " has a name that's too long")
		}
		*dst = out
		return nil
	}
	num := func(dst **float64) error {
		var f *float64
		if json.Unmarshal(raw, &f) != nil || f != nil && (*f < -1000 || *f > 1e6) {
			return ErrBadDetail(field + " must be a number")
		}
		*dst = f
		return nil
	}
	whole := func(dst **int64, from, to int64) error {
		var n *int64
		if json.Unmarshal(raw, &n) != nil || n != nil && (*n < from || *n > to) {
			return ErrBadDetail(fmt.Sprintf("%s must be a whole number from %d to %d", field, from, to))
		}
		*dst = n
		return nil
	}
	switch field {
	case "title":
		if err := text(&b.Title, 1000, true); err != nil {
			return err
		}
		b.SortTitle = SortTitle(b.Title)
		return nil
	case "subtitle":
		return text(&b.Subtitle, 1000, false)
	case "description":
		return text(&b.Description, maxDetail, false)
	case "series":
		return text(&b.Series, 500, false)
	case "publisher":
		return text(&b.Publisher, 300, false)
	case "language":
		return text(&b.Language, 35, false)
	case "ageRating":
		return text(&b.Credits.AgeRating, 100, false)
	case "number":
		return num(&b.SeriesIndex)
	case "volume":
		return num(&b.Volume)
	case "chapter":
		return num(&b.Chapter)
	case "year":
		b.DateSource = "edited"
		return whole(&b.Year, 0, 2999)
	case "month":
		b.DateSource = "edited"
		return whole(&b.Month, 1, 12)
	case "special":
		if json.Unmarshal(raw, &b.Special) != nil {
			return ErrBadDetail("special must be true or false")
		}
		return nil
	case "authors":
		var names []string
		if err := list(&names); err != nil {
			return err
		}
		b.setAuthors(names)
		return nil
	}
	if dst, ok := b.Credits.lists()[field]; ok {
		return list(dst)
	}
	return ErrBadDetail("unknown field " + field)
}

func (b *Book) setAuthors(names []string) {
	had := map[string]string{}
	for _, a := range b.Authors {
		had[a.Name] = a.Sort
	}
	b.Authors, b.SortAuthor = nil, ""
	for _, name := range names {
		sort := had[name]
		if sort == "" {
			sort = SortName(name)
		}
		b.Authors = append(b.Authors, Author{Name: name, Sort: sort})
	}
	if len(b.Authors) > 0 {
		b.SortAuthor = b.Authors[0].Sort
	}
}

// SortName turns "George Eliot" into "Eliot, George" when no explicit sort key exists.
func SortName(name string) string {
	parts := strings.Fields(name)
	if len(parts) < 2 || strings.Contains(name, ",") {
		return name
	}
	return parts[len(parts)-1] + ", " + strings.Join(parts[:len(parts)-1], " ")
}

// cleanNames trims names and leaves out empty and repeated ones.
func cleanNames(in []string) []string {
	out, seen := []string{}, map[string]bool{}
	for _, s := range in {
		s = strings.TrimSpace(strings.Map(func(r rune) rune {
			if unicode.IsControl(r) {
				return ' '
			}
			return r
		}, s))
		if key := strings.ToLower(s); s != "" && !seen[key] {
			seen[key] = true
			out = append(out, s)
		}
	}
	return out
}

// detailJSON keeps null as it is, where mustJSON writes an empty list.
func detailJSON(v any) string {
	raw, _ := json.Marshal(v)
	return string(raw)
}

type edit struct {
	value, original string
}

func bookEdits(ctx context.Context, tx *sql.Tx, id string) (map[string]edit, error) {
	rows, err := tx.QueryContext(ctx, `SELECT field, value, original FROM book_edits WHERE book_id = ?`, id)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]edit{}
	for rows.Next() {
		var field string
		var e edit
		if err := rows.Scan(&field, &e.value, &e.original); err != nil {
			return nil, err
		}
		out[field] = e
	}
	return out, rows.Err()
}

// keepEdits puts a book's edited details over what a scan just read, which is kept in
// case they're unlocked.
func keepEdits(ctx context.Context, tx *sql.Tx, b *Book) error {
	edits, err := bookEdits(ctx, tx, b.ID)
	if err != nil || len(edits) == 0 {
		return err
	}
	read := b.Details()
	for field, e := range edits {
		if found, ok := read[field]; ok {
			if _, err := tx.ExecContext(ctx, `UPDATE book_edits SET original = ? WHERE book_id = ? AND field = ?`, detailJSON(found), b.ID, field); err != nil {
				return err
			}
			if err := b.setDetail(field, json.RawMessage(e.value)); err != nil {
				return err
			}
		}
	}
	if !edited(edits, "authors") && (edited(edits, "writers") || edited(edits, "pencillers")) {
		b.creditAuthors()
	}
	return nil
}

func edited(edits map[string]edit, field string) bool {
	_, ok := edits[field]
	return ok
}

// creditAuthors names a comic's writers and pencillers as its authors, once either changes.
func (b *Book) creditAuthors() {
	if comicFormat(b.Format) {
		b.setAuthors(cleanNames(slices.Concat(b.Credits.Writers, b.Credits.Pencillers)))
	}
}

// Edit is a change to books' details. Set replaces fields, Add adds names to lists, and
// Unlock gives fields back to what their files say.
type Edit struct {
	Set    map[string]json.RawMessage
	Add    map[string][]string
	Unlock []string
	// KeepLocked leaves fields that are locked already as they are.
	KeepLocked bool
}

// EditBooks changes the details of books, all or none of them.
func (s *Store) EditBooks(ctx context.Context, ids []string, change Edit) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		for _, id := range ids {
			b, err := scanBook(tx.QueryRowContext(ctx, `SELECT `+bookColumns+` FROM books b WHERE b.id = ?`, id))
			if errors.Is(err, sql.ErrNoRows) {
				return ErrNotFound
			}
			if err != nil {
				return err
			}
			if err := s.editBook(ctx, tx, b, change); err != nil {
				return err
			}
		}
		return nil
	})
}

func (s *Store) editBook(ctx context.Context, tx *sql.Tx, b *Book, change Edit) error {
	if err := tx.QueryRowContext(ctx, `SELECT date_source, sort_title FROM books WHERE id = ?`, b.ID).Scan(&b.DateSource, &b.SortTitle); err != nil {
		return err
	}
	edits, err := bookEdits(ctx, tx, b.ID)
	if err != nil {
		return err
	}
	was := b.Details()
	set := map[string]json.RawMessage{}
	for field, value := range change.Set {
		set[field] = value
	}
	for field, names := range change.Add {
		had, ok := was[field].([]string)
		if !ok {
			return ErrBadDetail(field + " isn't a list")
		}
		set[field] = json.RawMessage(detailJSON(cleanNames(slices.Concat(had, names))))
	}
	if change.KeepLocked {
		for field := range edits {
			delete(set, field)
		}
	}
	stale := false
	for _, field := range change.Unlock {
		e, ok := edits[field]
		if !ok {
			continue
		}
		delete(edits, field)
		if _, err := tx.ExecContext(ctx, `DELETE FROM book_edits WHERE book_id = ? AND field = ?`, b.ID, field); err != nil {
			return err
		}
		stale = true // the next scan reads the file again, for what else follows from it
		if _, ok := was[field]; !ok {
			continue // the cover, which the scanner restores
		}
		if err := b.setDetail(field, json.RawMessage(e.original)); err != nil {
			return err
		}
	}
	for field, value := range set {
		if err := b.setDetail(field, value); err != nil {
			return err
		}
		saved := detailJSON(b.Details()[field])
		if e, ok := edits[field]; ok {
			edits[field] = edit{saved, e.original}
		} else {
			edits[field] = edit{saved, detailJSON(was[field])}
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO book_edits (book_id, field, value, original, edited_at) VALUES (?, ?, ?, ?, ?)
			ON CONFLICT (book_id, field) DO UPDATE SET value = excluded.value, edited_at = excluded.edited_at`,
			b.ID, field, edits[field].value, edits[field].original, s.nowUnix()); err != nil {
			return err
		}
	}
	credited := func(field string) bool {
		return edited(edits, field) || slices.Contains(change.Unlock, field)
	}
	if !edited(edits, "authors") && (credited("writers") || credited("pencillers")) {
		b.creditAuthors()
	}
	if b.SeriesID, b.Series, err = s.linkSeries(ctx, tx, b.LibraryID, b.Series); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `UPDATE books SET title = ?, sort_title = ?, subtitle = NULLIF(?, ''), authors = ?, sort_author = ?,
		series_id = NULLIF(?, ''), series = NULLIF(?, ''), series_index = ?, volume = ?, chapter = ?, special = ?, year = ?, month = ?,
		date_source = ?, language = NULLIF(?, ''), description = NULLIF(?, ''), publisher = NULLIF(?, ''), credits = ?, min_age = ?, updated_at = ?,
		extract_version = CASE WHEN ? THEN 0 ELSE extract_version END WHERE id = ?`,
		b.Title, b.SortTitle, b.Subtitle, mustJSON(b.Authors), b.SortAuthor, b.SeriesID, b.Series, b.SeriesIndex, b.Volume, b.Chapter, b.Special,
		b.Year, b.Month, b.DateSource, b.Language, b.Description, b.Publisher, creditsJSON(b.Credits), MinAge(b.Credits.AgeRating), s.nowUnix(), stale, b.ID); err != nil {
		return err
	}
	return indexBook(ctx, tx, b)
}

// LockCover records that an admin chose a book's cover, so scans leave it.
func (s *Store) LockCover(ctx context.Context, id string, from any) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `INSERT INTO book_edits (book_id, field, value, original, edited_at) VALUES (?, 'cover', ?, 'null', ?)
			ON CONFLICT (book_id, field) DO UPDATE SET value = excluded.value, edited_at = excluded.edited_at`, id, mustJSON(from), s.nowUnix()); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `UPDATE books SET has_cover = 1, updated_at = MAX(updated_at + 1, ?) WHERE id = ?`, s.nowUnix(), id)
		return err
	})
}

// UnlockCover gives a book its file's cover again; has says whether the file has one.
func (s *Store) UnlockCover(ctx context.Context, id string, has bool) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `DELETE FROM book_edits WHERE book_id = ? AND field = 'cover'`, id); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `UPDATE books SET has_cover = ?, updated_at = MAX(updated_at + 1, ?) WHERE id = ?`, has, s.nowUnix(), id)
		return err
	})
}

// EditedFields lists the locked fields of books, by book.
func (s *Store) EditedFields(ctx context.Context, ids []string) (map[string][]string, error) {
	out := map[string][]string{}
	for chunk := range slices.Chunk(ids, 500) {
		rows, err := s.DB.QueryContext(ctx, `SELECT book_id, field FROM book_edits WHERE book_id IN (?`+strings.Repeat(", ?", len(chunk)-1)+`) ORDER BY field`, anys(chunk)...)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			var id, field string
			if err := rows.Scan(&id, &field); err != nil {
				rows.Close()
				return nil, err
			}
			out[id] = append(out[id], field)
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return nil, err
		}
	}
	return out, nil
}

// LibraryEdits lists the locked fields of a library's books, by book.
func (s *Store) LibraryEdits(ctx context.Context, libraryID int64) (map[string]map[string]bool, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT e.book_id, e.field FROM book_edits e JOIN books b ON b.id = e.book_id WHERE b.library_id = ?`, libraryID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]map[string]bool{}
	for rows.Next() {
		var id, field string
		if err := rows.Scan(&id, &field); err != nil {
			return nil, err
		}
		if out[id] == nil {
			out[id] = map[string]bool{}
		}
		out[id][field] = true
	}
	return out, rows.Err()
}

// SeriesEdit is a change to a series' own record; nil leaves a field as it is.
type SeriesEdit struct {
	Name, Description, Direction, CoverBook *string
}

// EditSeries changes a series' record. Naming it as another series of its library puts
// the two together. It returns the id of the series that's left.
func (s *Store) EditSeries(ctx context.Context, id string, change SeriesEdit) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		var libraryID int64
		if err := tx.QueryRowContext(ctx, `SELECT library_id FROM series WHERE id = ?`, id).Scan(&libraryID); errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		} else if err != nil {
			return err
		}
		if change.Name != nil {
			if err := s.renameSeries(ctx, tx, libraryID, id, strings.TrimSpace(*change.Name)); err != nil {
				return err
			}
		}
		if change.Description != nil {
			if _, err := tx.ExecContext(ctx, `UPDATE series SET description = ? WHERE id = ?`, strings.TrimSpace(*change.Description), id); err != nil {
				return err
			}
		}
		if change.Direction != nil {
			if _, err := tx.ExecContext(ctx, `UPDATE series SET direction = ? WHERE id = ?`, *change.Direction, id); err != nil {
				return err
			}
		}
		if change.CoverBook != nil {
			if _, err := tx.ExecContext(ctx, `UPDATE series SET cover_book = NULLIF(?, '') WHERE id = ?`, *change.CoverBook, id); err != nil {
				return err
			}
		}
		return nil
	})
}

func (s *Store) renameSeries(ctx context.Context, tx *sql.Tx, libraryID int64, id, name string) error {
	key := seriesKey(name)
	var other string
	err := tx.QueryRowContext(ctx, `SELECT series_id FROM series_keys WHERE library_id = ? AND key = ?`, libraryID, key).Scan(&other)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if err == nil && other != id { // the two are one series now
		for _, q := range []string{`UPDATE series_keys SET series_id = ? WHERE series_id = ?`, `UPDATE books SET series_id = ? WHERE series_id = ?`} {
			if _, err := tx.ExecContext(ctx, q, id, other); err != nil {
				return err
			}
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM series WHERE id = ?`, other); err != nil {
			return err
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO series_keys (library_id, key, series_id) VALUES (?, ?, ?)`, libraryID, key, id); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `UPDATE series SET name = ?, sort_name = ?, named = 1 WHERE id = ?`, name, SortTitle(name), id); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `UPDATE books SET series = ? WHERE series_id = ?`, name, id); err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `UPDATE books_fts SET series = ? WHERE book_id IN (SELECT id FROM books WHERE series_id = ?)`, name, id)
	return err
}
