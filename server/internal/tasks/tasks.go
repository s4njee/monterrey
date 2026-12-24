// Package tasks runs the server's housekeeping and remembers when each part last ran, for
// Admin's Tasks page (backlog B14.1).
package tasks

import (
	"context"
	"errors"
	"log/slog"
	"strconv"
	"sync"
	"time"

	"monterrey/server/internal/store"
)

// The tasks. Each library's scan is a task of its own (Scan).
const (
	Backup  = "backup"
	Copy    = "copy" // the last backup, off the machine
	Covers  = "covers"
	Search  = "search"
	Cache   = "cache"
	Updates = "updates" // asking whether there's a newer release
)

// Scan names a library's scan.
func Scan(libraryID int64) string { return "scan:" + strconv.FormatInt(libraryID, 10) }

// ErrRunning means the task is running already.
var ErrRunning = errors.New("that task is running already")

// Progress is how far a running task has got; Total is 0 when it can't say.
type Progress struct {
	StartedAt int64 `json:"startedAt"` // Unix seconds
	Done      int   `json:"done"`
	Total     int   `json:"total"`
}

// Runner runs tasks, each once at a time. A nil Runner runs them without keeping track.
type Runner struct {
	store *store.Store
	log   *slog.Logger

	mu      sync.Mutex
	running map[string]Progress
	last    map[string]store.TaskRun // this run of the server's, newer than the store's
}

func New(st *store.Store, log *slog.Logger) *Runner {
	return &Runner{store: st, log: log, running: map[string]Progress{}, last: map[string]store.TaskRun{}}
}

// Do runs fn as a task and records how it went, or returns ErrRunning. A run the server's
// shutdown cut short isn't recorded; one that finished is, even if the server is stopping.
func (r *Runner) Do(ctx context.Context, task string, fn func(report func(done, total int)) error) error {
	if r == nil {
		return fn(func(int, int) {})
	}
	start := time.Now()
	r.mu.Lock()
	if _, ok := r.running[task]; ok {
		r.mu.Unlock()
		return ErrRunning
	}
	r.running[task] = Progress{StartedAt: start.Unix()}
	r.mu.Unlock()
	defer func() {
		r.mu.Lock()
		delete(r.running, task)
		r.mu.Unlock()
	}()
	err := fn(func(done, total int) {
		r.mu.Lock()
		r.running[task] = Progress{StartedAt: start.Unix(), Done: done, Total: total}
		r.mu.Unlock()
	})
	if err != nil && ctx.Err() != nil {
		return err
	}
	run := store.TaskRun{StartedAt: start.Unix(), TookMS: time.Since(start).Milliseconds()}
	if err != nil {
		run.Error = err.Error()
	}
	r.mu.Lock()
	r.last[task] = run
	r.mu.Unlock()
	// The cache is cleaned every few minutes, and at each start: not worth waking a disk for.
	if task != Cache {
		if serr := r.store.SaveTaskRun(context.WithoutCancel(ctx), task, run); serr != nil {
			r.log.Warn("a task's run wasn't recorded", "task", task, "err", serr)
		}
	}
	return err
}

// Running reports a running task's progress.
func (r *Runner) Running(task string) (Progress, bool) {
	if r == nil {
		return Progress{}, false
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	p, ok := r.running[task]
	return p, ok
}

// Last are the last finished runs, by task.
func (r *Runner) Last(ctx context.Context) (map[string]store.TaskRun, error) {
	if r == nil {
		return map[string]store.TaskRun{}, nil
	}
	out, err := r.store.TaskRuns(ctx)
	if err != nil {
		return nil, err
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	for task, run := range r.last {
		out[task] = run
	}
	return out, nil
}
