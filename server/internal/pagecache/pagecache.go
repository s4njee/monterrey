// Package pagecache keeps resized comic pages on disk, one folder per book, within a
// size limit (backlogv2 V1.2). When the cache grows past the limit, the folders of
// the books read least recently are deleted first.
package pagecache

import (
	"context"
	"errors"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"

	"monterrey/server/internal/tasks"
)

// Cache is a folder of resized pages. A zero Limit keeps nothing.
type Cache struct {
	Dir   string
	Limit int64

	// Tasks records each clean-up for Admin's Tasks page; nil doesn't.
	Tasks *tasks.Runner

	next    time.Time // Run's next clean-up
	every   time.Duration
	mu      sync.Mutex
	touched map[string]time.Time // last Touch per book, to touch folders at most once a minute
	now     func() time.Time
}

// New returns a cache in dir that keeps at most limit bytes.
func New(dir string, limit int64) *Cache {
	return &Cache{Dir: dir, Limit: limit, touched: map[string]time.Time{}, now: time.Now}
}

// File is where a page of a book is cached.
func (c *Cache) File(bookID, name string) string {
	return filepath.Join(c.Dir, bookID, name)
}

// Touch marks a book as just read. The book folder's modification time is the "last
// read" time that Trim goes by, so a cached page served counts as reading it.
func (c *Cache) Touch(bookID string) {
	now := c.now()
	c.mu.Lock()
	if now.Sub(c.touched[bookID]) < time.Minute {
		c.mu.Unlock()
		return
	}
	c.touched[bookID] = now
	c.mu.Unlock()
	_ = os.Chtimes(filepath.Join(c.Dir, bookID), now, now)
}

// Put stores a page. It does nothing when the limit is 0.
func (c *Cache) Put(bookID, name string, data []byte) error {
	if c.Limit <= 0 {
		return nil
	}
	file := c.File(bookID, name)
	if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
		return err
	}
	// A temporary file of its own: a page read ahead and the same page asked for
	// can be written at once (B8.4).
	f, err := os.CreateTemp(filepath.Dir(file), name+".*.tmp")
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Chmod(f.Name(), 0o644)
	}
	if err != nil {
		_ = os.Remove(f.Name())
		return err
	}
	return os.Rename(f.Name(), file)
}

type bookDir struct {
	path    string
	size    int64
	lastUse time.Time
}

func (c *Cache) books() ([]bookDir, int64, error) {
	entries, err := os.ReadDir(c.Dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil, 0, nil
	}
	if err != nil {
		return nil, 0, err
	}
	var out []bookDir
	var total int64
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		b := bookDir{path: filepath.Join(c.Dir, e.Name()), lastUse: info.ModTime()}
		_ = filepath.WalkDir(b.path, func(_ string, d fs.DirEntry, err error) error {
			if err == nil && d.Type().IsRegular() {
				if fi, err := d.Info(); err == nil {
					b.size += fi.Size()
				}
			}
			return nil
		})
		total += b.size
		out = append(out, b)
	}
	return out, total, nil
}

// Size is the cache's total size in bytes.
func (c *Cache) Size() (int64, error) {
	_, total, err := c.books()
	return total, err
}

// Trim deletes the least recently read books until the cache is under 90% of the
// limit, so it isn't trimmed again a page later. It returns the books removed and the
// size left.
func (c *Cache) Trim() (removed int, size int64, err error) {
	books, total, err := c.books()
	if err != nil || total <= c.Limit {
		return 0, total, err
	}
	sort.Slice(books, func(i, j int) bool { return books[i].lastUse.Before(books[j].lastUse) })
	target := c.Limit / 10 * 9
	for _, b := range books {
		if total <= target {
			break
		}
		if err := os.RemoveAll(b.path); err != nil {
			return removed, total, err
		}
		removed++
		total -= b.size
	}
	return removed, total, nil
}

// Clean trims the cache as one of the server's tasks.
func (c *Cache) Clean(ctx context.Context, log *slog.Logger) error {
	return c.Tasks.Do(ctx, tasks.Cache, func(func(int, int)) error {
		removed, size, err := c.Trim()
		if err != nil {
			log.Error("page cache trim failed", "dir", c.Dir, "err", err)
		} else if removed > 0 {
			log.Info("page cache trimmed", "books_removed", removed, "bytes_left", size, "limit", c.Limit)
		}
		return err
	})
}

// Next is when Run cleans the cache next, or false if it isn't running.
func (c *Cache) Next() (time.Time, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.next, !c.next.IsZero()
}

// Every is how often Run cleans the cache.
func (c *Cache) Every() time.Duration {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.every
}

// Run trims the cache now and then every interval until ctx ends.
func (c *Cache) Run(ctx context.Context, every time.Duration, log *slog.Logger) {
	for {
		_ = c.Clean(ctx, log) // it logs what went wrong
		c.mu.Lock()
		c.next, c.every = c.now().Add(every), every
		c.mu.Unlock()
		select {
		case <-ctx.Done():
			return
		case <-time.After(every):
		}
	}
}
