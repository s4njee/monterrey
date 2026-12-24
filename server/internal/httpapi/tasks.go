package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"monterrey/server/internal/datadir"
	"monterrey/server/internal/release"
	"monterrey/server/internal/tasks"
)

// The server's housekeeping, readiness, log and metrics (backlog B14.1).

type taskInfo struct {
	ID string `json:"id"`
	// Kind is scan, backup, copy, covers, search, cache or updates.
	Kind string `json:"kind"`
	// LibraryID and Library name a scan's library.
	LibraryID int64  `json:"libraryId,omitempty"`
	Library   string `json:"library,omitempty"`
	// Every is the seconds between runs, 0 when it runs only when it's started. A scan's
	// also follow file changes when Watch is set.
	Every int64 `json:"every"`
	Watch bool  `json:"watch,omitempty"`
	// Last is the last finished run; its took is missing for one from before runs were kept.
	Last *taskRun `json:"last,omitempty"`
	// Next is when it runs by itself next, in Unix seconds.
	Next    int64           `json:"next,omitempty"`
	Running *tasks.Progress `json:"running,omitempty"`
}

type taskRun struct {
	StartedAt int64  `json:"startedAt"`
	TookMS    *int64 `json:"tookMs,omitempty"`
	Error     string `json:"error,omitempty"`
}

func (a *api) taskList(ctx context.Context) ([]taskInfo, error) {
	last, err := a.Tasks.Last(ctx)
	if err != nil {
		return nil, err
	}
	libs, err := a.Store.Libraries(ctx, 0)
	if err != nil {
		return nil, err
	}
	out := []taskInfo{}
	add := func(t taskInfo, next time.Time, scheduled bool) {
		if run, ok := last[t.ID]; ok {
			took := run.TookMS
			t.Last = &taskRun{StartedAt: run.StartedAt, TookMS: &took, Error: run.Error}
		}
		if p, ok := a.Tasks.Running(t.ID); ok {
			t.Running = &p
		}
		if scheduled {
			t.Next = next.Unix()
		}
		out = append(out, t)
	}
	if a.Scanner != nil {
		for _, l := range libs {
			root, ok := a.Scanner.Root(l.ID)
			if !ok {
				continue
			}
			every := l.ScanInterval
			if every < 0 {
				every = int64(a.Scanner.Interval() / time.Second)
			}
			t := taskInfo{ID: tasks.Scan(l.ID), Kind: "scan", LibraryID: l.ID, Library: l.Name, Every: every, Watch: !root.NoWatch && a.Scanner.Watching()}
			next, ok := a.Scanner.NextScan(l.ID)
			add(t, next, ok)
			t = out[len(out)-1]
			if p, ok := a.Scanner.Progress(l.ID); ok && t.Running != nil {
				t.Running.Done, t.Running.Total = p.Read, p.Total
			}
			if t.Last == nil && l.ScanFinishedAt != nil && l.ScanStartedAt != nil && t.Running == nil {
				out[len(out)-1].Last = &taskRun{StartedAt: *l.ScanStartedAt, Error: l.ScanError}
			}
		}
	}
	if a.Backups != nil {
		next, ok := a.Backups.Next()
		add(taskInfo{ID: tasks.Backup, Kind: tasks.Backup, Every: int64(a.Backups.Interval / time.Second)}, next, ok)
		// `monterrey backup` makes one without the server.
		t := &out[len(out)-1]
		if newest := a.Backups.Status().Last; newest != nil && (t.Last == nil || newest.CreatedAt > t.Last.StartedAt+1) {
			t.Last = &taskRun{StartedAt: newest.CreatedAt}
		}
		if len(a.Backups.Command) > 0 {
			add(taskInfo{ID: tasks.Copy, Kind: tasks.Copy}, time.Time{}, false)
		}
	}
	if a.Scanner != nil {
		add(taskInfo{ID: tasks.Covers, Kind: tasks.Covers}, time.Time{}, false)
	}
	add(taskInfo{ID: tasks.Search, Kind: tasks.Search}, time.Time{}, false)
	next, ok := a.PageCache.Next()
	var every int64
	if ok {
		every = int64(a.PageCache.Every() / time.Second)
	}
	add(taskInfo{ID: tasks.Cache, Kind: tasks.Cache, Every: every}, next, ok)
	if a.Updates != nil {
		if on, err := a.Updates.On(ctx); err != nil {
			return nil, err
		} else if on {
			next, ok := a.Updates.Next(ctx)
			add(taskInfo{ID: tasks.Updates, Kind: tasks.Updates, Every: int64(release.Every / time.Second)}, next, ok)
		}
	}
	return out, nil
}

func (a *api) adminTasks(w http.ResponseWriter, r *http.Request) {
	list, err := a.taskList(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, list)
}

// adminStartTask starts a task in the background.
func (a *api) adminStartTask(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	list, err := a.taskList(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	i := slices.IndexFunc(list, func(t taskInfo) bool { return t.ID == id })
	if i < 0 {
		writeError(w, http.StatusNotFound, "no such task")
		return
	}
	if list[i].Running != nil {
		writeError(w, http.StatusConflict, tasks.ErrRunning.Error())
		return
	}
	ctx := a.Background
	run := map[string]func() error{
		tasks.Backup: func() error { _, err := a.Backups.Now(ctx); return err },
		tasks.Copy:   func() error { return a.Backups.Copy(ctx) },
		tasks.Covers: func() error {
			return a.Tasks.Do(ctx, id, func(report func(int, int)) error { return a.Scanner.RebuildCovers(ctx, report) })
		},
		tasks.Search: func() error {
			return a.Tasks.Do(ctx, id, func(func(int, int)) error { return a.Store.RebuildSearch(ctx) })
		},
		tasks.Cache:   func() error { return a.PageCache.Clean(ctx, a.log) },
		tasks.Updates: func() error { return a.Updates.Check(ctx) },
	}[id]
	if list[i].Kind == "scan" {
		run = func() error { _, err := a.Scanner.Scan(ctx, list[i].LibraryID); return err }
	}
	go func() {
		if err := run(); err != nil && !errors.Is(err, tasks.ErrRunning) {
			a.log.Error("task failed", "task", id, "err", err)
		} else if err == nil {
			a.log.Info("task finished", "task", id)
		}
	}()
	w.WriteHeader(http.StatusAccepted)
}

// adminRetryErrors reads unreadable files again, without waiting for them to change.
func (a *api) adminRetryErrors(w http.ResponseWriter, r *http.Request) {
	var req struct {
		LibraryID int64  `json:"libraryId"`
		Path      string `json:"path"` // "" = all the library's
	}
	if !readJSON(w, r, &req) {
		return
	}
	if a.Scanner == nil {
		writeError(w, http.StatusNotFound, "no such library")
		return
	}
	if _, ok := a.Scanner.Root(req.LibraryID); !ok {
		writeError(w, http.StatusNotFound, "no such library")
		return
	}
	n, err := a.Store.RetryScanErrors(r.Context(), req.LibraryID, req.Path)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if n == 0 {
		writeError(w, http.StatusNotFound, "that file isn't in the list any more")
		return
	}
	go func() {
		if _, err := a.Scanner.Scan(a.Background, req.LibraryID); err != nil {
			a.log.Error("scan failed", "library", req.LibraryID, "err", err)
		}
	}()
	writeJSON(w, http.StatusAccepted, map[string]any{"files": n})
}

// adminLogs are the server's last log lines, as JSON objects, oldest first; ?download=1
// sends them as a file, one a line.
func (a *api) adminLogs(w http.ResponseWriter, r *http.Request) {
	lines := a.Logs.Tail()
	if r.URL.Query().Get("download") != "" {
		w.Header().Set("Content-Type", "application/x-ndjson")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="cafe-log-%s.jsonl"`, time.Now().UTC().Format("20060102-150405")))
		for _, l := range lines {
			_, _ = w.Write([]byte(l + "\n"))
		}
		return
	}
	out := make([]json.RawMessage, 0, len(lines))
	for _, l := range lines {
		if !json.Valid([]byte(l)) { // cut short
			b, _ := json.Marshal(map[string]string{"msg": l})
			l = string(b)
		}
		out = append(out, json.RawMessage(l))
	}
	writeJSON(w, http.StatusOK, map[string]any{"lines": out})
}

// readiness remembers the last check for a few seconds, so asking often costs nothing.
type readiness struct {
	mu      sync.Mutex
	at      time.Time
	problem string
}

const readyFor = 5 * time.Second

// readyz says whether the server can do its work: its database answers and its data
// folder can be written to. It doesn't say more, as anyone can ask; the log does.
func (a *api) readyz(w http.ResponseWriter, r *http.Request) {
	a.ready.mu.Lock()
	defer a.ready.mu.Unlock()
	if a.ready.at.IsZero() || time.Since(a.ready.at) > readyFor {
		problem, err := a.checkReady()
		if err != nil && problem != a.ready.problem {
			a.log.Error("the server isn't ready", "problem", problem, "err", err)
		} else if err == nil && a.ready.problem != "" {
			a.log.Info("the server is ready again")
		}
		a.ready.problem, a.ready.at = problem, time.Now()
	}
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	if a.ready.problem != "" {
		w.WriteHeader(http.StatusServiceUnavailable)
		_, _ = w.Write([]byte(a.ready.problem))
		return
	}
	_, _ = w.Write([]byte("ready"))
}

func (a *api) checkReady() (problem string, err error) {
	// Not the request's context: its answer is kept for others.
	ctx, cancel := context.WithTimeout(a.Background, 3*time.Second)
	defer cancel()
	if _, err := a.Store.SchemaVersion(ctx); err != nil {
		return "the database can't be read", err
	}
	if a.DataDir == "" {
		return "", nil
	}
	f, err := os.CreateTemp(a.DataDir, ".ready-*")
	if err == nil {
		_, err = f.Write([]byte("ready"))
		if err == nil {
			err = f.Sync() // a full or failing disk may only say so now
		}
		if cerr := f.Close(); err == nil {
			err = cerr
		}
		_ = os.Remove(f.Name())
	}
	if err != nil {
		return "the data folder can't be written to", err
	}
	return "", nil
}

// metrics are the server's numbers in Prometheus' text format, for whoever has
// MONTERREY_METRICS_TOKEN. Without one set there are none.
func (a *api) metrics(w http.ResponseWriter, r *http.Request) {
	if a.MetricsToken == "" {
		writeError(w, http.StatusNotFound, "not found")
		return
	}
	given, _ := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	x, y := sha256.Sum256([]byte(given)), sha256.Sum256([]byte(a.MetricsToken))
	if subtle.ConstantTimeCompare(x[:], y[:]) != 1 {
		w.Header().Set("WWW-Authenticate", "Bearer")
		writeError(w, http.StatusUnauthorized, "the metrics token is needed")
		return
	}
	t, err := a.Store.Totals(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	list, err := a.taskList(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	var out bytes.Buffer
	metric := func(name, help string, value float64) {
		fmt.Fprintf(&out, "# HELP cafe_%s %s\n# TYPE cafe_%s gauge\ncafe_%s %s\n", name, help, name, name, strconv.FormatFloat(value, 'f', -1, 64))
	}
	fmt.Fprintf(&out, "# HELP cafe_info The server's version.\n# TYPE cafe_info gauge\ncafe_info{version=%q} 1\n", Version)
	metric("start_time_seconds", "When the server started, in Unix time.", float64(a.StartedAt.Unix()))
	metric("libraries", "Libraries.", float64(t.Libraries))
	metric("books", "Books in the libraries.", float64(t.Books))
	metric("books_bytes", "Size of the books' files.", float64(t.Bytes))
	metric("books_missing", "Books whose files are missing.", float64(t.Missing))
	metric("files_unreadable", "Files that couldn't be read.", float64(t.Unreadable))
	metric("readers", "Accounts that can sign in.", float64(t.Readers))
	metric("devices", "Signed-in apps and catalog tokens.", float64(t.Devices))
	metric("browsers", "Signed-in browsers.", float64(t.Browsers))
	metric("database_bytes", "Size of the database.", float64(a.databaseSize()))
	if free, total, err := datadir.Space(a.DataDir); err == nil {
		metric("disk_free_bytes", "Space free on the data folder's disk.", float64(free))
		metric("disk_bytes", "Size of the data folder's disk.", float64(total))
	}
	var mem runtime.MemStats
	runtime.ReadMemStats(&mem)
	metric("memory_bytes", "Memory the server has from the system.", float64(mem.Sys-mem.HeapReleased))
	metric("goroutines", "Goroutines.", float64(runtime.NumGoroutine()))
	for _, m := range []struct {
		name, help string
		value      func(taskInfo) float64
	}{
		{"task_last_run_seconds", "When a task last started, in Unix time.", func(t taskInfo) float64 { return float64(t.Last.StartedAt) }},
		{"task_last_success", "Whether a task's last run worked.", func(t taskInfo) float64 {
			if t.Last.Error != "" {
				return 0
			}
			return 1
		}},
		{"task_last_duration_seconds", "How long a task's last run took.", func(t taskInfo) float64 {
			if t.Last.TookMS == nil {
				return -1
			}
			return float64(*t.Last.TookMS) / 1000
		}},
	} {
		fmt.Fprintf(&out, "# HELP cafe_%s %s\n# TYPE cafe_%s gauge\n", m.name, m.help, m.name)
		for _, t := range list {
			if t.Last == nil {
				continue
			}
			if v := m.value(t); v >= 0 {
				fmt.Fprintf(&out, "cafe_%s{task=%q} %s\n", m.name, t.ID, strconv.FormatFloat(v, 'f', -1, 64))
			}
		}
	}
	w.Header().Set("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(out.Bytes())
}

func (a *api) databaseSize() (size int64) {
	for _, ext := range []string{"", "-wal"} {
		if fi, err := os.Stat(filepath.Join(a.DataDir, "monterrey.db"+ext)); err == nil {
			size += fi.Size()
		}
	}
	return size
}
