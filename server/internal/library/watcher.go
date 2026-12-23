package library

import (
	"context"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/fsnotify/fsnotify"

	"monterrey/server/internal/comics"
)

// Debounce is how long the watcher waits for a burst of file events (e.g. copying
// a folder of books) to settle before rescanning.
var Debounce = 2 * time.Second

// checkEvery is how often Run looks for libraries whose next scan is due.
var checkEvery = 15 * time.Second

// Run keeps libraries in sync until ctx ends: an initial scan, filesystem events
// (when watch is true) debounced into rescans, and a periodic full scan every
// interval (0 disables), or the library's own, to catch events missed on network mounts.
func (s *Scanner) Run(ctx context.Context, watch bool, interval time.Duration) {
	s.mu.Lock()
	s.interval, s.watching = interval, watch
	s.mu.Unlock()
	s.ScanAll(ctx)

	var events <-chan fsnotify.Event
	var errs <-chan error
	var w *fsnotify.Watcher
	if watch {
		var err error
		w, err = fsnotify.NewWatcher()
		if err != nil {
			s.Log.Warn("file watching unavailable; relying on periodic scans", "err", err)
		} else {
			defer w.Close()
			for _, r := range s.Roots() {
				if r.NoWatch {
					continue
				}
				for _, dir := range r.Dirs() {
					s.watchTree(w, dir)
				}
			}
			events, errs = w.Events, w.Errors
		}
	}

	tick := time.NewTicker(checkEvery)
	defer tick.Stop()

	pending := map[int64]bool{}
	timer := time.NewTimer(time.Hour)
	timer.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case r := <-s.added:
			if w != nil && !r.NoWatch {
				for _, dir := range r.Dirs() {
					s.watchTree(w, dir)
				}
			}
			go func() {
				if _, err := s.Scan(ctx, r.ID); err != nil {
					s.Log.Error("scan of a new library failed", "library", r.Name, "err", err)
				}
			}()
		case <-tick.C:
			for _, r := range s.Roots() {
				next, ok := s.NextScan(r.ID)
				if _, running := s.Progress(r.ID); !ok || running || time.Now().Before(next) {
					continue
				}
				if _, err := s.Scan(ctx, r.ID); err != nil {
					s.Log.Error("scan failed", "library", r.Name, "err", err)
				}
			}
		case ev, ok := <-events:
			if !ok {
				events = nil
				continue
			}
			if r, ok := s.rootFor(ev.Name); ok && !r.NoWatch && relevant(ev) && !r.excluded(ev.Name) {
				pending[r.ID] = true
				// New folders need their own watch (fsnotify isn't recursive).
				if ev.Has(fsnotify.Create) {
					if fi, err := os.Stat(ev.Name); err == nil && fi.IsDir() {
						s.watchTree(w, ev.Name)
					}
				}
				timer.Reset(Debounce)
			}
		case err, ok := <-errs:
			if !ok {
				errs = nil
				continue
			}
			s.Log.Warn("file watcher error", "err", err)
		case <-timer.C:
			for id := range pending {
				if _, err := s.Scan(ctx, id); err != nil {
					s.Log.Error("incremental scan failed", "err", err)
				}
			}
			pending = map[int64]bool{}
		}
	}
}

func relevant(ev fsnotify.Event) bool {
	base := filepath.Base(ev.Name)
	if strings.HasPrefix(base, ".") {
		return false
	}
	// Folder events (no extension) and book files matter; temp files from copies don't.
	// Images matter too: a folder of them is a comic in a Comics or Manga library (B8.6).
	return formatOf(base) != "" || comics.IsImage(base) || filepath.Ext(base) == "" ||
		ev.Has(fsnotify.Remove) || ev.Has(fsnotify.Rename)
}

func (s *Scanner) rootFor(p string) (Root, bool) {
	for _, r := range s.Roots() {
		for _, dir := range r.Dirs() {
			if p == dir || strings.HasPrefix(p, dir+string(filepath.Separator)) {
				return r, true
			}
		}
	}
	return Root{}, false
}

// excludedByAny reports whether p is excluded by the library it's in.
func (s *Scanner) excludedByAny(p string) bool {
	r, ok := s.rootFor(p)
	return ok && r.excluded(p)
}

func (s *Scanner) watchTree(w *fsnotify.Watcher, dir string) {
	_ = filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil || !d.IsDir() {
			return nil
		}
		if strings.HasPrefix(d.Name(), ".") && p != dir || s.excludedByAny(p) {
			return fs.SkipDir
		}
		if err := w.Add(p); err != nil {
			s.Log.Warn("cannot watch folder", "path", p, "err", err)
		}
		return nil
	})
}
