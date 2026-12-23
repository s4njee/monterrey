// Package kavita reads a copy of a Kavita server's database (backlog B11.7): who reads
// there, where they are, and what they keep. Kavita's own API only tells a reader about
// themselves, so a whole household can't be moved with it.
package kavita

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"slices"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

// ErrNotKavita means the file isn't a Kavita database.
var ErrNotKavita = errors.New("this isn't a Kavita database; send the kavita.db from its config folder")

// File is one book file as Kavita knows it.
type File struct {
	Path  string
	Pages int
	Bytes int64
}

// Chapter is what Kavita keeps places in: usually one file.
type Chapter struct {
	ID, Series, Library, Pages int
	Files                      []File
	Number                     string
}

type Series struct {
	Name     string
	Chapters []int // in reading order
}

// Progress is a reader's place in a chapter. Page counts from 0; one that equals the
// chapter's pages means it is finished. An EPUB's pages are its reading order's files.
type Progress struct {
	Chapter, Page  int
	Started, Moved int64 // Unix milliseconds
}

type Rating struct {
	ID     int // a chapter's or a series'
	Stars  int
	Review string
	At     int64
}

// Note is a bookmark, or a highlight when Text is set.
type Note struct {
	ID            string
	Chapter, Page int
	Text, Comment string
	At            int64
}

type Collection struct {
	Title  string
	Series []int
}

type List struct {
	ID             int
	Title, Summary string
	Shared         bool
	Created        int64
	Chapters       []int
}

type Reader struct {
	ID            int
	Name          string
	Admin         bool
	MaxAge        *int // the oldest readers their books may be for; nil is no limit
	Unrated       bool // with a limit, they still see books without a rating
	Libraries     []int
	Progress      []Progress
	Want          []int // series
	Ratings       []Rating
	SeriesRatings []Rating
	Notes         []Note
	Collections   []Collection
	Lists         []List
}

type Data struct {
	Readers   []*Reader
	Chapters  map[int]*Chapter
	Series    map[int]*Series
	Libraries map[int]string
}

// Read reads the database at file. It is opened read-only and nothing in it is run.
func Read(ctx context.Context, file string) (*Data, error) {
	f, err := os.Open(file)
	if err != nil {
		return nil, err
	}
	head := make([]byte, 16)
	_, err = io.ReadFull(f, head)
	f.Close()
	if err != nil || string(head) != "SQLite format 3\x00" {
		return nil, ErrNotKavita
	}
	dsn := url.URL{Scheme: "file", Opaque: (&url.URL{Path: file}).EscapedPath(),
		RawQuery: "mode=ro&immutable=1&_pragma=trusted_schema(0)&_pragma=query_only(1)"}
	db, err := sql.Open("sqlite", dsn.String())
	if err != nil {
		return nil, err
	}
	defer db.Close()
	r := reader{ctx: ctx, db: db, tables: map[string][]string{}}
	return r.read()
}

// reader reads tables that differ a little from one Kavita version to the next.
type reader struct {
	ctx    context.Context
	db     *sql.DB
	tables map[string][]string
	err    error
}

func (r *reader) columns(table string) []string {
	if cols, ok := r.tables[table]; ok {
		return cols
	}
	var cols []string
	rows, err := r.db.QueryContext(r.ctx, `SELECT name FROM pragma_table_info(?)`, table)
	if err != nil {
		r.err = errors.Join(r.err, err)
		return nil
	}
	defer rows.Close()
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err == nil {
			cols = append(cols, name)
		}
	}
	r.err = errors.Join(r.err, rows.Err())
	r.tables[table] = cols
	return cols
}

// row holds one row's values as text and numbers.
type row []any

func (v row) str(i int) string {
	switch x := v[i].(type) {
	case string:
		return x
	case []byte:
		return string(x)
	case nil:
		return ""
	default:
		return fmt.Sprint(x)
	}
}

func (v row) num(i int) float64 {
	switch x := v[i].(type) {
	case int64:
		return float64(x)
	case float64:
		return x
	case bool:
		if x {
			return 1
		}
	case string:
		var f float64
		_, _ = fmt.Sscan(x, &f)
		return f
	}
	return 0
}

func (v row) int(i int) int { return int(v.num(i)) }

// ms is a time in Unix milliseconds; 0 for .NET's empty date.
func (v row) ms(i int) int64 {
	t, ok := v[i].(time.Time)
	if !ok {
		s := v.str(i)
		for _, layout := range []string{"2006-01-02 15:04:05.9999999", time.RFC3339Nano, "2006-01-02T15:04:05.9999999"} {
			if at, err := time.Parse(layout, s); err == nil {
				t, ok = at, true
				break
			}
		}
	}
	if !ok || t.Year() < 1990 {
		return 0
	}
	return t.UnixMilli()
}

// each calls f with the wanted columns of every row, in rowid order. A column may name
// others to use instead, as in "CreatedUtc|Created"; one that isn't there is empty.
func (r *reader) each(table string, columns []string, f func(row)) {
	have := r.columns(table)
	if r.err != nil || len(have) == 0 {
		return
	}
	exprs := make([]string, len(columns))
	for i, names := range columns {
		exprs[i] = "NULL"
		for name := range strings.SplitSeq(names, "|") {
			if slices.Contains(have, name) {
				exprs[i] = `"` + name + `"`
				break
			}
		}
	}
	rows, err := r.db.QueryContext(r.ctx, `SELECT `+strings.Join(exprs, ", ")+` FROM "`+table+`" ORDER BY rowid`)
	if err != nil {
		r.err = err
		return
	}
	defer rows.Close()
	for rows.Next() {
		v := make(row, len(columns))
		to := make([]any, len(columns))
		for i := range v {
			to[i] = &v[i]
		}
		if err := rows.Scan(to...); err != nil {
			r.err = err
			return
		}
		f(v)
	}
	r.err = errors.Join(r.err, rows.Err())
}

func (r *reader) read() (*Data, error) {
	for table, need := range map[string]string{"AspNetUsers": "UserName", "MangaFile": "FilePath", "Chapter": "VolumeId", "Volume": "SeriesId", "Series": "LibraryId", "AppUserProgresses": "PagesRead"} {
		if !slices.Contains(r.columns(table), need) {
			return nil, ErrNotKavita
		}
	}
	d := &Data{Chapters: map[int]*Chapter{}, Series: map[int]*Series{}, Libraries: map[int]string{}}
	r.each("Library", []string{"Id", "Name"}, func(v row) { d.Libraries[v.int(0)] = v.str(1) })
	library := map[int]int{}
	r.each("Series", []string{"Id", "Name", "LibraryId"}, func(v row) {
		d.Series[v.int(0)], library[v.int(0)] = &Series{Name: v.str(1)}, v.int(2)
	})
	type place struct {
		series int
		number float64
	}
	volumes := map[int]place{}
	r.each("Volume", []string{"Id", "SeriesId", "MinNumber|Number"}, func(v row) { volumes[v.int(0)] = place{v.int(1), v.num(2)} })
	order := map[int][2]float64{}
	r.each("Chapter", []string{"Id", "VolumeId", "SortOrder|MinNumber|Number", "Pages", "Range|Number"}, func(v row) {
		in := volumes[v.int(1)]
		s := d.Series[in.series]
		if s == nil {
			return
		}
		id := v.int(0)
		d.Chapters[id] = &Chapter{ID: id, Series: in.series, Library: library[in.series], Pages: v.int(3), Number: v.str(4)}
		order[id] = [2]float64{in.number, v.num(2)}
		s.Chapters = append(s.Chapters, id)
	})
	for _, s := range d.Series {
		slices.SortStableFunc(s.Chapters, func(a, b int) int {
			x, y := order[a], order[b]
			return slices.Compare(x[:], y[:])
		})
	}
	r.each("MangaFile", []string{"ChapterId", "FilePath", "Pages", "Bytes"}, func(v row) {
		if c := d.Chapters[v.int(0)]; c != nil {
			c.Files = append(c.Files, File{Path: v.str(1), Pages: v.int(2), Bytes: int64(v.num(3))})
		}
	})

	readers := map[int]*Reader{}
	// of finds a row's reader; rows of readers who are gone are passed over.
	of := func(v row, i int) *Reader {
		if u := readers[v.int(i)]; u != nil {
			return u
		}
		return &Reader{}
	}
	r.each("AspNetUsers", []string{"Id", "UserName", "AgeRestriction", "AgeRestrictionIncludeUnknowns"}, func(v row) {
		u := &Reader{ID: v.int(0), Name: v.str(1)}
		if v[2] != nil && v.int(2) >= 0 { // NotApplicable, -1, is no limit
			age := ageOf[min(v.int(2), len(ageOf)-1)]
			u.MaxAge, u.Unrated = &age, v[3] != nil && v.int(3) != 0
		}
		readers[u.ID] = u
		d.Readers = append(d.Readers, u)
	})
	admins := map[int]bool{}
	r.each("AspNetRoles", []string{"Id", "Name"}, func(v row) { admins[v.int(0)] = strings.EqualFold(v.str(1), "admin") })
	r.each("AspNetUserRoles", []string{"UserId", "RoleId"}, func(v row) {
		if admins[v.int(1)] {
			of(v, 0).Admin = true
		}
	})
	r.each("AppUserLibrary", []string{"AppUsersId", "LibrariesId"}, func(v row) { u := of(v, 0); u.Libraries = append(u.Libraries, v.int(1)) })
	r.each("AppUserProgresses", []string{"AppUserId", "ChapterId", "PagesRead", "CreatedUtc|Created", "LastModifiedUtc|LastModified"}, func(v row) {
		if u := of(v, 0); v.int(2) > 0 {
			u.Progress = append(u.Progress, Progress{Chapter: v.int(1), Page: v.int(2), Started: v.ms(3), Moved: v.ms(4)})
		}
	})
	r.each("AppUserWantToRead", []string{"AppUserId", "SeriesId"}, func(v row) { u := of(v, 0); u.Want = append(u.Want, v.int(1)) })
	rating := func(v row) Rating {
		stars := 0
		if v[3] == nil || v.int(3) != 0 { // HasBeenRated; older versions don't say
			if f := v.num(2); f > 0 {
				stars = min(5, max(1, int(f+0.5)))
			}
		}
		return Rating{ID: v.int(1), Stars: stars, Review: strings.TrimSpace(v.str(4)), At: v.ms(5)}
	}
	r.each("AppUserChapterRating", []string{"AppUserId", "ChapterId", "Rating", "HasBeenRated", "Review", "LastModifiedUtc"}, func(v row) {
		if x := rating(v); x.Stars > 0 || x.Review != "" {
			u := of(v, 0)
			u.Ratings = append(u.Ratings, x)
		}
	})
	r.each("AppUserRating", []string{"AppUserId", "SeriesId", "Rating", "HasBeenRated", "Review", "LastModifiedUtc"}, func(v row) {
		if x := rating(v); x.Stars > 0 || x.Review != "" {
			u := of(v, 0)
			u.SeriesRatings = append(u.SeriesRatings, x)
		}
	})
	r.each("AppUserBookmark", []string{"AppUserId", "Id", "ChapterId", "Page", "CreatedUtc|Created"}, func(v row) {
		u := of(v, 0)
		u.Notes = append(u.Notes, Note{ID: "b" + v.str(1), Chapter: v.int(2), Page: v.int(3), At: v.ms(4)})
	})
	r.each("AppUserTableOfContent", []string{"AppUserId", "Id", "ChapterId", "PageNumber", "Title", "CreatedUtc|Created"}, func(v row) {
		u := of(v, 0)
		u.Notes = append(u.Notes, Note{ID: "t" + v.str(1), Chapter: v.int(2), Page: v.int(3), Comment: v.str(4), At: v.ms(5)})
	})
	r.each("AppUserAnnotation", []string{"AppUserId", "Id", "ChapterId", "PageNumber", "SelectedText", "CommentPlainText", "LastModifiedUtc"}, func(v row) {
		u := of(v, 0)
		if text := strings.Join(strings.Fields(v.str(4)), " "); text != "" {
			u.Notes = append(u.Notes, Note{ID: "a" + v.str(1), Chapter: v.int(2), Page: v.int(3), Text: text, Comment: strings.TrimSpace(v.str(5)), At: v.ms(6)})
		}
	})
	members := map[int][]int{}
	r.each("AppUserCollectionSeries", []string{"CollectionsId", "ItemsId"}, func(v row) { members[v.int(0)] = append(members[v.int(0)], v.int(1)) })
	r.each("AppUserCollection", []string{"AppUserId", "Id", "Title"}, func(v row) {
		u := of(v, 0)
		u.Collections = append(u.Collections, Collection{Title: v.str(2), Series: members[v.int(1)]})
	})
	type item struct{ order, chapter int }
	items := map[int][]item{}
	r.each("ReadingListItem", []string{"ReadingListId", "Order", "ChapterId"}, func(v row) {
		items[v.int(0)] = append(items[v.int(0)], item{v.int(1), v.int(2)})
	})
	r.each("ReadingList", []string{"AppUserId", "Id", "Title", "Summary", "Promoted", "CreatedUtc|Created"}, func(v row) {
		l := List{ID: v.int(1), Title: v.str(2), Summary: v.str(3), Shared: v.int(4) != 0, Created: v.ms(5)}
		in := items[l.ID]
		slices.SortStableFunc(in, func(a, b item) int { return a.order - b.order })
		for _, i := range in {
			l.Chapters = append(l.Chapters, i.chapter)
		}
		u := of(v, 0)
		u.Lists = append(u.Lists, l)
	})
	if r.err != nil {
		return nil, fmt.Errorf("%w (%v)", ErrNotKavita, r.err)
	}
	return d, nil
}

// ageOf turns Kavita's AgeRating into the age it goes up to: Unknown, Rating Pending, Early
// Childhood, Everyone, G, Everyone 10+, PG, Kids to Adults, Teen, MA15+, Mature 17+, M, R18+,
// Adults Only 18+ and X18+. A limit takes in every rating before it.
var ageOf = [...]int{0, 0, 0, 0, 0, 10, 10, 10, 13, 15, 17, 17, 18, 18, 18}
