package backup

import (
	"context"
	"database/sql"
	"log/slog"
	"sync"
	"time"

	"monterrey/server/internal/tasks"
)

// Scheduler backs up the database whenever the newest backup is older than Interval.
// The schedule follows the files, not a clock: a restart doesn't add a backup, and a
// server that was off overnight backs up soon after it starts.
type Scheduler struct {
	DB       *sql.DB
	Dir      string
	Keep     int
	Interval time.Duration // 0 turns scheduled backups off ("Back up now" still works)
	Log      *slog.Logger
	Tasks    *tasks.Runner // records each backup for Admin's Tasks page; nil doesn't
	// Command runs after each backup, to copy it off the machine (B1.10); it needs Tasks.
	Command []string

	now func() time.Time
	mu  sync.Mutex // one backup at a time; guards lastErr
	// lastErr is the most recent failure, cleared by the next success.
	lastErr   string
	lastErrAt time.Time
	made      chan struct{} // tells Run there's a backup to copy
	madeOnce  sync.Once
}

// Status is what the admin page shows.
type Status struct {
	Dir       string `json:"dir"`
	Interval  int64  `json:"interval"` // seconds; 0 = off
	Keep      int    `json:"keep"`
	Count     int    `json:"count"`
	Last      *Info  `json:"last"`
	LastError string `json:"lastError,omitempty"`
	// Stale is true when backups are on and the last one failed, or the newest is more
	// than twice the interval old, or there is none.
	Stale bool `json:"stale"`
}

func (s *Scheduler) clock() time.Time {
	if s.now != nil {
		return s.now()
	}
	return time.Now()
}

// Now makes a backup immediately.
func (s *Scheduler) Now(ctx context.Context) (Info, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var info Info
	err := s.Tasks.Do(ctx, tasks.Backup, func(func(int, int)) (err error) {
		info, err = Create(ctx, s.DB, s.Dir, s.Keep, s.clock())
		return err
	})
	if err != nil {
		s.lastErr, s.lastErrAt = err.Error(), s.clock()
		return Info{}, err
	}
	s.lastErr = ""
	select {
	case s.wake() <- struct{}{}:
	default:
	}
	return info, nil
}

// due reports whether the newest backup is older than the interval.
func (s *Scheduler) due() bool {
	all, err := List(s.Dir)
	if err != nil || len(all) == 0 {
		return true
	}
	return s.clock().Sub(time.Unix(all[0].CreatedAt, 0)) >= s.Interval
}

// Run backs up when one is due, checking every few minutes, until ctx ends, and runs
// Command for the newest backup. After a failure it waits an hour before trying again.
func (s *Scheduler) Run(ctx context.Context, check time.Duration) {
	if s.Interval <= 0 && len(s.Command) == 0 {
		return
	}
	for {
		s.mu.Lock()
		retry := s.lastErr == "" || s.clock().Sub(s.lastErrAt) >= time.Hour
		s.mu.Unlock()
		if retry && s.Interval > 0 && s.due() {
			if info, err := s.Now(ctx); err != nil {
				if ctx.Err() != nil {
					return
				}
				s.Log.Error("backup failed", "dir", s.Dir, "err", err)
			} else {
				s.Log.Info("backup made", "file", info.Name, "bytes", info.Size)
			}
		}
		if s.copyDue(ctx) {
			if err := s.Copy(ctx); err != nil {
				if ctx.Err() != nil {
					return
				}
				s.Log.Error("copying the backup off this machine failed", "err", err)
			} else {
				s.Log.Info("backup copied off this machine")
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-s.wake():
		case <-time.After(check):
		}
	}
}

// Next is when the next scheduled backup is due, or false when they're off. It's made
// within a few minutes of that.
func (s *Scheduler) Next() (time.Time, bool) {
	if s.Interval <= 0 {
		return time.Time{}, false
	}
	next := s.clock()
	if all, err := List(s.Dir); err == nil && len(all) > 0 {
		next = time.Unix(all[0].CreatedAt, 0).Add(s.Interval)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if retry := s.lastErrAt.Add(time.Hour); s.lastErr != "" && next.Before(retry) {
		next = retry
	}
	return next, true
}

// Status reports the backups on disk and the last failure.
func (s *Scheduler) Status() Status {
	st := Status{Dir: s.Dir, Interval: int64(s.Interval / time.Second), Keep: s.Keep}
	all, err := List(s.Dir)
	s.mu.Lock()
	st.LastError = s.lastErr
	s.mu.Unlock()
	if err != nil && st.LastError == "" {
		st.LastError = err.Error()
	}
	st.Count = len(all)
	if len(all) > 0 {
		st.Last = &all[0]
	}
	if s.Interval > 0 {
		newest := time.Time{}
		if st.Last != nil {
			newest = time.Unix(st.Last.CreatedAt, 0)
		}
		st.Stale = st.LastError != "" || s.clock().Sub(newest) > 2*s.Interval
	}
	return st
}
