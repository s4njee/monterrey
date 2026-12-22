package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"unicode/utf8"
)

// Passage is a bounded piece of a reading-order document or PDF page.
// Start and Span are the fraction of the EPUB resource covered by this piece.
type Passage struct {
	Href                string
	Position, Positions int
	Start, Span         float64
	Body                string
}

// replacePassages replaces the text a file has. Text recognised on it (B6.8)
// stays while the file is the same one.
func replacePassages(ctx context.Context, tx *sql.Tx, bookID, fingerprint string, passages []Passage) error {
	var recognised string
	err := tx.QueryRowContext(ctx, "SELECT fingerprint FROM recognitions WHERE book_id = ?", bookID).Scan(&recognised)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if err == nil && recognised != fingerprint {
		if err := removeRecognised(ctx, tx, bookID); err != nil {
			return err
		}
	}
	if _, err := tx.ExecContext(ctx, "DELETE FROM book_passages WHERE book_id = ? AND recognised = 0", bookID); err != nil {
		return err
	}
	return insertPassages(ctx, tx, bookID, passages, false)
}

func insertPassages(ctx context.Context, tx *sql.Tx, bookID string, passages []Passage, recognised bool) error {
	if len(passages) == 0 {
		return nil
	}
	insert, err := tx.PrepareContext(ctx, `INSERT INTO book_passages
		(book_id, href, position, positions, start, span, body, recognised) VALUES (?, ?, ?, ?, ?, ?, ?, ?)`)
	if err != nil {
		return err
	}
	defer insert.Close()
	for _, p := range passages {
		if _, err := insert.ExecContext(ctx, bookID, p.Href, p.Position, p.Positions, p.Start, p.Span, p.Body, recognised); err != nil {
			return err
		}
	}
	return nil
}

type PassageHit struct {
	Snippet PassageSnippet `json:"snippet"`
	Locator PassageLocator `json:"locator"`
}

type PassageSnippet struct {
	Before    string `json:"before,omitempty"`
	Highlight string `json:"highlight"`
	After     string `json:"after,omitempty"`
}

type PassageLocator struct {
	Href      string           `json:"href"`
	Type      string           `json:"type"`
	Locations PassageLocations `json:"locations"`
	Text      *PassageSnippet  `json:"text,omitempty"`
}

type PassageLocations struct {
	Position         int      `json:"position"`
	Progression      float64  `json:"progression"`
	TotalProgression float64  `json:"totalProgression"`
	Fragments        []string `json:"fragments,omitempty"`
}

func (s *Store) passageMatches(ctx context.Context, query string, books []BookWithState) (map[string][]PassageHit, error) {
	args := []any{query}
	marks := make([]string, 0, len(books))
	byID := make(map[string]*Book, len(books))
	for _, b := range books {
		args = append(args, b.ID)
		marks = append(marks, "?")
		byID[b.ID] = b.Book
	}
	args = append(args, query)
	// Rank once per book, then build snippets only for the winning passages.
	rows, err := s.DB.QueryContext(ctx, `WITH matching AS MATERIALIZED (
		SELECT p.id, p.book_id, book_text_fts.rank AS score
		FROM book_text_fts JOIN book_passages p ON p.id = book_text_fts.rowid
		WHERE book_text_fts MATCH ? AND p.book_id IN (`+strings.Join(marks, ",")+`)
	), ranked AS (
		SELECT id, row_number() OVER (PARTITION BY book_id ORDER BY score, id) AS place FROM matching
	)
	SELECT p.book_id, p.href, p.position, p.positions, p.start, p.span, p.body,
		snippet(book_text_fts, 0, char(1), char(2), char(3), 22)
	FROM ranked JOIN book_passages p ON p.id = ranked.id
	JOIN book_text_fts ON book_text_fts.rowid = p.id
	WHERE ranked.place <= 3 AND book_text_fts MATCH ? ORDER BY p.book_id, ranked.place`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make(map[string][]PassageHit)
	for rows.Next() {
		var p Passage
		var id, marked string
		if err := rows.Scan(&id, &p.Href, &p.Position, &p.Positions, &p.Start, &p.Span, &p.Body, &marked); err != nil {
			return nil, err
		}
		hit, ok := passageHit(byID[id], p, marked)
		if ok {
			out[id] = append(out[id], hit)
		}
	}
	return out, rows.Err()
}

// BookPassageMatches finds query in one book's indexed text in reading order:
// for a PDF, each page that has it (PR-4). Total counts every matching passage
// before the limit; indexed is false when the book has no text at all, such as
// a scanned PDF.
func (s *Store) BookPassageMatches(ctx context.Context, b *Book, query string, limit int) (hits []PassageHit, total int, indexed bool, err error) {
	if err = s.DB.QueryRowContext(ctx,
		"SELECT EXISTS(SELECT 1 FROM book_passages WHERE book_id = ?)", b.ID).Scan(&indexed); err != nil || !indexed {
		return nil, 0, indexed, err
	}
	q := ftsQuery(query)
	if q == "" {
		return nil, 0, true, nil
	}
	if err = s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM book_text_fts
		JOIN book_passages p ON p.id = book_text_fts.rowid
		WHERE book_text_fts MATCH ? AND p.book_id = ?`, q, b.ID).Scan(&total); err != nil {
		return nil, 0, true, err
	}
	rows, err := s.DB.QueryContext(ctx, `SELECT p.href, p.position, p.positions, p.start, p.span, p.body,
		snippet(book_text_fts, 0, char(1), char(2), char(3), 22)
		FROM book_text_fts JOIN book_passages p ON p.id = book_text_fts.rowid
		WHERE book_text_fts MATCH ? AND p.book_id = ?
		ORDER BY p.position, p.start, p.id LIMIT ?`, q, b.ID, limit)
	if err != nil {
		return nil, 0, true, err
	}
	defer rows.Close()
	for rows.Next() {
		var p Passage
		var marked string
		if err = rows.Scan(&p.Href, &p.Position, &p.Positions, &p.Start, &p.Span, &p.Body, &marked); err != nil {
			return nil, 0, true, err
		}
		if hit, ok := passageHit(b, p, marked); ok {
			hits = append(hits, hit)
		}
	}
	return hits, total, true, rows.Err()
}

func passageHit(b *Book, p Passage, marked string) (PassageHit, bool) {
	plain := strings.NewReplacer("\x01", "", "\x02", "").Replace(marked)
	left, rest, ok := strings.Cut(marked, "\x01")
	match, right, closed := strings.Cut(rest, "\x02")
	if !ok || !closed || match == "" {
		return PassageHit{}, false
	}
	// Ellipses and subsequent matches aren't part of the jump target.
	visible := strings.NewReplacer("\x01", "", "\x02", "", "\x03", "…")
	hit := PassageHit{Snippet: PassageSnippet{visible.Replace(left), match, visible.Replace(right)}}
	loc := PassageLocator{Href: p.Href, Locations: PassageLocations{Position: p.Position}}
	if b.Format == "pdf" {
		loc.Type = "application/pdf"
		loc.Locations.Fragments = []string{fmt.Sprintf("page=%d", p.Position)}
		loc.Locations.TotalProgression = float64(p.Position) / float64(max(1, b.PageCount))
	} else {
		loc.Type = "application/xhtml+xml"
		plain = strings.Trim(plain, "\x03")
		at := strings.Index(p.Body, plain)
		if at >= 0 {
			offset := at + len(strings.TrimPrefix(left, "\x03"))
			end := offset + len(match)
			if end <= len(p.Body) {
				loc.Text = &PassageSnippet{tailText(p.Body[:offset], 60), match, headText(p.Body[end:], 60)}
				loc.Locations.Progression = min(1, p.Start+p.Span*float64(offset)/float64(max(1, len(p.Body))))
			}
		}
		if loc.Text == nil {
			loc.Text = &PassageSnippet{strings.TrimLeft(left, "\x03"), match, strings.TrimRight(visible.Replace(right), "…")}
			loc.Locations.Progression = p.Start
		}
		place := loc.Locations.Progression * float64(p.Positions)
		loc.Locations.Position += min(int(place), max(0, p.Positions-1))
		loc.Locations.TotalProgression = min(1, (float64(p.Position-1)+place)/float64(max(1, b.PageCount)))
	}
	hit.Locator = loc
	return hit, true
}

func headText(text string, n int) string {
	for i := range text {
		if n == 0 {
			return text[:i]
		}
		n--
	}
	return text
}

func tailText(text string, n int) string {
	for i := len(text); i > 0; {
		if n == 0 {
			return text[i:]
		}
		_, size := utf8.DecodeLastRuneInString(text[:i])
		i -= size
		n--
	}
	return text
}
