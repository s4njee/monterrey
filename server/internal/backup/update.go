package backup

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

// Copies made before a newer server changes the database (backlog B1.8). They are named
// apart from the nightly ones, so those don't push them out:
// before-update-20261224-030000-v33.db was schema 33.
const (
	updatePrefix = "before-update-"
	keepUpdates  = 3
)

// ForUpdate copies db, which has the schema given, into dir, and returns the copy's path.
// It keeps the last few such copies.
func ForUpdate(ctx context.Context, db *sql.DB, dir string, schema int, now time.Time) (string, error) {
	name := fmt.Sprintf("%s%s-v%d%s", updatePrefix, now.UTC().Format(stamp), schema, suffix)
	if _, err := os.Stat(filepath.Join(dir, name)); err == nil {
		return filepath.Join(dir, name), nil // this second's attempt failed, and changed nothing
	}
	if _, err := write(ctx, db, dir, name); err != nil {
		return "", err
	}
	all, err := updateCopies(dir)
	if err != nil {
		return "", err
	}
	for _, old := range all[min(len(all), keepUpdates):] {
		if err := os.Remove(filepath.Join(dir, old.name)); err != nil {
			return "", fmt.Errorf("removing old backups: %w", err)
		}
	}
	return filepath.Join(dir, name), nil
}

type updateCopy struct {
	name   string
	schema int
}

// updateCopies lists the copies in dir, newest first.
func updateCopies(dir string) ([]updateCopy, error) {
	entries, err := os.ReadDir(dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var out []updateCopy
	for _, e := range entries {
		rest, ok := strings.CutPrefix(e.Name(), updatePrefix)
		if !ok || !e.Type().IsRegular() {
			continue
		}
		made, version, ok := strings.Cut(strings.TrimSuffix(rest, suffix), "-v")
		schema, err := strconv.Atoi(version)
		if _, terr := time.Parse(stamp, made); !ok || err != nil || terr != nil || !strings.HasSuffix(rest, suffix) {
			continue
		}
		out = append(out, updateCopy{e.Name(), schema})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].name > out[j].name })
	return out, nil
}

// UsableBy returns the newest copy made before an update that a server knowing schemas up
// to maxSchema can use, or "".
func UsableBy(dir string, maxSchema int) string {
	all, _ := updateCopies(dir)
	for _, c := range all {
		if c.schema <= maxSchema {
			return filepath.Join(dir, c.name)
		}
	}
	return ""
}

// Undo puts the copy ForUpdate made back after a failed update. Unlike Restore it doesn't
// start another sync history: nothing has read the database since the copy was made. The
// database must be closed.
func Undo(file, dbPath string) error {
	tmp := dbPath + ".restore.tmp"
	if err := copyFile(file, tmp); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	for _, ext := range []string{"-wal", "-shm"} { // the half-updated database's, not the copy's
		if err := os.Remove(dbPath + ext); err != nil && !errors.Is(err, os.ErrNotExist) {
			_ = os.Remove(tmp)
			return err
		}
	}
	return os.Rename(tmp, dbPath)
}
