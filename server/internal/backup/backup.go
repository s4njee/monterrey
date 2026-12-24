// Package backup copies the SQLite database to dated files, keeps the newest few, and
// restores one of them (backlogv2 V1.1).
//
// A backup is a VACUUM INTO copy: a complete, consistent database file made while the
// server keeps running, with no WAL file beside it.
package backup

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	_ "modernc.org/sqlite"

	"monterrey/server/internal/store"
)

const (
	prefix = "monterrey-"
	suffix = ".db"
	// stamp is the time in a backup's file name (UTC), so names sort by age.
	stamp = "20060102-150405"
)

// Info describes one backup file.
type Info struct {
	Name      string `json:"name"`
	Size      int64  `json:"size"`
	CreatedAt int64  `json:"createdAt"` // Unix seconds
}

// fileTime reads the time from a backup's name, or false for other files.
func fileTime(name string) (time.Time, bool) {
	if !strings.HasPrefix(name, prefix) || !strings.HasSuffix(name, suffix) {
		return time.Time{}, false
	}
	t, err := time.Parse(stamp, strings.TrimSuffix(strings.TrimPrefix(name, prefix), suffix))
	return t, err == nil
}

// List returns the backups in dir, newest first. A missing dir has none.
func List(dir string) ([]Info, error) {
	entries, err := os.ReadDir(dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var out []Info
	for _, e := range entries {
		t, ok := fileTime(e.Name())
		if !ok || !e.Type().IsRegular() {
			continue
		}
		fi, err := e.Info()
		if err != nil {
			continue
		}
		out = append(out, Info{Name: e.Name(), Size: fi.Size(), CreatedAt: t.Unix()})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name > out[j].Name })
	return out, nil
}

// Create writes a backup of db into dir, then deletes all but the newest keep backups.
func Create(ctx context.Context, db *sql.DB, dir string, keep int, now time.Time) (Info, error) {
	t := now.UTC().Truncate(time.Second)
	name := prefix + t.Format(stamp) + suffix
	size, err := write(ctx, db, dir, name)
	if err != nil {
		return Info{}, err
	}
	if err := prune(dir, keep); err != nil {
		return Info{}, fmt.Errorf("removing old backups: %w", err)
	}
	return Info{Name: name, Size: size, CreatedAt: t.Unix()}, nil
}

// write copies db to a new file in dir, which appears once it's complete.
func write(ctx context.Context, db *sql.DB, dir, name string) (size int64, err error) {
	if err := os.MkdirAll(dir, 0o750); err != nil {
		return 0, err
	}
	final := filepath.Join(dir, name)
	if _, err := os.Stat(final); err == nil {
		return 0, fmt.Errorf("backup %s already exists; try again in a second", name)
	}
	tmp := filepath.Join(dir, "."+name+".tmp") // not listed until it's complete
	_ = os.Remove(tmp)                         // VACUUM INTO refuses to overwrite
	if _, err := db.ExecContext(ctx, `VACUUM INTO ?`, tmp); err != nil {
		_ = os.Remove(tmp)
		return 0, fmt.Errorf("copying the database: %w", err)
	}
	if err := syncFile(tmp); err != nil {
		_ = os.Remove(tmp)
		return 0, err
	}
	if err := os.Rename(tmp, final); err != nil {
		_ = os.Remove(tmp)
		return 0, err
	}
	fi, err := os.Stat(final)
	if err != nil {
		return 0, err
	}
	return fi.Size(), nil
}

func prune(dir string, keep int) error {
	all, err := List(dir)
	if err != nil || keep <= 0 || len(all) <= keep {
		return err
	}
	for _, old := range all[keep:] {
		if err := os.Remove(filepath.Join(dir, old.Name)); err != nil {
			return err
		}
	}
	return nil
}

// Check opens file read-only and makes sure it is an intact Monterrey database that
// this server can use (not from a newer version). It returns the schema version.
func Check(ctx context.Context, file string, maxSchema int) (int, error) {
	if _, err := os.Stat(file); err != nil {
		return 0, err
	}
	db, err := sql.Open("sqlite", "file:"+file+"?mode=ro")
	if err != nil {
		return 0, err
	}
	defer db.Close()
	var result string
	if err := db.QueryRowContext(ctx, `PRAGMA integrity_check`).Scan(&result); err != nil {
		return 0, fmt.Errorf("%s is not a readable SQLite database: %w", file, err)
	}
	if result != "ok" {
		return 0, fmt.Errorf("%s is damaged: %s", file, result)
	}
	var version int
	if err := db.QueryRowContext(ctx, `SELECT COALESCE(MAX(version), 0) FROM schema_migrations`).Scan(&version); err != nil {
		return 0, fmt.Errorf("%s is not a Monterrey database: %w", file, err)
	}
	if version > maxSchema {
		return 0, fmt.Errorf("%s comes from a newer Monterrey (schema v%d; this server knows v%d)", file, version, maxSchema)
	}
	return version, nil
}

// Restore replaces the database at dbPath with a copy of file. The current database
// (with its WAL, if any) is kept beside it as dbPath.before-restore-<time>, which is
// returned ("" when there was none). The server must not be running: hold the data
// folder's lock (datadir.Lock) around this.
func Restore(ctx context.Context, file, dbPath string, maxSchema int, now time.Time) (kept string, err error) {
	if _, err := Check(ctx, file, maxSchema); err != nil {
		return "", err
	}
	tmp := dbPath + ".restore.tmp"
	if err := copyFile(file, tmp); err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	if err := newHistory(ctx, tmp); err != nil {
		_ = os.Remove(tmp)
		return "", fmt.Errorf("preparing the backup: %w", err)
	}
	if _, err := os.Stat(dbPath); err == nil {
		kept = dbPath + ".before-restore-" + now.UTC().Format(stamp)
		for _, ext := range []string{"", "-wal", "-shm"} {
			if err := os.Rename(dbPath+ext, kept+ext); err != nil && !errors.Is(err, os.ErrNotExist) {
				_ = os.Remove(tmp)
				return "", fmt.Errorf("keeping the current database: %w", err)
			}
		}
	}
	if err := os.Rename(tmp, dbPath); err != nil {
		return kept, err
	}
	return kept, nil
}

// newHistory makes the server start another run of the sync feed when it opens file, so
// that phones and tablets read everything again instead of only what's after the last
// change they saw. A backup from before there were settings has nothing to remove.
func newHistory(ctx context.Context, file string) error {
	db, err := sql.Open("sqlite", "file:"+file+"?_pragma=journal_mode(DELETE)")
	if err != nil {
		return err
	}
	defer db.Close()
	var has bool
	if err := db.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'server_settings')`).Scan(&has); err != nil || !has {
		return err
	}
	if _, err := db.ExecContext(ctx, `DELETE FROM server_settings WHERE key = ?`, store.HistoryKey); err != nil {
		return err
	}
	return db.Close()
}

func copyFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o640)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	if err := out.Sync(); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

func syncFile(name string) error {
	f, err := os.OpenFile(name, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	defer f.Close()
	return f.Sync()
}
