package library

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"monterrey/server/internal/store"
)

// Root is a configured library folder.
type Root struct {
	ID       int64
	Name     string
	Path     string
	Writable bool
}

type Scanner struct {
	Store   *store.Store
	DataDir string
	Log     *slog.Logger
	// MissingGrace is how long a missing book is kept (with its reading state)
	// before it is purged.
	MissingGrace time.Duration

	mu    sync.Mutex
	roots map[int64]Root
	locks map[int64]*sync.Mutex
}

func NewScanner(st *store.Store, dataDir string, roots []Root, log *slog.Logger, grace time.Duration) *Scanner {
	s := &Scanner{Store: st, DataDir: dataDir, Log: log, MissingGrace: grace, roots: map[int64]Root{}, locks: map[int64]*sync.Mutex{}}
	for _, r := range roots {
		s.roots[r.ID] = r
		s.locks[r.ID] = &sync.Mutex{}
	}
	return s
}

func (s *Scanner) Roots() []Root {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]Root, 0, len(s.roots))
	for _, r := range s.roots {
		out = append(out, r)
	}
	return out
}

func (s *Scanner) UploadRoot() (Root, bool) {
	for _, root := range s.roots {
		if root.Writable {
			return root, true
		}
	}
	return Root{}, false
}

// Stats summarises one scan.
type Stats struct {
	Library   string        `json:"library"`
	Seen      int           `json:"seen"`
	Unchanged int           `json:"unchanged"`
	Saved     int           `json:"saved"`
	Failed    int           `json:"failed"`
	Missing   int           `json:"missing"`
	Purged    int           `json:"purged"`
	Duration  time.Duration `json:"duration"`
}

// ScanAll scans every library, one at a time.
func (s *Scanner) ScanAll(ctx context.Context) []Stats {
	var out []Stats
	for _, r := range s.Roots() {
		st, err := s.Scan(ctx, r.ID)
		if err != nil {
			s.Log.Error("scan failed", "library", r.Name, "err", err)
		}
		out = append(out, st)
	}
	return out
}

// ErrRootUnavailable means the library folder can't be read (e.g. an unmounted
// drive). Nothing is marked missing in that case.
var ErrRootUnavailable = errors.New("library folder unavailable")

type job struct {
	rel, abs    string
	size, mtime int64
	format      string
}

// Scan walks one library: new or changed files are parsed and saved, unchanged
// files are skipped (size + mtime), vanished files are marked missing, and books
// missing for longer than MissingGrace are purged.
func (s *Scanner) Scan(ctx context.Context, libraryID int64) (Stats, error) {
	root, ok := s.roots[libraryID]
	if !ok {
		return Stats{}, fmt.Errorf("unknown library %d", libraryID)
	}
	lock := s.locks[libraryID]
	lock.Lock()
	defer lock.Unlock()

	start := time.Now()
	stats := Stats{Library: root.Name}
	_ = s.Store.ScanStarted(ctx, libraryID)
	err := s.scan(ctx, root, &stats)
	stats.Duration = time.Since(start).Round(time.Millisecond)
	_ = s.Store.ScanFinished(ctx, libraryID, err)
	s.Log.Info("scan finished", "library", root.Name, "seen", stats.Seen, "saved", stats.Saved, "unchanged", stats.Unchanged,
		"failed", stats.Failed, "missing", stats.Missing, "purged", stats.Purged, "took", stats.Duration, "err", err)
	return stats, err
}

func (s *Scanner) scan(ctx context.Context, root Root, stats *Stats) error {
	if fi, err := os.Stat(root.Path); err != nil || !fi.IsDir() {
		return fmt.Errorf("%w: %s", ErrRootUnavailable, root.Path)
	}
	known, knownErrs, err := s.Store.LibraryFiles(ctx, root.ID)
	if err != nil {
		return err
	}
	seen := map[string]bool{}
	var jobs []job

	walkErr := filepath.WalkDir(root.Path, func(abs string, d fs.DirEntry, err error) error {
		if err != nil {
			if abs == root.Path {
				return err
			}
			s.Log.Warn("skipping unreadable path", "path", abs, "err", err)
			if d != nil && d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		name := d.Name()
		if strings.HasPrefix(name, ".") && abs != root.Path {
			if d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if d.IsDir() {
			return nil
		}
		format := formatOf(name)
		if format == "" || !d.Type().IsRegular() {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return nil
		}
		rel, _ := filepath.Rel(root.Path, abs)
		rel = filepath.ToSlash(rel)
		seen[rel] = true
		stats.Seen++
		size, mtime := info.Size(), info.ModTime().UnixNano()
		if k, ok := known[rel]; ok && k.Size == size && k.MTime == mtime && k.ExtractVersion >= ExtractVersion {
			stats.Unchanged++
			if k.Missing {
				_ = s.Store.TouchBook(ctx, k.ID)
			}
			return nil
		}
		if e, ok := knownErrs[rel]; ok && e.Size == size && e.MTime == mtime {
			stats.Unchanged++ // still broken; don't retry until it changes
			return nil
		}
		jobs = append(jobs, job{rel: rel, abs: abs, size: size, mtime: mtime, format: format})
		return nil
	})
	if walkErr != nil {
		return walkErr
	}

	// Vanished files are marked missing *before* new files are saved, so a moved
	// file (same fingerprint, new path) is matched to its old row and keeps its id.
	var missing []string
	for rel, k := range known {
		if !seen[rel] && !k.Missing {
			missing = append(missing, k.ID)
		}
	}
	if err := s.Store.MarkMissing(ctx, missing); err != nil {
		return err
	}

	s.process(ctx, root, jobs, stats)
	// Books that moved were reclaimed by process; count only the ones still gone.
	if fresh, _, err := s.Store.LibraryFiles(ctx, root.ID); err == nil {
		stats.Missing = 0
		for _, k := range fresh {
			if k.Missing {
				stats.Missing++
			}
		}
	}
	var goneErrs []string
	for rel := range knownErrs {
		if !seen[rel] {
			goneErrs = append(goneErrs, rel)
		}
	}
	if err := s.Store.ForgetScanErrors(ctx, root.ID, goneErrs); err != nil {
		return err
	}

	if s.MissingGrace > 0 {
		purged, err := s.Store.PurgeMissing(ctx, time.Now().Add(-s.MissingGrace).Unix())
		if err != nil {
			return err
		}
		for _, id := range purged {
			removeCovers(s.DataDir, id)
		}
		stats.Purged = len(purged)
	}
	return nil
}

// process parses changed files in parallel and saves them.
func (s *Scanner) process(ctx context.Context, root Root, jobs []job, stats *Stats) {
	if len(jobs) == 0 {
		return
	}
	workers := min(runtime.NumCPU(), 8, len(jobs))
	ch := make(chan job)
	var mu sync.Mutex
	var wg sync.WaitGroup
	for range workers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := range ch {
				err := s.processOne(ctx, root, j)
				mu.Lock()
				if err != nil {
					stats.Failed++
					s.Log.Warn("cannot read book", "library", root.Name, "path", j.rel, "err", err)
					_ = s.Store.RecordScanError(ctx, root.ID, j.rel, j.size, j.mtime, err.Error())
				} else {
					stats.Saved++
				}
				mu.Unlock()
			}
		}()
	}
	for _, j := range jobs {
		if ctx.Err() != nil {
			break
		}
		ch <- j
	}
	close(ch)
	wg.Wait()
}

func extractBook(ctx context.Context, j job) (_ *extracted, err error) {
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("parser panic: %v", r)
		}
	}()
	switch j.format {
	case "epub":
		return extractEPUB(ctx, j.abs)
	case "cbz":
		return extractCBZ(j.abs)
	case "pdf":
		return extractPDF(ctx, j.abs)
	default:
		return nil, fmt.Errorf("unsupported format %q", j.format)
	}
}

func (s *Scanner) processOne(ctx context.Context, root Root, j job) error {
	fp, err := Fingerprint(j.abs)
	if err != nil {
		return err
	}
	ex, err := extractBook(ctx, j)
	if err != nil {
		return err
	}
	_, err = s.index(ctx, root, j, fp, ex)
	return err
}

func (s *Scanner) index(ctx context.Context, root Root, j job, fp string, ex *extracted) (string, error) {
	b := ex.book
	b.LibraryID, b.RelPath, b.Size, b.MTime, b.Fingerprint = root.ID, j.rel, j.size, j.mtime, fp
	b.ExtractVersion = ExtractVersion
	b.HasCover = len(ex.cover) > 0
	id, err := s.Store.SaveBook(ctx, &b)
	if err != nil {
		return "", err
	}
	if b.HasCover {
		if err := writeCovers(s.DataDir, id, ex.cover); err != nil {
			s.Log.Warn("cover not usable", "path", j.rel, "err", err)
			b.HasCover = false
			_, _ = s.Store.SaveBook(ctx, &b)
		}
	} else {
		removeCovers(s.DataDir, id)
	}
	return id, nil
}
