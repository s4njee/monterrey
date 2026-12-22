package dictionary

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	_ "modernc.org/sqlite" // the installed files' format
)

// Info describes an installed dictionary.
type Info struct {
	ID string `json:"id"`
	// Name is the one the dictionary gives itself.
	Name    string `json:"name"`
	Entries int    `json:"entries"`
	// Size is what the app downloads to keep it.
	Size      int64 `json:"size"`
	CreatedAt int64 `json:"createdAt"`
}

// Entry is one word's text in a dictionary.
type Entry struct {
	Word string `json:"word"`
	Text string `json:"text"`
}

// Result is what one dictionary says about a word.
type Result struct {
	Dictionary string  `json:"dictionary"`
	Entries    []Entry `json:"entries"`
}

// ErrInstalled is returned when the same file was added before.
var ErrInstalled = errors.New("this dictionary was added already")

// maxEntries is how many of a word's entries a look-up returns from each
// dictionary.
const maxEntries = 8

var idPattern = regexp.MustCompile(`^[0-9a-f]{16}$`)

// Library is the folder of installed dictionaries: <id>.sqlite holds one and
// <id>.json describes it. They're files rather than rows in the server's
// database, which backups copy whole.
type Library struct {
	dir string

	mu   sync.Mutex
	open map[string]*sql.DB
}

func NewLibrary(dir string) *Library {
	return &Library{dir: dir, open: map[string]*sql.DB{}}
}

func (l *Library) path(id, ext string) string { return filepath.Join(l.dir, id+ext) }

// List is the installed dictionaries, by name.
func (l *Library) List() ([]Info, error) {
	entries, err := os.ReadDir(l.dir)
	if errors.Is(err, os.ErrNotExist) {
		return []Info{}, nil
	} else if err != nil {
		return nil, err
	}
	list := []Info{}
	for _, entry := range entries {
		id, isInfo := strings.CutSuffix(entry.Name(), ".json")
		if !isInfo || !idPattern.MatchString(id) {
			continue
		}
		var info Info
		data, err := os.ReadFile(l.path(id, ".json"))
		if err != nil || json.Unmarshal(data, &info) != nil || info.ID != id {
			continue
		}
		if _, err := os.Stat(l.path(id, ".sqlite")); err == nil {
			list = append(list, info)
		}
	}
	slices.SortFunc(list, func(a, b Info) int {
		if c := strings.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name)); c != 0 {
			return c
		}
		return strings.Compare(a.ID, b.ID)
	})
	return list, nil
}

// File is an installed dictionary's file, or os.ErrNotExist.
func (l *Library) File(id string) (string, error) {
	if !idPattern.MatchString(id) {
		return "", os.ErrNotExist
	}
	file := l.path(id, ".sqlite")
	_, err := os.Stat(file)
	return file, err
}

// Add installs the StarDict archive read from r. fallback names a dictionary
// that doesn't name itself.
func (l *Library) Add(ctx context.Context, r io.Reader, fallback string) (Info, error) {
	if err := os.MkdirAll(l.dir, 0o755); err != nil {
		return Info{}, err
	}
	work, err := os.MkdirTemp(l.dir, ".adding-")
	if err != nil {
		return Info{}, err
	}
	defer os.RemoveAll(work)
	archive := filepath.Join(work, "archive")
	f, err := os.Create(archive)
	if err != nil {
		return Info{}, err
	}
	hash := sha256.New()
	_, err = io.Copy(io.MultiWriter(f, hash), r)
	if closed := f.Close(); err == nil {
		err = closed
	}
	if err != nil {
		return Info{}, err
	}
	info := Info{ID: hex.EncodeToString(hash.Sum(nil)[:8]), CreatedAt: time.Now().Unix()}
	if _, err := l.File(info.ID); err == nil {
		return Info{}, ErrInstalled
	}
	src, err := unpack(archive, work)
	if err != nil {
		return Info{}, err
	}
	meta, err := readInfo(src.ifo)
	if err != nil {
		return Info{}, err
	}
	if info.Name = infoName(meta); info.Name == "" {
		info.Name = infoName(map[string]string{"bookname": fallback})
	}
	if info.Name == "" {
		info.Name = "Dictionary"
	}
	built := filepath.Join(work, "built.sqlite")
	if info.Entries, err = build(ctx, src, meta, built); err != nil {
		return Info{}, err
	}
	if info.Entries == 0 {
		return Info{}, ErrFormat
	}
	stat, err := os.Stat(built)
	if err != nil {
		return Info{}, err
	}
	info.Size = stat.Size()
	data, err := json.Marshal(info)
	if err != nil {
		return Info{}, err
	}
	described := filepath.Join(work, "info.json")
	if err := os.WriteFile(described, data, 0o644); err != nil {
		return Info{}, err
	}
	// The description goes last: without it the dictionary isn't listed.
	if err := os.Rename(built, l.path(info.ID, ".sqlite")); err != nil {
		return Info{}, err
	}
	return info, os.Rename(described, l.path(info.ID, ".json"))
}

// build writes the installed form of a dictionary: entries, and the keys that
// find them. The app and the desktop read the same tables.
func build(ctx context.Context, src source, meta map[string]string, file string) (int, error) {
	db, err := sql.Open("sqlite", "file:"+(&url.URL{Path: file}).EscapedPath()+"?_pragma=journal_mode(OFF)&_pragma=synchronous(OFF)")
	if err != nil {
		return 0, err
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	if _, err := db.ExecContext(ctx, `
		CREATE TABLE entries (id INTEGER PRIMARY KEY, word TEXT NOT NULL, body TEXT NOT NULL);
		CREATE TABLE keys (key TEXT NOT NULL, entry INTEGER NOT NULL, PRIMARY KEY (key, entry)) WITHOUT ROWID;
		PRAGMA user_version = 1`); err != nil {
		return 0, err
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return 0, err
	}
	defer tx.Rollback()
	entry, err := tx.PrepareContext(ctx, `INSERT INTO entries (id, word, body) VALUES (?, ?, ?)`)
	if err != nil {
		return 0, err
	}
	key, err := tx.PrepareContext(ctx, `INSERT OR IGNORE INTO keys (key, entry) SELECT ?1, ?2 WHERE EXISTS (SELECT 1 FROM entries WHERE id = ?2)`)
	if err != nil {
		return 0, err
	}
	at, count := 0, 0
	err = src.eachEntry(meta, func(word, body string) error {
		id := at
		at++ // every word counts: other spellings refer to it by number
		if word == "" || body == "" {
			return nil
		}
		count++
		if _, err := entry.ExecContext(ctx, id, word, body); err != nil {
			return err
		}
		_, err := key.ExecContext(ctx, Key(word), id)
		return err
	}, func(word string, of int) error {
		if word == "" {
			return nil
		}
		_, err := key.ExecContext(ctx, Key(word), of)
		return err
	})
	if err != nil {
		return 0, err
	}
	return count, tx.Commit()
}

// Remove deletes a dictionary; it reports whether there was one.
func (l *Library) Remove(id string) (bool, error) {
	if !idPattern.MatchString(id) {
		return false, nil
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if db := l.open[id]; db != nil {
		_ = db.Close()
		delete(l.open, id)
	}
	err := os.Remove(l.path(id, ".json"))
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	} else if err != nil {
		return false, err
	}
	if err := os.Remove(l.path(id, ".sqlite")); err != nil && !errors.Is(err, os.ErrNotExist) {
		return true, err
	}
	return true, nil
}

// Close closes the dictionaries' files.
func (l *Library) Close() {
	l.mu.Lock()
	defer l.mu.Unlock()
	for id, db := range l.open {
		_ = db.Close()
		delete(l.open, id)
	}
}

func (l *Library) database(id string) (*sql.DB, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if db := l.open[id]; db != nil {
		return db, nil
	}
	db, err := sql.Open("sqlite", "file:"+(&url.URL{Path: l.path(id, ".sqlite")}).EscapedPath()+"?mode=ro&immutable=1")
	if err != nil {
		return nil, err
	}
	l.open[id] = db
	return db, nil
}

// Lookup is what each installed dictionary says about term, by the
// dictionary's name; those without it are left out.
func (l *Library) Lookup(ctx context.Context, term string) ([]Result, error) {
	list, err := l.List()
	if err != nil {
		return nil, err
	}
	forms := Forms(term)
	results := []Result{}
	for _, info := range list {
		db, err := l.database(info.ID)
		if err != nil {
			return nil, err
		}
		for _, form := range forms {
			entries, err := lookup(ctx, db, form)
			if err != nil {
				if _, gone := l.File(info.ID); gone != nil {
					break // removed meanwhile
				}
				return nil, err
			}
			if len(entries) > 0 {
				results = append(results, Result{Dictionary: info.Name, Entries: entries})
				break
			}
		}
	}
	return results, nil
}

func lookup(ctx context.Context, db *sql.DB, key string) ([]Entry, error) {
	rows, err := db.QueryContext(ctx, `SELECT e.word, e.body FROM keys k JOIN entries e ON e.id = k.entry
		WHERE k.key = ? ORDER BY k.entry LIMIT ?`, key, maxEntries)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var entries []Entry
	for rows.Next() {
		var e Entry
		if err := rows.Scan(&e.Word, &e.Text); err != nil {
			return nil, err
		}
		entries = append(entries, e)
	}
	return entries, rows.Err()
}
