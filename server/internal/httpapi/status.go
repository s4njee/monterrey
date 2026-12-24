package httpapi

import (
	"fmt"
	"net/http"
	"time"

	"monterrey/server/internal/backup"
	"monterrey/server/internal/datadir"
	"monterrey/server/internal/store"
	"monterrey/server/internal/tasks"
)

// lowOnSpace reports whether writing need more bytes under path would leave less than
// MinFree on its disk, with the bytes free now. When free space can't be read, it
// never blocks.
func (a *api) lowOnSpace(path string, need int64) (free uint64, low bool) {
	if a.MinFree <= 0 {
		return 0, false
	}
	free, _, err := datadir.Space(path)
	if err != nil {
		return 0, false
	}
	return free, int64(free) < a.MinFree+need
}

// humanBytes writes a size the way the admin page does: 1.2 GB, 850 MB.
func humanBytes(n int64) string {
	switch {
	case n >= 1e12:
		return fmt.Sprintf("%.1f TB", float64(n)/1e12)
	case n >= 1e9:
		return fmt.Sprintf("%.1f GB", float64(n)/1e9)
	case n >= 1e6:
		return fmt.Sprintf("%.0f MB", float64(n)/1e6)
	case n >= 1e3:
		return fmt.Sprintf("%.0f KB", float64(n)/1e3)
	}
	return fmt.Sprintf("%d bytes", n)
}

type diskStatus struct {
	Name  string `json:"name"` // "Data" or "Uploads"
	Path  string `json:"path"`
	Free  uint64 `json:"free"`
	Total uint64 `json:"total"`
	Low   bool   `json:"low"`
}

type serverStatus struct {
	Version      string       `json:"version"`
	Commit       string       `json:"commit"`
	StartedAt    int64        `json:"startedAt"`
	Schema       int          `json:"schema"`
	DatabaseSize int64        `json:"databaseSize"`
	MinFree      int64        `json:"minFree"`
	Disks        []diskStatus `json:"disks"`
	PageCache    struct {
		Size  int64 `json:"size"`
		Limit int64 `json:"limit"`
	} `json:"pageCache"`
	Backups *backup.Status `json:"backups"` // null when the server has no backup scheduler
	// Copies are how copying backups off the machine goes; null when it isn't set up.
	Copies   *copyStatus   `json:"copies"`
	Update   *updateStatus `json:"update"` // null when the server never checks
	Totals   store.Totals  `json:"totals"`
	Warnings []string      `json:"warnings"`
}

type copyStatus struct {
	Last  int64  `json:"last,omitempty"` // Unix seconds, when the last one started
	Error string `json:"error,omitempty"`
}

// adminStatus is the admin page's Server section: version, disk, cache and backups.
func (a *api) adminStatus(w http.ResponseWriter, r *http.Request) {
	out := serverStatus{Version: Version, Commit: Commit, StartedAt: a.StartedAt.Unix(), MinFree: a.MinFree, Warnings: []string{}}
	var err error
	if out.Schema, err = a.Store.SchemaVersion(r.Context()); err != nil {
		a.internal(w, r, err)
		return
	}
	if out.Totals, err = a.Store.Totals(r.Context()); err != nil {
		a.internal(w, r, err)
		return
	}
	out.DatabaseSize = a.databaseSize()

	paths := []diskStatus{{Name: "Data", Path: a.DataDir}}
	if a.Scanner != nil {
		if root, ok := a.Scanner.UploadRoot(); ok {
			paths = append(paths, diskStatus{Name: "Uploads", Path: root.Path})
		}
	}
	for _, d := range paths {
		free, total, err := datadir.Space(d.Path)
		if err != nil {
			continue
		}
		// Uploads on the same disk as the data folder would repeat the same numbers.
		if len(out.Disks) > 0 && out.Disks[0].Free == free && out.Disks[0].Total == total {
			continue
		}
		d.Free, d.Total = free, total
		d.Low = a.MinFree > 0 && int64(free) < a.MinFree
		out.Disks = append(out.Disks, d)
		if d.Low {
			out.Warnings = append(out.Warnings, fmt.Sprintf(
				"Only %s is free on the disk for %s. Uploads are paused and comic pages aren't cached until more than %s is free.",
				humanBytes(int64(free)), d.Path, humanBytes(a.MinFree)))
		}
	}

	out.PageCache.Limit = a.PageCache.Limit
	out.PageCache.Size, _ = a.PageCache.Size()

	if a.Backups != nil {
		st := a.Backups.Status()
		out.Backups = &st
		switch {
		case st.LastError != "":
			out.Warnings = append(out.Warnings, "The last backup failed: "+st.LastError)
		case st.Stale && st.Last == nil:
			out.Warnings = append(out.Warnings, "There is no backup of the database yet.")
		case st.Stale:
			age := time.Since(time.Unix(st.Last.CreatedAt, 0))
			out.Warnings = append(out.Warnings, fmt.Sprintf("The newest backup is %d days old.", int(age.Hours()/24)))
		}
	}
	if a.Backups != nil && len(a.Backups.Command) > 0 {
		runs, err := a.Tasks.Last(r.Context())
		if err != nil {
			a.internal(w, r, err)
			return
		}
		last := runs[tasks.Copy]
		out.Copies = &copyStatus{Last: last.StartedAt, Error: last.Error}
		if last.Error != "" {
			out.Warnings = append(out.Warnings, "The last backup wasn't copied off this machine: "+last.Error)
		}
	}
	if out.Update, err = a.updateStatus(r.Context()); err != nil {
		a.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, out)
}

// adminBackup makes a backup now ("Back up now").
func (a *api) adminBackup(w http.ResponseWriter, r *http.Request) {
	if a.Backups == nil {
		writeError(w, http.StatusNotFound, "backups aren't set up on this server")
		return
	}
	info, err := a.Backups.Now(r.Context())
	if err != nil {
		a.log.Error("backup failed", "err", err)
		writeError(w, http.StatusInternalServerError, "the backup failed: "+err.Error())
		return
	}
	writeJSON(w, http.StatusCreated, info)
}
