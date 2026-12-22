package comics

import (
	"archive/tar"
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"

	"github.com/bodgit/sevenzip"
	"github.com/nwaples/rardecode/v2"
)

// More containers (backlog B8.6): 7-Zip (CB7), TAR (CBT) and a folder of images.
const (
	SevenZip Kind = "7z"
	TAR      Kind = "tar"
	Folder   Kind = "folder"
)

// Format is the book format a container is listed as.
func (k Kind) Format() string {
	switch k {
	case RAR:
		return "cbr"
	case SevenZip:
		return "cb7"
	case TAR:
		return "cbt"
	case Folder:
		return "images"
	}
	return "cbz"
}

var (
	// ErrPassword means the archive's pages are protected by a password.
	ErrPassword = errors.New("the archive is protected by a password; save it again without one to read it here")
	// ErrMultiPart means the archive is split into parts and some are missing.
	ErrMultiPart = errors.New("the archive is split into parts and not all of them are here; join the parts into one file, or put them all in the same folder")
)

// laterPart matches the second and later parts of a split archive: "x.part2.cbr",
// "x.part03.rar", "x.7z.002".
var laterPart = regexp.MustCompile(`(?i)(\.part0*([2-9]|[1-9][0-9]+)\.(cb[rz7]|rar)|\.(7z|cb7|zip|cbz)\.0*([2-9]|[1-9][0-9]+))$`)

var firstPart = regexp.MustCompile(`(?i)\.part0*1\.(cb[rz7]|rar)$`)

// FirstPart reports a file named as the first part of a split archive.
func FirstPart(name string) bool { return firstPart.MatchString(name) }

// LaterPart reports a file that is the second or a later part of a split
// archive: read from its first part, it isn't a book of its own.
func LaterPart(name string) bool { return laterPart.MatchString(name) }

// explain turns a container's error into one that says what's wrong.
func explain(err error) error {
	var sz *sevenzip.ReadError
	switch {
	case err == nil:
		return nil
	case errors.Is(err, rardecode.ErrArchiveEncrypted), errors.Is(err, rardecode.ErrArchivedFileEncrypted),
		errors.Is(err, rardecode.ErrBadPassword), errors.As(err, &sz) && sz.Encrypted:
		return ErrPassword
	case errors.Is(err, rardecode.ErrMultiVolume), errors.Is(err, rardecode.ErrBadVolumeNumber):
		return ErrMultiPart
	}
	return err
}

// splitZIP reports a ZIP whose other parts (.z01, ...) sit beside it.
func splitZIP(file string) bool {
	_, err := os.Stat(strings.TrimSuffix(file, filepath.Ext(file)) + ".z01")
	return err == nil
}

// sevenZipEncrypted reports a 7-Zip archive whose header lists the AES coder
// (7z -p): without the password its contents, and perhaps its file list, can't
// be read.
func sevenZipEncrypted(file string) bool {
	f, err := os.Open(file)
	if err != nil {
		return false
	}
	defer f.Close()
	start := make([]byte, 32)
	if _, err := io.ReadFull(f, start); err != nil {
		return false
	}
	offset := int64(binary.LittleEndian.Uint64(start[12:20]))
	size := int64(binary.LittleEndian.Uint64(start[20:28]))
	if offset < 0 || size <= 0 || size > 1<<20 {
		return false
	}
	header := make([]byte, size)
	if _, err := f.ReadAt(header, 32+offset); err != nil {
		return false
	}
	return bytes.Contains(header, []byte{0x06, 0xf1, 0x07, 0x01})
}

func openSevenZip(file string) (*Archive, error) {
	r, err := sevenzip.OpenReader(file)
	if err != nil {
		if sevenZipEncrypted(file) {
			return nil, ErrPassword
		}
		return nil, explain(err)
	}
	src := &sevenSource{r: r, files: map[string]*sevenzip.File{}}
	a := &Archive{Kind: SevenZip, src: src}
	infoDepth := -1
	// In archive order: a solid archive is decompressed once.
	for _, f := range r.File {
		name := strings.ReplaceAll(f.Name, `\`, "/")
		if f.FileInfo().IsDir() || junk(name) {
			continue
		}
		switch {
		case isComicInfo(name):
			if depth := strings.Count(name, "/"); infoDepth < 0 || depth < infoDepth {
				if rc, err := f.Open(); err == nil {
					if info, err := readComicInfo(rc); err == nil {
						a.Info, infoDepth = info, depth
					}
					rc.Close()
				}
			}
		case isPage(name):
			p := Page{Name: name, Size: int64(f.UncompressedSize)}
			rc, err := f.Open()
			if err != nil {
				r.Close()
				return nil, explain(err)
			}
			p.Width, p.Height = pageSize(rc)
			rc.Close()
			src.files[name] = f
			a.Pages = append(a.Pages, p)
		}
	}
	return a, nil
}

type sevenSource struct {
	mu    sync.Mutex // reads of a solid archive go one at a time
	r     *sevenzip.ReadCloser
	files map[string]*sevenzip.File
}

func (s *sevenSource) open(name string) (io.ReadCloser, error) {
	f, ok := s.files[name]
	if !ok {
		return nil, fmt.Errorf("entry %q not found", name)
	}
	s.mu.Lock()
	rc, err := f.Open()
	if err != nil {
		s.mu.Unlock()
		return nil, explain(err)
	}
	return &unlockReader{ReadCloser: rc, unlock: s.mu.Unlock}, nil
}

func (s *sevenSource) Close() error { return s.r.Close() }

type unlockReader struct {
	io.ReadCloser
	unlock func()
	once   sync.Once
}

func (u *unlockReader) Close() error {
	err := u.ReadCloser.Close()
	u.once.Do(u.unlock)
	return err
}

// newSevenSource lists a 7-Zip archive's pages without measuring them.
func newSevenSource(file string) (*sevenSource, error) {
	r, err := sevenzip.OpenReader(file)
	if err != nil {
		return nil, explain(err)
	}
	src := &sevenSource{r: r, files: map[string]*sevenzip.File{}}
	for _, f := range r.File {
		name := strings.ReplaceAll(f.Name, `\`, "/")
		if _, seen := src.files[name]; !seen && !f.FileInfo().IsDir() {
			src.files[name] = f
		}
	}
	return src, nil
}

// counter counts the bytes read through it, so a TAR entry's offset is known.
type counter struct {
	r io.Reader
	n int64
}

func (c *counter) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	c.n += int64(n)
	return n, err
}

type tarEntry struct{ offset, size int64 }

// tarSource reads a TAR's entries in place: each is a span of the file.
type tarSource struct {
	f       *os.File
	entries map[string]tarEntry
}

func (t *tarSource) open(name string) (io.ReadCloser, error) {
	e, ok := t.entries[name]
	if !ok {
		return nil, fmt.Errorf("entry %q not found", name)
	}
	return io.NopCloser(io.NewSectionReader(t.f, e.offset, e.size)), nil
}

func (t *tarSource) Close() error { return t.f.Close() }

// readTAR lists a TAR's files and where each one's bytes are, calling fn (if
// not nil) with each as it passes.
func readTAR(file string, fn func(name string, r io.Reader) error) (*tarSource, error) {
	f, err := os.Open(file)
	if err != nil {
		return nil, err
	}
	src := &tarSource{f: f, entries: map[string]tarEntry{}}
	c := &counter{r: f}
	tr := tar.NewReader(c)
	for {
		h, err := tr.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			if len(src.entries) > 0 {
				break // keep the files before a damaged entry
			}
			f.Close()
			return nil, err
		}
		if h.Typeflag != tar.TypeReg { // which Next makes of the older TypeRegA too
			continue
		}
		name := strings.TrimPrefix(path.Clean("/"+strings.ReplaceAll(h.Name, `\`, "/")), "/")
		if _, seen := src.entries[name]; !seen {
			src.entries[name] = tarEntry{offset: c.n, size: h.Size}
		}
		if fn != nil {
			if err := fn(name, tr); err != nil {
				f.Close()
				return nil, err
			}
		}
	}
	return src, nil
}

func openTAR(file string) (*Archive, error) {
	a := &Archive{Kind: TAR}
	infoDepth := -1
	src, err := readTAR(file, func(name string, r io.Reader) error {
		switch {
		case junk(name):
		case isComicInfo(name):
			if depth := strings.Count(name, "/"); infoDepth < 0 || depth < infoDepth {
				if info, err := readComicInfo(r); err == nil {
					a.Info, infoDepth = info, depth
				}
			}
		case isPage(name):
			p := Page{Name: name}
			p.Width, p.Height = pageSize(r)
			a.Pages = append(a.Pages, p)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	for i := range a.Pages {
		a.Pages[i].Size = src.entries[a.Pages[i].Name].size
	}
	a.src = src
	return a, nil
}

// folderSource reads the images directly in a folder.
type folderSource struct {
	dir   string
	names map[string]bool
}

func (d *folderSource) open(name string) (io.ReadCloser, error) {
	if !d.names[name] {
		return nil, fmt.Errorf("entry %q not found", name)
	}
	return os.Open(filepath.Join(d.dir, name))
}

func (d *folderSource) Close() error { return nil }

// FolderImages lists the page images and ComicInfo.xml directly in dir (not in
// folders below it), in natural order.
func FolderImages(dir string) (pages []string, comicInfo string, err error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, "", err
	}
	for _, e := range entries {
		if !e.Type().IsRegular() || junk(e.Name()) {
			continue
		}
		switch {
		case isComicInfo(e.Name()):
			comicInfo = e.Name()
		case isPage(e.Name()):
			pages = append(pages, e.Name())
		}
	}
	sort.SliceStable(pages, func(i, j int) bool { return NaturalLess(pages[i], pages[j]) })
	return pages, comicInfo, nil
}

func newFolderSource(dir string) (*folderSource, []string, string, error) {
	pages, info, err := FolderImages(dir)
	if err != nil {
		return nil, nil, "", err
	}
	src := &folderSource{dir: dir, names: map[string]bool{}}
	for _, p := range pages {
		src.names[p] = true
	}
	return src, pages, info, nil
}

func openFolder(dir string) (*Archive, error) {
	src, pages, infoName, err := newFolderSource(dir)
	if err != nil {
		return nil, err
	}
	a := &Archive{Kind: Folder, src: src}
	for _, name := range pages {
		p := Page{Name: name}
		if f, err := os.Open(filepath.Join(dir, name)); err == nil {
			if st, err := f.Stat(); err == nil {
				p.Size = st.Size()
			}
			p.Width, p.Height = pageSize(f)
			f.Close()
		}
		a.Pages = append(a.Pages, p)
	}
	if infoName != "" {
		if f, err := os.Open(filepath.Join(dir, infoName)); err == nil {
			a.Info, _ = readComicInfo(f)
			f.Close()
		}
	}
	return a, nil
}

// newSource lists a 7-Zip, TAR or folder's entries for reading pages.
func newSource(file string, kind Kind) (source, error) {
	switch kind {
	case SevenZip:
		return newSevenSource(file)
	case TAR:
		return readTAR(file, nil)
	case Folder:
		src, _, _, err := newFolderSource(file)
		return src, err
	}
	return nil, fmt.Errorf("no reader for %s", kind)
}

// readOther opens one entry of a 7-Zip, TAR or folder; closing it closes the container.
func readOther(file string, kind Kind, name string) (io.ReadCloser, int64, error) {
	src, err := newSource(file, kind)
	if err != nil {
		return nil, 0, err
	}
	rc, err := src.open(name)
	if err != nil {
		src.Close()
		return nil, 0, err
	}
	return &entryReader{rc, closeBoth{rc, src}}, 0, nil
}

type closeBoth [2]io.Closer

func (c closeBoth) Close() error {
	err := c[0].Close()
	if err2 := c[1].Close(); err == nil {
		err = err2
	}
	return err
}

// walkOther calls fn with each page of a 7-Zip, TAR or folder, in the order it stores them.
func walkOther(file string, kind Kind, fn func(name string, r io.Reader) error) error {
	switch kind {
	case TAR:
		src, err := readTAR(file, func(name string, r io.Reader) error {
			if isPage(name) && !junk(name) {
				return fn(name, r)
			}
			return nil
		})
		if err == nil {
			src.Close()
		}
		return err
	case Folder:
		pages, _, err := FolderImages(file)
		if err != nil {
			return err
		}
		for _, name := range pages {
			f, err := os.Open(filepath.Join(file, name))
			if err != nil {
				return err
			}
			err = fn(name, f)
			f.Close()
			if err != nil {
				return err
			}
		}
		return nil
	case SevenZip:
		r, err := sevenzip.OpenReader(file)
		if err != nil {
			return explain(err)
		}
		defer r.Close()
		for _, f := range r.File {
			name := strings.ReplaceAll(f.Name, `\`, "/")
			if f.FileInfo().IsDir() || !isPage(name) || junk(name) {
				continue
			}
			rc, err := f.Open()
			if err != nil {
				return explain(err)
			}
			err = fn(name, rc)
			rc.Close()
			if err != nil {
				return err
			}
		}
		return nil
	}
	return fmt.Errorf("no reader for %s", kind)
}
