package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"path/filepath"
	"time"

	"monterrey/server/internal/backup"
	"monterrey/server/internal/httpapi"
	"monterrey/server/internal/release"
	"monterrey/server/internal/store"
)

// versionSetting is the server that last opened the database, so a failed update can say
// which one to go back to.
const versionSetting = "server.version"

// openDatabase opens the data folder's database. When this server has to change it first,
// it's copied to the backups before, and put back as it was if the change fails (B1.8).
func openDatabase(ctx context.Context, dataDir string, log *slog.Logger) (*store.Store, error) {
	dbPath, dir := filepath.Join(dataDir, "monterrey.db"), filepath.Join(dataDir, "backups")
	copied, before := "", "the version you had before"
	st, err := store.OpenWith(ctx, dbPath, func(ctx context.Context, db *sql.DB, from, to int) error {
		var v string
		// Databases from before there were settings, or before this one, don't say.
		if db.QueryRowContext(ctx, `SELECT value FROM server_settings WHERE key = ?`, versionSetting).Scan(&v) == nil && v != "" {
			before = "version " + v
		}
		file, err := backup.ForUpdate(ctx, db, dir, from, time.Now())
		if err != nil {
			return fmt.Errorf("it needs an update, and couldn't be backed up to %s first: %w. Nothing was changed. "+
				"Free some space or make the folder writable, then start again, or go back to %s", dir, err, before)
		}
		copied = file
		log.Info("database backed up before updating it", "file", file, "from", from, "to", to)
		return nil
	})
	switch {
	case err == nil:
		if copied != "" {
			log.Info("database updated; to go back, stop the server, restore the backup and start the older server",
				"backup", copied, "older", before)
		}
		version := httpapi.Version
		if _, ok := release.Parse(version); !ok {
			version = "" // a build of someone's own, which its name doesn't identify
		}
		if err := st.SetSettings(ctx, map[string]string{versionSetting: version}); err != nil {
			st.Close()
			return nil, err
		}
		return st, nil
	case copied != "":
		if uerr := backup.Undo(copied, dbPath); uerr != nil {
			return nil, fmt.Errorf("the update failed: %w. The database couldn't be put back as it was (%w): "+
				"start %s after restoring %s", err, uerr, before, copied)
		}
		return nil, fmt.Errorf("the update failed: %w. The database is as it was: start %s to go on using it. "+
			"A copy is in %s", err, before, copied)
	case errors.Is(err, store.ErrDowngrade):
		if file := backup.UsableBy(dir, store.LatestSchema()); file != "" {
			return nil, fmt.Errorf("%w. Start the newer server again, or go back to how it was before the update with: "+
				"monterrey restore %s", err, file)
		}
		return nil, fmt.Errorf("%w. Start the newer server again, or restore a backup from before the update", err)
	}
	return nil, err
}
