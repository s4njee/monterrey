package library

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"monterrey/server/internal/store"
)

// Root is a configured library folder.
type Root struct {
	ID   int64
	Name string
	// Path is the folder book paths are relative to: the library's folder, or the one
	// that holds all its Folders.
	Path string
	// Folders, when set, are the only folders under Path that are scanned.
	Folders  []string
	Writable bool
	// ComicsOnly indexes comic archives only.
	ComicsOnly bool
}

// Dirs are the folders to scan and watch.
func (r Root) Dirs() []string {
	if len(r.Folders) > 0 {
		return r.Folders
	}
	return []string{r.Path}
}

// indexes reports whether a file of this format belongs in the library.
func (r Root) indexes(format string) bool {
	return format != "" && (!r.ComicsOnly || comicFormats[format])
}

type Scanner struct {
	Store   *store.Store
	DataDir string
	Log     *slog.Logger
	// MissingGrace is how long a missing book is kept (with its reading state)
	// before it is purged.
	MissingGrace time.Duration

	mu       sync.Mutex
	roots    map[int64]Root
	locks    map[int64]*sync.Mutex
	progress map[int64]*progress
	// added carries libraries added while Run is running, so it watches and scans them.
	added chan Root
}

// Progress is how far a running scan has got.
type Progress struct {
	Phase string `json:"phase"` // "finding" files, then "reading" new and changed ones
	Found int    `json:"found"` // books found so far
	Read  int    `json:"read"`  // new and changed books read (saved or failed)
	Total int    `json:"total"` // new and changed books to read, once found
}

type progress struct {
	reading            atomic.Bool
	found, read, total atomic.Int64
}

// Progress reports a library's running scan, if there is one.
func (s *Scanner) Progress(libraryID int64) (Progress, bool) {
	s.mu.Lock()
	p := s.progress[libraryID]
	s.mu.Unlock()
	if p == nil {
		return Progress{}, false
	}
	out := Progress{Phase: "finding", Found: int(p.found.Load()), Read: int(p.read.Load()), Total: int(p.total.Load())}
	if p.reading.Load() {
		out.Phase = "reading"
	}
	return out, true
}

func NewScanner(st *store.Store, dataDir string, roots []Root, log *slog.Logger, grace time.Duration) *Scanner {
	s := &Scanner{
		Store: st, DataDir: dataDir, Log: log, MissingGrace: grace,
		roots: map[int64]Root{}, locks: map[int64]*sync.Mutex{}, progress: map[int64]*progress{},
		added: make(chan Root, 16),
	}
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

// Add starts keeping a library added in Admin (SRV-2): Run watches its folders and scans
// it straight away.
func (s *Scanner) Add(r Root) {
	s.mu.Lock()
	s.roots[r.ID] = r
	if s.locks[r.ID] == nil {
		s.locks[r.ID] = &sync.Mutex{}
	}
	s.mu.Unlock()
	select {
	case s.added <- r:
	default: // Run is behind; the next periodic scan finds it
		s.Log.Warn("library added while many others were waiting; it is scanned on the next pass", "library", r.Name)
	}
}

// Rename changes a library's name for logs and scan reports.
func (s *Scanner) Rename(id int64, name string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if r, ok := s.roots[id]; ok {
		r.Name = name
		s.roots[id] = r
	}
}

// Remove stops scanning and watching a library removed in Admin. A scan already running
// finishes; the library's books stay hidden because the library is removed.
func (s *Scanner) Remove(id int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.roots, id)
}

func (s *Scanner) root(id int64) (Root, *sync.Mutex, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	r, ok := s.roots[id]
	return r, s.locks[id], ok
}

func (s *Scanner) UploadRoot() (Root, bool) {
	for _, root := range s.Roots() {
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
	root, lock, ok := s.root(libraryID)
	if !ok {
		return Stats{}, fmt.Errorf("unknown library %d", libraryID)
	}
	lock.Lock()
	defer lock.Unlock()

	start := time.Now()
	stats := Stats{Library: root.Name}
	_ = s.Store.ScanStarted(ctx, libraryID)
	p := &progress{}
	s.mu.Lock()
	s.progress[libraryID] = p
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		delete(s.progress, libraryID)
		s.mu.Unlock()
	}()
	err := s.scan(ctx, root, &stats, p)
	stats.Duration = time.Since(start).Round(time.Millisecond)
	_ = s.Store.ScanFinished(ctx, libraryID, err)
	s.Log.Info("scan finished", "library", root.Name, "seen", stats.Seen, "saved", stats.Saved, "unchanged", stats.Unchanged,
		"failed", stats.Failed, "missing", stats.Missing, "purged", stats.Purged, "took", stats.Duration, "err", err)
	return stats, err
}

func (s *Scanner) scan(ctx context.Context, root Root, stats *Stats, p *progress) error {
	// If any folder is missing (an unmounted drive), nothing is marked missing.
	for _, dir := range root.Dirs() {
		if fi, err := os.Stat(dir); err != nil || !fi.IsDir() {
			return fmt.Errorf("%w: %s", ErrRootUnavailable, dir)
		}
	}
	known, knownErrs, err := s.Store.LibraryFiles(ctx, root.ID)
	if err != nil {
		return err
	}
	seen := map[string]bool{}
	var jobs []job
	dates := hints{}

	walk := func(abs string, d fs.DirEntry, err error) error {
		if err != nil {
			if slices.Contains(root.Dirs(), abs) {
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
		if strings.HasPrefix(name, ".") && !slices.Contains(root.Dirs(), abs) {
			if d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if d.IsDir() {
			return nil
		}
		format := formatOf(name)
		if !root.indexes(format) || !d.Type().IsRegular() {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return nil
		}
		if comicFormats[format] {
			dates.add(root.Path, abs, info.Size() == 0)
		}
		if info.Size() == 0 && comicFormats[format] {
			return nil // empty comic archives are placeholders for issues to come
		}
		rel, _ := filepath.Rel(root.Path, abs)
		rel = filepath.ToSlash(rel)
		seen[rel] = true
		stats.Seen++
		p.found.Add(1)
		size, mtime := info.Size(), info.ModTime().UnixNano()
		if current, ok := unchanged(known[rel], size, mtime, extractVersion(format)); ok {
			stats.Unchanged++
			for _, k := range current {
				if k.Missing {
					_ = s.Store.TouchBook(ctx, k.ID)
				}
			}
			return nil
		}
		if e, ok := knownErrs[rel]; ok && e.Size == size && e.MTime == mtime {
			stats.Unchanged++ // still broken; don't retry until it changes
			return nil
		}
		jobs = append(jobs, job{rel: rel, abs: abs, size: size, mtime: mtime, format: format})
		return nil
	}
	for _, dir := range root.Dirs() {
		if err := filepath.WalkDir(dir, walk); err != nil {
			return err
		}
	}

	// Vanished files are marked missing *before* new files are saved, so a moved
	// file (same fingerprint, new path) is matched to its old row and keeps its id.
	var missing []string
	for rel, states := range known {
		for _, k := range states {
			if !seen[rel] && !k.Missing {
				missing = append(missing, k.ID)
			}
		}
	}
	if err := s.Store.MarkMissing(ctx, missing); err != nil {
		return err
	}

	p.total.Store(int64(len(jobs)))
	p.reading.Store(true)
	s.process(ctx, root, jobs, stats, p)
	if err := s.dateComics(ctx, root.ID, dates); err != nil {
		s.Log.Warn("comics not dated", "library", root.Name, "err", err)
	}
	// Books that moved were reclaimed by process; count only the ones still gone.
	if fresh, _, err := s.Store.LibraryFiles(ctx, root.ID); err == nil {
		stats.Missing = 0
		for _, states := range fresh {
			for _, k := range states {
				if k.Missing {
					stats.Missing++
				}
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

// unchanged reports whether a file's books are up to date, returning them. A file's
// books are its issues when it's an archive of several, and books it no longer
// holds are kept as missing for a while, so those don't count.
func unchanged(states []store.FileState, size, mtime int64, version int) ([]store.FileState, bool) {
	var current []store.FileState
	for _, k := range states {
		if k.Size == size && k.MTime == mtime && k.ExtractVersion >= version {
			current = append(current, k)
		} else if !k.Missing {
			return nil, false
		}
	}
	return current, len(current) > 0
}

// process parses changed files in parallel and saves them.
func (s *Scanner) process(ctx context.Context, root Root, jobs []job, stats *Stats, p *progress) {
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
					_ = s.Store.RecordScanError(ctx, root.ID, j.rel, j.size, j.mtime, scanReason(j.format, err))
				} else {
					stats.Saved++
				}
				mu.Unlock()
				p.read.Add(1)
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

// extractBook reads a file's books: one, or one per issue of a comic archive.
func extractBook(ctx context.Context, j job) (_ []*extracted, err error) {
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("parser panic: %v", r)
		}
	}()
	one := func(ex *extracted, err error) ([]*extracted, error) {
		if err != nil {
			return nil, err
		}
		return []*extracted{ex}, nil
	}
	if j.size == 0 {
		return nil, ErrEmpty
	}
	switch j.format {
	case "epub":
		return one(extractEPUB(ctx, j.abs))
	case "cbz", "cbr":
		return extractComic(j.abs)
	case "pdf":
		return one(extractPDF(ctx, j.abs))
	default:
		return nil, fmt.Errorf("unsupported format %q", j.format)
	}
}

func (s *Scanner) processOne(ctx context.Context, root Root, j job) error {
	fp, err := Fingerprint(j.abs)
	if err != nil {
		return err
	}
	books, err := extractBook(ctx, j)
	if err != nil {
		return err
	}
	_, err = s.indexAll(ctx, root, j, fp, books)
	return err
}

// indexAll saves a file's books and marks any others it used to hold as missing.
// It returns their ids.
func (s *Scanner) indexAll(ctx context.Context, root Root, j job, fp string, books []*extracted) ([]string, error) {
	ids := make([]string, 0, len(books))
	for _, ex := range books {
		id, err := s.index(ctx, root, j, fp, ex)
		if err != nil {
			return nil, err
		}
		ids = append(ids, id)
	}
	return ids, s.Store.MarkOtherPartsMissing(ctx, root.ID, j.rel, ids)
}

// partFingerprint tells apart the issues of one archive, so a moved archive's
// issues each find their own books again.
func partFingerprint(fp, part string) string {
	if part == "" {
		return fp
	}
	sum := sha256.Sum256([]byte(fp + "#" + part))
	return hex.EncodeToString(sum[:])[:32]
}

func (s *Scanner) index(ctx context.Context, root Root, j job, fp string, ex *extracted) (string, error) {
	b := ex.book
	b.LibraryID, b.RelPath, b.Size, b.MTime, b.Fingerprint = root.ID, j.rel, j.size, j.mtime, partFingerprint(fp, b.Part)
	b.ExtractVersion = extractVersion(b.Format)
	b.HasCover = len(ex.cover) > 0
	id, err := s.Store.SaveIndexedBook(ctx, &b, ex.text)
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
