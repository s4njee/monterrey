package comics

import (
	"archive/zip"
	"container/list"
	"errors"
	"fmt"
	"io"
	"os"
	"sync"
	"time"

	"github.com/nwaples/rardecode/v2"
)

// Archives keeps the archives read most recently open, so a page turn doesn't
// reopen a comic and read its directory again (backlog B8.4). A solid RAR also
// keeps its place: entries of a solid archive can only be reached by
// decompressing the ones before them, so reading on from the last page costs
// one page, not the whole archive up to it. A file that changes on disk is
// reopened.
type Archives struct {
	// Max is how many archives stay open, Idle how long an unread one stays open.
	Max  int
	Idle time.Duration
	// Keep is the bytes of decompressed pages kept for each solid RAR, for pages
	// read again (the one on screen, the ones fetched ahead).
	Keep int64

	mu     sync.Mutex
	open   map[string]*handle
	order  *list.List // of *handle, most recently used first
	now    func() time.Time
	opened int // archives opened, for tests
}

// NewArchives keeps up to max archives open for idle each.
func NewArchives(max int, idle time.Duration) *Archives {
	return &Archives{Max: max, Idle: idle, Keep: 48 << 20, open: map[string]*handle{}, order: list.New(), now: time.Now}
}

// MaxPage is the largest page read into memory.
const MaxPage = 128 << 20

// ErrPageTooLarge means a page is over MaxPage.
var ErrPageTooLarge = errors.New("page is too large")

// Read returns the named entry of an archive.
func (c *Archives) Read(file, name string) ([]byte, error) {
	h, err := c.acquire(file)
	if err != nil {
		return nil, err
	}
	defer c.release(h)
	return h.read(name)
}

// Close closes every archive.
func (c *Archives) Close() {
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, h := range c.open {
		c.drop(h)
	}
}

func (c *Archives) acquire(file string) (*handle, error) {
	info, err := os.Stat(file)
	if err != nil {
		return nil, err
	}
	now := c.now()
	c.mu.Lock()
	// Close the ones left unread.
	for e := c.order.Back(); e != nil; {
		prev := e.Prev()
		if h := e.Value.(*handle); now.Sub(h.used) > c.Idle {
			c.drop(h)
		}
		e = prev
	}
	if h := c.open[file]; h != nil {
		if h.size == info.Size() && h.mtime.Equal(info.ModTime()) {
			h.refs++
			h.used = now
			c.order.MoveToFront(h.elem)
			c.mu.Unlock()
			return h, nil
		}
		c.drop(h) // changed on disk
	}
	c.mu.Unlock()

	h, err := openHandle(file, info)
	if err != nil {
		return nil, err
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	c.opened++
	if old := c.open[file]; old != nil {
		// Opened at the same time by another request: keep the first.
		if old.size == h.size && old.mtime.Equal(h.mtime) {
			h.close()
			old.refs++
			old.used = now
			return old, nil
		}
		c.drop(old)
	}
	h.refs, h.used = 1, now
	h.elem = c.order.PushFront(h)
	c.open[file] = h
	for c.order.Len() > max(c.Max, 1) {
		c.drop(c.order.Back().Value.(*handle))
	}
	return h, nil
}

func (c *Archives) release(h *handle) {
	c.mu.Lock()
	defer c.mu.Unlock()
	h.refs--
	if h.refs == 0 && h.dropped {
		h.close()
	}
}

// drop forgets an archive, closing it once nobody is reading it. c.mu is held.
func (c *Archives) drop(h *handle) {
	if h.dropped {
		return
	}
	h.dropped = true
	delete(c.open, h.file)
	c.order.Remove(h.elem)
	if h.refs == 0 {
		h.close()
	}
}

type handle struct {
	file    string
	size    int64
	mtime   time.Time
	keep    int64
	elem    *list.Element
	refs    int
	used    time.Time
	dropped bool

	zip  *zip.ReadCloser
	zips map[string]*zip.File
	rars map[string]*rardecode.File
	// A 7-Zip, TAR or folder.
	other source

	// A solid RAR's reader and the entry it reads next.
	mu     sync.Mutex
	solid  bool
	index  map[string]int // entry → position in the archive
	cursor *rardecode.ReadCloser
	next   int
	kept   map[string][]byte
	lru    *list.List // of entry names, most recent first
	bytes  int64
}

func openHandle(file string, info os.FileInfo) (*handle, error) {
	kind, err := Sniff(file)
	if err != nil {
		return nil, err
	}
	h := &handle{file: file, size: info.Size(), mtime: info.ModTime()}
	switch kind {
	case SevenZip, TAR, Folder:
		if h.other, err = newSource(file, kind); err != nil {
			return nil, err
		}
		return h, nil
	}
	if kind == ZIP {
		if h.zip, err = zip.OpenReader(file); err != nil {
			return nil, err
		}
		h.zips = make(map[string]*zip.File, len(h.zip.File))
		for _, f := range h.zip.File {
			if _, seen := h.zips[f.Name]; !seen {
				h.zips[f.Name] = f
			}
		}
		return h, nil
	}
	files, err := rardecode.List(file)
	if err != nil {
		return nil, explain(err)
	}
	h.rars = make(map[string]*rardecode.File, len(files))
	h.index = make(map[string]int, len(files))
	for i, f := range files {
		if _, seen := h.rars[f.Name]; !seen {
			h.rars[f.Name] = f
			h.index[f.Name] = i
		}
		h.solid = h.solid || f.Solid
	}
	if h.solid {
		h.kept, h.lru = map[string][]byte{}, list.New()
	}
	return h, nil
}

func (h *handle) close() {
	if h.zip != nil {
		h.zip.Close()
	}
	if h.other != nil {
		h.other.Close()
	}
	h.mu.Lock()
	if h.cursor != nil {
		h.cursor.Close()
		h.cursor = nil
	}
	h.mu.Unlock()
}

func readAll(r io.Reader) ([]byte, error) {
	data, err := io.ReadAll(io.LimitReader(r, MaxPage+1))
	if err == nil && len(data) > MaxPage {
		err = ErrPageTooLarge
	}
	return data, err
}

func (h *handle) read(name string) ([]byte, error) {
	if h.other != nil {
		rc, err := h.other.open(name)
		if err != nil {
			return nil, err
		}
		defer rc.Close()
		return readAll(rc)
	}
	if h.zip != nil {
		f, ok := h.zips[name]
		if !ok {
			return nil, fmt.Errorf("entry %q not found", name)
		}
		rc, err := f.Open()
		if err != nil {
			return nil, err
		}
		defer rc.Close()
		return readAll(rc)
	}
	f, ok := h.rars[name]
	if !ok {
		return nil, fmt.Errorf("entry %q not found", name)
	}
	if !f.Solid {
		rc, err := f.Open()
		if err != nil {
			return nil, err
		}
		defer rc.Close()
		return readAll(rc)
	}
	return h.readSolid(name)
}

// readSolid reads on from the last entry read, or from the start when the
// entry is behind it.
func (h *handle) readSolid(name string) ([]byte, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if data, ok := h.kept[name]; ok {
		h.touch(name)
		return data, nil
	}
	want := h.index[name]
	if h.cursor == nil || h.next > want {
		if h.cursor != nil {
			h.cursor.Close()
		}
		rc, err := rardecode.OpenReader(h.file)
		if err != nil {
			h.cursor = nil
			return nil, err
		}
		h.cursor, h.next = rc, 0
	}
	for {
		hd, err := h.cursor.Next()
		if err != nil {
			h.cursor.Close()
			h.cursor = nil
			if errors.Is(err, io.EOF) {
				err = fmt.Errorf("entry %q not found", name)
			}
			return nil, err
		}
		at := h.next
		h.next++
		if at < want || hd.Name != name {
			continue
		}
		data, err := readAll(h.cursor)
		if err != nil {
			h.cursor.Close()
			h.cursor = nil
			return nil, err
		}
		h.remember(name, data)
		return data, nil
	}
}

func (h *handle) touch(name string) {
	for e := h.lru.Front(); e != nil; e = e.Next() {
		if e.Value.(string) == name {
			h.lru.MoveToFront(e)
			return
		}
	}
}

func (h *handle) remember(name string, data []byte) {
	keep := h.keep
	if keep == 0 {
		keep = 48 << 20
	}
	if int64(len(data)) > keep/2 {
		return
	}
	h.kept[name] = data
	h.lru.PushFront(name)
	h.bytes += int64(len(data))
	for h.bytes > keep {
		e := h.lru.Back()
		old := e.Value.(string)
		h.lru.Remove(e)
		h.bytes -= int64(len(h.kept[old]))
		delete(h.kept, old)
	}
}
