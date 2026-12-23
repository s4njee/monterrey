package store

import (
	"context"
	"encoding/json"
	"regexp"
	"sort"
	"strings"
	"time"
)

// Session is time spent reading a book on one day (B10.9). Its reader's device sends it
// again as it grows.
type Session struct {
	ID      string
	BookID  string
	Day     string // YYYY-MM-DD where the reader is
	Seconds int
	Pages   int
}

// SaveSession records a session, or its growth.
func (s *Store) SaveSession(ctx context.Context, userID int64, x Session) error {
	_, err := s.DB.ExecContext(ctx, `INSERT INTO reading_sessions (user_id, session_id, book_id, day, seconds, pages) VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT (user_id, session_id) DO UPDATE SET seconds = MAX(seconds, excluded.seconds), pages = MAX(pages, excluded.pages)`,
		userID, x.ID, x.BookID, x.Day, x.Seconds, x.Pages)
	return err
}

type StatTotal struct {
	Seconds  int `json:"seconds"`
	Pages    int `json:"pages"`
	Finished int `json:"finished"`
}

type StatDay struct {
	Day     string `json:"day"`
	Seconds int    `json:"seconds"`
	Pages   int    `json:"pages"`
}

type StatYear struct {
	Year int `json:"year"`
	StatTotal
}

type StatAuthor struct {
	Name    string `json:"name"`
	Books   int    `json:"books"` // read this year
	Seconds int    `json:"seconds"`
}

// FinishedBook is a reading that ended this year.
type FinishedBook struct {
	BookID     string   `json:"bookId"`
	Title      string   `json:"title"`
	Authors    []string `json:"authors"`
	StartedAt  int64    `json:"startedAt,omitempty"`
	FinishedAt int64    `json:"finishedAt"`
}

// Stats are a reader's statistics for a year.
type Stats struct {
	Year          int            `json:"year"`
	Total         StatTotal      `json:"total"`
	Days          []StatDay      `json:"days"` // those with any reading
	Years         []StatYear     `json:"years"`
	CurrentStreak int            `json:"currentStreak"`
	LongestStreak int            `json:"longestStreak"`
	Authors       []StatAuthor   `json:"authors"`
	Finished      []FinishedBook `json:"finished"`
}

// SessionRow is a day's reading of one book, for export.
type SessionRow struct {
	Day, BookID, Title, Authors string
	Seconds, Pages              int
}

// Stats works out a reader's statistics. today is the reader's own day; loc their time zone.
func (s *Store) Stats(ctx context.Context, userID int64, year int, today string, loc *time.Location) (*Stats, error) {
	out := &Stats{Year: year, Days: []StatDay{}, Years: []StatYear{}, Authors: []StatAuthor{}, Finished: []FinishedBook{}}
	years := map[int]*StatTotal{}
	yearOf := func(y int) *StatTotal {
		if years[y] == nil {
			years[y] = &StatTotal{}
		}
		return years[y]
	}
	yearOf(year)
	rows, err := s.DB.QueryContext(ctx, `SELECT day, SUM(seconds), SUM(pages) FROM reading_sessions WHERE user_id = ? GROUP BY day ORDER BY day`, userID)
	if err != nil {
		return nil, err
	}
	var previous time.Time
	run := 0
	for rows.Next() {
		var d StatDay
		if err := rows.Scan(&d.Day, &d.Seconds, &d.Pages); err != nil {
			rows.Close()
			return nil, err
		}
		date, err := time.Parse(time.DateOnly, d.Day)
		if err != nil {
			continue
		}
		t := yearOf(date.Year())
		t.Seconds += d.Seconds
		t.Pages += d.Pages
		if date.Year() == year {
			out.Days = append(out.Days, d)
		}
		if run > 0 && date.Equal(previous.AddDate(0, 0, 1)) {
			run++
		} else {
			run = 1
		}
		previous = date
		out.LongestStreak = max(out.LongestStreak, run)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, err
	}
	// A streak holds until a whole day passes without reading.
	if now, err := time.Parse(time.DateOnly, today); err == nil && run > 0 && !previous.Before(now.AddDate(0, 0, -1)) {
		out.CurrentStreak = run
	}

	finished, err := s.FinishedBooks(ctx, userID)
	if err != nil {
		return nil, err
	}
	authors := map[string]*StatAuthor{}
	author := func(name string) *StatAuthor {
		if authors[name] == nil {
			authors[name] = &StatAuthor{Name: name}
		}
		return authors[name]
	}
	for _, f := range finished {
		y := time.UnixMilli(f.FinishedAt).In(loc).Year()
		yearOf(y).Finished++
		if y != year {
			continue
		}
		out.Finished = append(out.Finished, f)
		for _, name := range f.Authors {
			author(name).Books++
		}
	}
	rows, err = s.DB.QueryContext(ctx, `SELECT b.authors, SUM(r.seconds) FROM reading_sessions r JOIN books b ON b.id = r.book_id
		WHERE r.user_id = ? AND r.day LIKE ? AND `+unlessPrivate(ctx)+` GROUP BY b.id`, userID, time.Date(year, 1, 1, 0, 0, 0, 0, time.UTC).Format("2006")+"-%")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var raw string
		var seconds int
		var list []Author
		if err := rows.Scan(&raw, &seconds); err != nil {
			return nil, err
		}
		_ = json.Unmarshal([]byte(raw), &list)
		for _, a := range list {
			author(a.Name).Seconds += seconds
		}
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	for _, a := range authors {
		out.Authors = append(out.Authors, *a)
	}
	sort.Slice(out.Authors, func(i, j int) bool {
		a, b := out.Authors[i], out.Authors[j]
		if a.Books != b.Books {
			return a.Books > b.Books
		}
		if a.Seconds != b.Seconds {
			return a.Seconds > b.Seconds
		}
		return a.Name < b.Name
	})
	out.Authors = out.Authors[:min(len(out.Authors), 10)]
	for y, t := range years {
		out.Years = append(out.Years, StatYear{y, *t})
	}
	sort.Slice(out.Years, func(i, j int) bool { return out.Years[i].Year > out.Years[j].Year })
	out.Total = *years[year]
	return out, nil
}

// FinishedBooks lists the readings a user finished, latest first.
func (s *Store) FinishedBooks(ctx context.Context, userID int64) ([]FinishedBook, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT b.id, b.title, b.authors, i.payload FROM sync_items i JOIN books b ON b.id = i.book_id
		WHERE i.user_id = ? AND i.kind = 'reading' AND json_extract(i.payload, '$.deleted') IS NOT 1 AND json_extract(i.payload, '$.finishedAt') > 0 AND `+unlessPrivate(ctx)+`
		ORDER BY json_extract(i.payload, '$.finishedAt') DESC, i.seq DESC`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []FinishedBook{}
	for rows.Next() {
		var f FinishedBook
		var raw, payload string
		if err := rows.Scan(&f.BookID, &f.Title, &raw, &payload); err != nil {
			return nil, err
		}
		var list []Author
		var r Reading
		_ = json.Unmarshal([]byte(raw), &list)
		if err := json.Unmarshal([]byte(payload), &r); err != nil {
			return nil, err
		}
		f.Authors, f.StartedAt, f.FinishedAt = []string{}, r.StartedAt, r.FinishedAt
		for _, a := range list {
			f.Authors = append(f.Authors, a.Name)
		}
		out = append(out, f)
	}
	return out, rows.Err()
}

// SessionRows lists a user's reading by day and book, for export.
func (s *Store) SessionRows(ctx context.Context, userID int64) ([]SessionRow, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT r.day, r.book_id, COALESCE(b.title, ''), COALESCE((SELECT group_concat(json_extract(a.value, '$.name'), '; ')
		FROM json_each(b.authors) a), ''), SUM(r.seconds), SUM(r.pages) FROM reading_sessions r LEFT JOIN books b ON b.id = r.book_id
		WHERE r.user_id = ? AND `+unlessPrivate(ctx)+` GROUP BY r.day, r.book_id ORDER BY r.day, 3`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []SessionRow
	for rows.Next() {
		var r SessionRow
		if err := rows.Scan(&r.Day, &r.BookID, &r.Title, &r.Authors, &r.Seconds, &r.Pages); err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// ServerStats are totals over every reader: nothing says who read what.
type ServerStats struct {
	Readers  int `json:"readers"` // who read anything in the last 30 days
	Seconds  int `json:"seconds"`
	Pages    int `json:"pages"`
	Finished int `json:"finished"`
}

// ServerStats adds up the last 30 days' reading.
func (s *Store) ServerStats(ctx context.Context) (ServerStats, error) {
	var out ServerStats
	from := s.now().AddDate(0, 0, -30)
	if err := s.DB.QueryRowContext(ctx, `SELECT COUNT(DISTINCT user_id), COALESCE(SUM(seconds), 0), COALESCE(SUM(pages), 0) FROM reading_sessions
		WHERE day >= ?`, from.Format(time.DateOnly)).Scan(&out.Readers, &out.Seconds, &out.Pages); err != nil {
		return out, err
	}
	err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM sync_items WHERE kind = 'reading' AND json_extract(payload, '$.deleted') IS NOT 1
		AND json_extract(payload, '$.finishedAt') >= ?`, from.UnixMilli()).Scan(&out.Finished)
	return out, err
}

// HistoryBook is a book and what a reader has noted of it (B11.8).
type HistoryBook struct {
	ID          string    `json:"id"`
	Title       string    `json:"title"`
	Authors     []string  `json:"authors"`
	ISBNs       []string  `json:"isbns,omitempty"`
	Publisher   string    `json:"publisher,omitempty"`
	Pages       int       `json:"pages,omitempty"`
	Year        *int64    `json:"year,omitempty"`
	AddedAt     int64     `json:"addedAt"` // Unix milliseconds
	Status      string    `json:"status,omitempty"`
	Rating      int       `json:"rating,omitempty"`
	Text        string    `json:"text,omitempty"`
	Collections []string  `json:"collections,omitempty"`
	Readings    []Reading `json:"readings,omitempty"`
}

var isbnRE = regexp.MustCompile(`(?i)^(?:urn:)?(?:isbn:?)?\s*((?:97[89])?\d{9}[\dx])$`)

// ReadingHistory lists the books a user has a state, a review or a reading of, or all they can see.
func (s *Store) ReadingHistory(ctx context.Context, userID int64, all bool) ([]HistoryBook, error) {
	out := []HistoryBook{}
	at := map[string]int{}
	rows, err := s.DB.QueryContext(ctx, `SELECT b.id, b.title, b.authors, b.identifiers, COALESCE(b.publisher, ''), COALESCE(b.page_count, 0), b.year, b.added_at, COALESCE(ub.status, '')
		FROM books b LEFT JOIN user_books ub ON ub.book_id = b.id AND ub.user_id = ?
		WHERE b.missing_since IS NULL AND `+listed(ctx, userID)+` AND (? OR ub.status IS NOT NULL OR EXISTS (SELECT 1 FROM sync_items i
			WHERE i.user_id = ? AND i.book_id = b.id AND i.kind IN ('review', 'reading') AND json_extract(i.payload, '$.deleted') IS NOT 1))
		ORDER BY b.sort_title, b.id`, userID, all, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		b := HistoryBook{Authors: []string{}}
		var authors, identifiers string
		if err := rows.Scan(&b.ID, &b.Title, &authors, &identifiers, &b.Publisher, &b.Pages, &b.Year, &b.AddedAt, &b.Status); err != nil {
			return nil, err
		}
		var names []Author
		var ids []string
		_ = json.Unmarshal([]byte(authors), &names)
		_ = json.Unmarshal([]byte(identifiers), &ids)
		for _, a := range names {
			b.Authors = append(b.Authors, a.Name)
		}
		for _, id := range ids {
			if m := isbnRE.FindStringSubmatch(strings.ReplaceAll(id, "-", "")); m != nil {
				b.ISBNs = append(b.ISBNs, strings.ToUpper(m[1]))
			}
		}
		b.AddedAt *= 1000
		at[b.ID] = len(out)
		out = append(out, b)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	items, err := s.syncItems(ctx, `SELECT seq, book_id, kind, item_id, updated_at, payload FROM sync_items
		WHERE user_id = ? AND kind IN ('review', 'reading', 'collection') AND json_extract(payload, '$.deleted') IS NOT 1 ORDER BY seq`, userID)
	if err != nil {
		return nil, err
	}
	for _, i := range items {
		n, ok := at[i.BookID]
		if !ok {
			continue
		}
		b := &out[n]
		switch i.Kind {
		case "review":
			var v struct {
				Rating int
				Text   string
			}
			err = json.Unmarshal(i.Value, &v)
			b.Rating, b.Text = v.Rating, v.Text
		case "reading":
			var v Reading
			err = json.Unmarshal(i.Value, &v)
			b.Readings = append(b.Readings, v)
		case "collection":
			b.Collections = append(b.Collections, i.ID)
		}
		if err != nil {
			return nil, err
		}
	}
	return out, nil
}
