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
	"path"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"monterrey/server/internal/convert"
	"monterrey/server/internal/store"
	"monterrey/server/internal/tasks"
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
	// Formats, when set, are the only formats indexed (a library's settings in Admin).
	Formats []string
	// Exclude holds patterns of files and folders the scan skips (see Excluded).
	Exclude []string
	// ScanEvery is how often the library is scanned; 0 never, below 0 as often as Run's
	// interval.
	ScanEvery time.Duration
	// NoWatch leaves the library to periodic scans: file changes don't start one.
	NoWatch bool
	// ImageFolders reads a folder of images, with no books beside them, as a comic
	// (B8.6). Comics and Manga libraries do; elsewhere they're cover art.
	ImageFolders bool
	// Kind picks the rules that place books in series (B10.1).
	Kind string
}

// WithKind is r for a library of this kind (books, comics or manga).
func (r Root) WithKind(kind string) Root {
	r.Kind = kind
	r.ImageFolders = kind == store.KindComics || kind == store.KindManga
	return r
}

// WithOptions is r with a library's settings from Admin.
func (r Root) WithOptions(o store.LibraryOptions) Root {
	r.Formats = o.Formats
	r.Exclude = o.Exclude
	r.NoWatch = !o.Watch
	r.ScanEvery = time.Duration(o.ScanInterval) * time.Second
	return r
}

// excluded reports whether an Exclude pattern matches abs, a file or folder in one of the
// library's folders.
func (r Root) excluded(abs string) bool {
	if len(r.Exclude) == 0 {
		return false
	}
	for _, dir := range r.Dirs() {
		if rel, err := filepath.Rel(dir, abs); err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			return Excluded(r.Exclude, filepath.ToSlash(rel))
		}
	}
	return false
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
	if format == "" || r.ComicsOnly && !comicFormats[format] {
		return false
	}
	if group := convert.GroupOf("x." + format); group != "" {
		format = group
	}
	if len(r.Formats) == 0 {
		// Folders of books have notes and web pages in them that aren't books. What
		// was uploaded is one.
		return format != convert.Text || r.Writable
	}
	return slices.Contains(r.Formats, format)
}

// Excluded reports whether the scan skips a file or folder, given its path from the
// library folder it's in (slash-separated). A pattern without a "/" is matched against
// each folder and file name on the way ("Extras", "*.tmp"); one with a "/" against the
// path from the start ("Marvel/Previews/*"), or anywhere in it if it starts with "**/".
// Case doesn't matter.
func Excluded(patterns []string, rel string) bool {
	if rel == "" || rel == "." {
		return false
	}
	rel = strings.ToLower(rel)
	parts := strings.Split(rel, "/")
	for _, p := range patterns {
		p = strings.ToLower(strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(p), "/"), "/"))
		if p == "" {
			continue
		}
		if anywhere, ok := strings.CutPrefix(p, "**/"); ok {
			for i := range parts {
				if ok, _ := path.Match(anywhere, strings.Join(parts[i:], "/")); ok {
					return true
				}
			}
			continue
		}
		if !strings.Contains(p, "/") {
			for _, part := range parts {
				if ok, _ := path.Match(p, part); ok {
					return true
				}
			}
			continue
		}
		if ok, _ := path.Match(p, rel); ok {
			return true
		}
	}
	return false
}

// ValidExclude checks a pattern for Excluded.
func ValidExclude(p string) bool {
	p = strings.TrimSpace(p)
	_, err := path.Match(strings.TrimPrefix(p, "**/"), "")
	return p != "" && err == nil
}

// Formats are the formats a library can list, for its settings.
// Without any, a library lists all but the last.
var Formats = []string{"epub", "pdf", "cbz", "cbr", "cb7", "cbt", "images", convert.Kindle, convert.Text}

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
	// Converter makes EPUBs of books in formats the readers don't open (B11.4, B11.5).
	Converter *convert.Converter

	// Tasks records each scan for Admin's Tasks page; nil doesn't.
	Tasks *tasks.Runner

	// interval is how often Run scans a library without its own; scanned is when each was
	// last scanned since the server started, or taken on.
	interval time.Duration
	watching bool
	scanned  map[int64]time.Time

	// arrived is told of books a scan or an upload added.
	arrived func([]store.AddedBook)

	// parts are the uploads being sent in parts (parts.go).
	parts      partsState
	partsStart sync.Mutex
}

// OnAdded has fn told of the books each scan or upload adds. A library's first scan
// isn't news.
func (s *Scanner) OnAdded(fn func([]store.AddedBook)) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.arrived = fn
}

func (s *Scanner) tellAdded(ctx context.Context, libraryID, since int64) {
	s.mu.Lock()
	fn := s.arrived
	s.mu.Unlock()
	if fn == nil {
		return
	}
	books, err := s.Store.AddedSince(ctx, libraryID, since)
	if err != nil {
		s.Log.Warn("new books not looked for", "err", err)
	} else if len(books) > 0 {
		fn(books)
	}
}

// Progress is how far a running scan has got.
type Progress struct {
	Phase string `json:"phase"` // "finding" files, "listing" many new ones, then "reading" new and changed ones
	Found int    `json:"found"` // books found so far
	Read  int    `json:"read"`  // new and changed books read (saved or failed)
	Total int    `json:"total"` // new and changed books to read, once found
}

type progress struct {
	phase              atomic.Value // a string, once files are found
	found, read, total atomic.Int64
}

// start begins a phase that reads total files.
func (p *progress) start(phase string, total int) {
	p.read.Store(0)
	p.total.Store(int64(total))
	p.phase.Store(phase)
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
	if phase, ok := p.phase.Load().(string); ok {
		out.Phase = phase
	}
	return out, true
}

func NewScanner(st *store.Store, dataDir string, roots []Root, log *slog.Logger, grace time.Duration) *Scanner {
	s := &Scanner{
		Store: st, DataDir: dataDir, Log: log, MissingGrace: grace,
		roots: map[int64]Root{}, locks: map[int64]*sync.Mutex{}, scanned: map[int64]time.Time{}, progress: map[int64]*progress{},
		added: make(chan Root, 16), Converter: convert.New(filepath.Join(dataDir, "converted"), ""),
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

// Update applies a change to a library's folders or settings from Admin. It waits for a
// scan of the library to finish, runs save (which writes the change to the database) and,
// if that works, keeps r and scans the library again (Run watches any new folders).
func (s *Scanner) Update(r Root, save func() error) error {
	_, lock, ok := s.root(r.ID)
	if !ok {
		return fmt.Errorf("unknown library %d", r.ID)
	}
	lock.Lock()
	err := save()
	if err == nil {
		s.mu.Lock()
		s.roots[r.ID] = r
		s.mu.Unlock()
	}
	lock.Unlock()
	if err != nil {
		return err
	}
	select {
	case s.added <- r:
	default:
		s.Log.Warn("library changed while many others were waiting; it is scanned on the next pass", "library", r.Name)
	}
	return nil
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

// SetScanEvery changes how often a library is scanned.
func (s *Scanner) SetScanEvery(id int64, every time.Duration) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if r, ok := s.roots[id]; ok {
		r.ScanEvery = every
		s.roots[id] = r
	}
}

// NextScan is when Run scans a library next, or false if it doesn't on its own.
func (s *Scanner) NextScan(id int64) (time.Time, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	every := s.roots[id].ScanEvery
	if every < 0 {
		every = s.interval
	}
	last, ok := s.scanned[id]
	if !ok || every <= 0 {
		return time.Time{}, false
	}
	return last.Add(every), true
}

// Watching reports whether Run was told to watch for file changes.
func (s *Scanner) Watching() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.watching
}

// Interval is how often libraries without an interval of their own are scanned; 0 is never.
func (s *Scanner) Interval() time.Duration {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.interval
}

// Remove stops scanning and watching a library removed in Admin. A scan already running
// finishes; the library's books stay hidden because the library is removed.
func (s *Scanner) Remove(id int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.roots, id)
}

// Root is the library the scanner keeps with this id, if it keeps one.
func (s *Scanner) Root(id int64) (Root, bool) {
	r, _, ok := s.root(id)
	return r, ok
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
	// Listed is how long a scan of many new files took to list them; 0 for other scans.
	Listed time.Duration `json:"listed,omitempty"`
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
	calibre     int // calibreVersion
	format      string
	kind        string // the library's
	quick       bool   // only what lists it (see quickFrom)
}

// quickFrom is how many new files a scan lists before it reads them whole (B16.11). The first
// pass leaves out covers, text and the sizes of comics' pages, so a big library can be browsed
// and read within minutes, and the second fills them in. Books only listed count as read by an
// older version: a scan that's cut short leaves them for the next one.
const quickFrom = 100

// Scan walks one library: new or changed files are parsed and saved, unchanged
// files are skipped (size + mtime), vanished files are marked missing, and books
// missing for longer than MissingGrace are purged.
func (s *Scanner) Scan(ctx context.Context, libraryID int64) (Stats, error) {
	_, lock, ok := s.root(libraryID)
	if !ok {
		return Stats{}, fmt.Errorf("unknown library %d", libraryID)
	}
	lock.Lock()
	defer lock.Unlock()
	// Read again: the library's folders may have changed while this scan waited (Update).
	root, _, ok := s.root(libraryID)
	if !ok {
		return Stats{}, fmt.Errorf("library %d was removed", libraryID)
	}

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
		s.scanned[libraryID] = time.Now()
		s.mu.Unlock()
	}()
	err := s.Tasks.Do(ctx, tasks.Scan(libraryID), func(func(int, int)) error { return s.scan(ctx, root, &stats, p) })
	stats.Duration = time.Since(start).Round(time.Millisecond)
	_ = s.Store.ScanFinished(ctx, libraryID, err)
	s.Log.Info("scan finished", "library", root.Name, "seen", stats.Seen, "saved", stats.Saved, "unchanged", stats.Unchanged,
		"failed", stats.Failed, "missing", stats.Missing, "purged", stats.Purged, "took", stats.Duration, "err", err)
	return stats, err
}

func (s *Scanner) scan(ctx context.Context, root Root, stats *Stats, p *progress) error {
	start := time.Now()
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
	latest, err := s.Store.LatestAdded(ctx)
	if err != nil {
		return err
	}
	calibre := s.Converter.Calibre() != "" // installed since the last scan, it's worth another try
	seen := map[string]bool{}
	var jobs []job
	dates := hints{}
	calibreDir, calibreAt := "", 0 // the last folder looked at

	walk := func(abs string, d fs.DirEntry, err error) (out error) {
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
		if strings.HasPrefix(name, ".") && !slices.Contains(root.Dirs(), abs) || root.excluded(abs) {
			if d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		var format string
		var size, mtime int64
		switch {
		case d.IsDir():
			// A folder of images is a comic; the folders below it aren't read.
			if !root.ImageFolders || !root.indexes("images") || slices.Contains(root.Dirs(), abs) {
				return nil
			}
			var ok bool
			if size, mtime, ok = imageFolder(abs); !ok {
				return nil
			}
			format = "images"
			dates.add(root.Path, abs, false)
			defer func() {
				if out == nil {
					out = fs.SkipDir
				}
			}()
		default:
			format = formatOf(name)
			if !root.indexes(format) || !d.Type().IsRegular() {
				return nil
			}
			if readAs(format) != format && convert.HasBetter(abs) {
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
			size, mtime = info.Size(), info.ModTime().UnixNano()
		}
		rel, _ := filepath.Rel(root.Path, abs)
		rel = filepath.ToSlash(rel)
		seen[rel] = true
		stats.Seen++
		p.found.Add(1)
		if dir := filepath.Dir(abs); dir != calibreDir {
			calibreDir, calibreAt = dir, calibreVersion(abs)
		}
		if current, ok := unchanged(known[rel], size, mtime, calibreAt*sidecarSteps+extractVersion(format)); ok {
			stats.Unchanged++
			for _, k := range current {
				if k.Missing {
					_ = s.Store.TouchBook(ctx, k.ID)
				}
			}
			return nil
		}
		if e, ok := knownErrs[rel]; ok && e.Size == size && e.MTime == mtime && !(calibre && e.Error == noCalibre) &&
			!strings.Contains(e.Error, oldEncoding) {
			stats.Unchanged++ // still broken; don't retry until it changes
			return nil
		}
		jobs = append(jobs, job{rel: rel, abs: abs, size: size, mtime: mtime, format: format, kind: root.Kind, calibre: calibreAt})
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

	listed, err := s.list(ctx, root, jobs, known, p)
	if err != nil {
		return err
	}
	if listed {
		if err := s.settle(ctx, root, dates); err != nil {
			return err
		}
		stats.Listed = time.Since(start).Round(time.Millisecond)
		s.Log.Info("books listed; reading them for covers and search", "library", root.Name, "took", stats.Listed)
	}
	s.process(ctx, root, jobs, stats, p)
	if err := ctx.Err(); err != nil { // cut short: not a finished scan
		return err
	}
	if err := s.settle(ctx, root, dates); err != nil {
		return err
	}
	if len(known) > 0 && len(jobs) > 0 {
		s.tellAdded(ctx, root.ID, latest)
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

	s.sweepDatabases()
	if prints, err := s.Store.Fingerprints(ctx); err == nil {
		s.Converter.Sweep(func(fp string) bool { return prints[fp] })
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

// list saves what's needed to list the new files among jobs, if there are many, and reports
// whether it did.
func (s *Scanner) list(ctx context.Context, root Root, jobs []job, known map[string][]store.FileState, p *progress) (bool, error) {
	var fresh []job
	for _, j := range jobs {
		// A file that needs converting first is no quicker to list.
		if len(known[j.rel]) == 0 && readAs(j.format) == j.format {
			j.quick = true
			fresh = append(fresh, j)
		}
	}
	if len(fresh) < quickFrom {
		return false, nil
	}
	p.start("listing", len(fresh))
	s.each(ctx, fresh, runtime.NumCPU(), func(j job) {
		fp, err := Fingerprint(j.abs)
		if err != nil {
			return
		}
		// A file that moved keeps its book, which is whole already.
		if moved, err := s.Store.MissingWithFingerprint(ctx, fp); err != nil || moved {
			return
		}
		// One that can't be read is reported when it's read whole.
		if books, err := s.extract(ctx, j, fp); err == nil {
			_, _ = s.indexAll(ctx, root, j, fp, books)
		}
	}, p)
	return true, ctx.Err()
}

// settle puts the books saved in their series, dates and lists.
func (s *Scanner) settle(ctx context.Context, root Root, dates hints) error {
	if err := s.placeBooks(ctx, root); err != nil {
		s.Log.Warn("books not placed in their series", "library", root.Name, "err", err)
	}
	if err := s.dateComics(ctx, root.ID, dates); err != nil {
		s.Log.Warn("comics not dated", "library", root.Name, "err", err)
	}
	if err := s.Store.ShowOrphanedCopies(ctx); err != nil {
		return err
	}
	if err := s.Store.TakeRatings(ctx); err != nil {
		s.Log.Warn("Calibre's ratings not taken", "err", err)
	}
	if err := s.Store.MatchLists(ctx); err != nil {
		s.Log.Warn("reading lists not matched", "err", err)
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
	workers := runtime.NumCPU()
	if stats.Listed > 0 {
		workers = max(1, workers/2) // people are browsing meanwhile
	}
	p.start("reading", len(jobs))
	var mu sync.Mutex
	s.each(ctx, jobs, workers, func(j job) {
		err := s.processOne(ctx, root, j)
		mu.Lock()
		defer mu.Unlock()
		if err != nil {
			stats.Failed++
			s.Log.Warn("cannot read book", "library", root.Name, "path", j.rel, "err", err)
			_ = s.Store.RecordScanError(ctx, root.ID, j.rel, j.size, j.mtime, scanReason(j.format, err))
		} else {
			stats.Saved++
		}
	}, p)
}

// each runs fn on every job, a few at a time.
func (s *Scanner) each(ctx context.Context, jobs []job, workers int, fn func(job), p *progress) {
	ch := make(chan job)
	var wg sync.WaitGroup
	for range min(workers, 8, len(jobs)) {
		wg.Go(func() {
			for j := range ch {
				fn(j)
				p.read.Add(1)
			}
		})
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

// extract reads a file's books, converting it first if it needs it.
func (s *Scanner) extract(ctx context.Context, j job, fp string) ([]*extracted, error) {
	books, err := s.extractFile(ctx, j, fp)
	if len(books) == 1 {
		addCalibre(books[0], j.abs)
	}
	return books, err
}

func (s *Scanner) extractFile(ctx context.Context, j job, fp string) ([]*extracted, error) {
	if readAs(j.format) == j.format {
		return extractBook(ctx, j)
	}
	if j.size == 0 {
		return nil, ErrEmpty
	}
	epub, err := s.Converter.EPUB(ctx, j.abs, fp)
	if err != nil {
		return nil, err
	}
	name := j.abs
	j.abs, j.format = epub, readAs(j.format)
	books, err := extractBook(ctx, j)
	for _, ex := range books {
		b := &ex.book
		if b.Title == strings.TrimSuffix(filepath.Base(epub), ".epub") { // it has none; its own file names it
			b.Title = strings.TrimSuffix(filepath.Base(name), filepath.Ext(name))
			b.SortTitle = SortTitle(b.Title)
		}
		b.Identifiers = slices.DeleteFunc(b.Identifiers, func(id string) bool { return strings.HasPrefix(id, "urn:cafe:") })
	}
	return books, err
}

// Readable is the file to read a book from: its own, or the EPUB made of it.
func (s *Scanner) Readable(ctx context.Context, file, fingerprint string) (string, error) {
	if convert.GroupOf(file) == "" {
		return file, nil
	}
	return s.Converter.EPUB(ctx, file, fingerprint)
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
		return one(extractEPUB(ctx, j.abs, j.quick))
	case "cbz", "cbr", "cb7", "cbt", "images":
		return extractComic(j.kind, j.rel, j.abs, j.quick)
	case "pdf":
		return one(extractPDF(ctx, j.abs, j.quick))
	default:
		return nil, fmt.Errorf("unsupported format %q", j.format)
	}
}

func (s *Scanner) processOne(ctx context.Context, root Root, j job) error {
	fp, err := Fingerprint(j.abs)
	if err != nil {
		return err
	}
	books, err := s.extract(ctx, j, fp)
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
	if readAs(j.format) != j.format {
		b.ExtractVersion = extractVersion(j.format)
	}
	b.ExtractVersion += j.calibre * sidecarSteps
	if !comicFormats[b.Format] {
		p := placeBook(root.Kind, store.Placed{RelPath: b.RelPath, Format: b.Format, Tagged: b.Tagged, Title: b.Title})
		b.Series, b.SeriesIndex, b.Volume, b.Chapter, b.Special = p.Series, p.Index, p.Volume, p.Chapter, p.Special
	}
	if j.quick {
		b.ExtractVersion = 1
		return s.Store.SaveBook(ctx, &b)
	}
	b.HasCover = len(ex.cover) > 0
	id, err := s.Store.SaveIndexedBook(ctx, &b, ex.text)
	if err != nil {
		return "", err
	}
	if edited, err := s.Store.EditedFields(ctx, []string{id}); err != nil {
		return "", err
	} else if slices.Contains(edited[id], "cover") {
		return id, s.Store.LockCover(ctx, id, "kept")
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
