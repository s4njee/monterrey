// Package store is the SQLite persistence layer (modernc.org/sqlite, CGO-free).
package store

import (
	"context"
	"crypto/rand"
	"database/sql"
	"embed"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"path"
	"sort"
	"strconv"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

//go:embed migrations/*.sql
var migrations embed.FS

// ErrNotFound is returned when a row does not exist.
var ErrNotFound = errors.New("not found")

type Store struct {
	DB  *sql.DB
	now func() time.Time
	// History names this run of the sync feed. Restoring a backup starts another, which
	// tells clients that the cursors they keep mean nothing here any more.
	History string
}

// BeforeUpdate is called with the database before it's changed from one schema to a newer
// one, and not for a new database. An error stops the update.
type BeforeUpdate func(ctx context.Context, db *sql.DB, from, to int) error

// Open opens (creating if needed) the database at file and applies migrations.
// Use ":memory:" in tests.
func Open(ctx context.Context, file string) (*Store, error) { return OpenWith(ctx, file, nil) }

// OpenWith is Open, with something to do before an update. After an error in the middle of
// one, the database can be at a schema between the two.
func OpenWith(ctx context.Context, file string, before BeforeUpdate) (*Store, error) {
	// _txlock=immediate: write transactions take the lock up front and wait on
	// busy_timeout. Deferred transactions that read then write fail at once with
	// SQLITE_BUSY_SNAPSHOT under concurrent writers (e.g. parallel scan workers).
	dsn := "file:" + file + "?_txlock=immediate&_pragma=foreign_keys(1)&_pragma=busy_timeout(10000)&_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)"
	if file == ":memory:" {
		// A private in-memory database per Store (unique name, so parallel tests don't share).
		dsn = "file:mem" + randomID() + "?mode=memory&cache=shared&_pragma=foreign_keys(1)"
	}
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	if file == ":memory:" {
		db.SetMaxOpenConns(1)
	}
	s := &Store{DB: db, now: time.Now}
	if err := s.migrate(ctx, before); err != nil {
		db.Close()
		return nil, err
	}
	if err := s.loadHistory(ctx); err != nil {
		db.Close()
		return nil, err
	}
	return s, nil
}

func (s *Store) Close() error { return s.DB.Close() }

// SetClock overrides the clock (tests).
func (s *Store) SetClock(now func() time.Time) { s.now = now }

func (s *Store) nowUnix() int64 { return s.now().Unix() }

type migration struct {
	version int
	name    string
}

func available() ([]migration, error) {
	entries, err := fs.ReadDir(migrations, "migrations")
	if err != nil {
		return nil, err
	}
	var out []migration
	for _, e := range entries {
		num, _, ok := strings.Cut(e.Name(), "_")
		v, err := strconv.Atoi(num)
		if !ok || err != nil {
			return nil, fmt.Errorf("bad migration name %q", e.Name())
		}
		out = append(out, migration{v, e.Name()})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].version < out[j].version })
	return out, nil
}

// ErrDowngrade means the database was written by a newer server version.
var ErrDowngrade = errors.New("database schema is newer than this server; refusing to downgrade")

func (s *Store) migrate(ctx context.Context, before BeforeUpdate) error {
	if _, err := s.DB.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL)`); err != nil {
		return err
	}
	var current int
	if err := s.DB.QueryRowContext(ctx, `SELECT COALESCE(MAX(version), 0) FROM schema_migrations`).Scan(&current); err != nil {
		return err
	}
	all, err := available() // never none: they're embedded
	if err != nil {
		return err
	}
	if current > all[len(all)-1].version {
		return fmt.Errorf("%w (database v%d, server knows v%d)", ErrDowngrade, current, all[len(all)-1].version)
	}
	if latest := all[len(all)-1].version; before != nil && current > 0 && current < latest {
		if err := before(ctx, s.DB, current, latest); err != nil {
			return err
		}
	}
	for _, m := range all {
		if m.version <= current {
			continue
		}
		body, err := migrations.ReadFile(path.Join("migrations", m.name))
		if err != nil {
			return err
		}
		apply := func(tx *sql.Tx) error {
			if _, err := tx.ExecContext(ctx, string(body)); err != nil {
				return fmt.Errorf("migration %s: %w", m.name, err)
			}
			if m.version == 25 {
				if err := fillAges(ctx, tx); err != nil {
					return err
				}
			}
			_, err := tx.ExecContext(ctx, `INSERT INTO schema_migrations (version, applied_at) VALUES (?, ?)`, m.version, s.nowUnix())
			return err
		}
		if strings.HasPrefix(string(body), foreignKeysOff) {
			err = s.withoutForeignKeys(ctx, m.name, apply)
		} else {
			err = s.tx(ctx, apply)
		}
		if err != nil {
			return err
		}
	}
	return nil
}

// foreignKeysOff starts a migration that rebuilds a table other tables refer to.
// It runs with foreign keys off, as SQLite's 12-step table change requires: with
// them on, dropping the old table would delete every row that refers to it.
const foreignKeysOff = "-- foreign_keys: off"

func (s *Store) withoutForeignKeys(ctx context.Context, name string, apply func(*sql.Tx) error) error {
	conn, err := s.DB.Conn(ctx) // the pragma is per connection
	if err != nil {
		return err
	}
	defer conn.Close()
	if _, err := conn.ExecContext(ctx, `PRAGMA foreign_keys = OFF`); err != nil {
		return err
	}
	defer conn.ExecContext(context.Background(), `PRAGMA foreign_keys = ON`) //nolint:errcheck
	tx, err := conn.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	if err := apply(tx); err != nil {
		_ = tx.Rollback()
		return err
	}
	rows, err := tx.QueryContext(ctx, `PRAGMA foreign_key_check`)
	if err != nil {
		_ = tx.Rollback()
		return err
	}
	broken := rows.Next()
	rows.Close()
	if broken {
		_ = tx.Rollback()
		return fmt.Errorf("migration %s: it would leave rows pointing at nothing", name)
	}
	return tx.Commit()
}

// LatestSchema is the newest schema version this server knows how to use.
func LatestSchema() int {
	all, err := available()
	if err != nil || len(all) == 0 {
		return 0
	}
	return all[len(all)-1].version
}

// SchemaVersion returns the applied migration version.
func (s *Store) SchemaVersion(ctx context.Context) (int, error) {
	var v int
	err := s.DB.QueryRowContext(ctx, `SELECT COALESCE(MAX(version), 0) FROM schema_migrations`).Scan(&v)
	return v, err
}

func (s *Store) tx(ctx context.Context, fn func(*sql.Tx) error) error {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	if err := fn(tx); err != nil {
		_ = tx.Rollback()
		return err
	}
	return tx.Commit()
}

// randomID returns 20 hex characters (80 random bits), used for book ids.
func randomID() string {
	b := make([]byte, 10)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}
