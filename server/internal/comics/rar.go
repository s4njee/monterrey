package comics

import (
	"errors"
	"fmt"
	"io"
	"strings"

	"github.com/nwaples/rardecode/v2"
)

// openRAR reads a RAR archive in one pass, so a solid archive (each file
// compressed with the ones before it) is decompressed once.
func openRAR(file string, size sizer) (*Archive, error) {
	rc, err := rardecode.OpenReader(file)
	if err != nil {
		return nil, err
	}
	defer rc.Close()
	a := &Archive{Kind: RAR, src: &rarSource{file: file}}
	infoDepth := -1
	for {
		h, err := rc.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			if FirstPart(file) {
				return nil, ErrMultiPart // the next part is missing or damaged
			}
			if len(a.Pages) > 0 {
				break // keep the pages before a damaged entry
			}
			return nil, err
		}
		switch {
		case h.IsDir || junk(h.Name):
		case isComicInfo(h.Name):
			if depth := strings.Count(h.Name, "/"); infoDepth < 0 || depth < infoDepth {
				if info, err := readComicInfo(rc); err == nil {
					a.Info, infoDepth = info, depth
				}
			}
		case isPage(h.Name):
			if h.Encrypted {
				return nil, ErrPassword
			}
			p := Page{Name: h.Name, Size: h.UnPackedSize}
			p.Width, p.Height = size(rc)
			a.Pages = append(a.Pages, p)
		}
	}
	return a, nil
}

// rarSource opens entries on demand. Entries of a solid archive can only be
// reached by decompressing the ones before them.
type rarSource struct {
	file  string
	files map[string]*rardecode.File
}

func (r *rarSource) open(name string) (io.ReadCloser, error) {
	if r.files == nil {
		list, err := rardecode.List(r.file)
		if err != nil {
			return nil, err
		}
		r.files = map[string]*rardecode.File{}
		for _, f := range list {
			r.files[f.Name] = f
		}
	}
	f, ok := r.files[name]
	if !ok {
		return nil, fmt.Errorf("entry %q not found", name)
	}
	if !f.Solid {
		return f.Open()
	}
	rc, _, err := readSolid(r.file, name)
	return rc, err
}

func (r *rarSource) Close() error { return nil }

// readSolid decompresses the archive up to the named entry.
func readSolid(file, name string) (io.ReadCloser, int64, error) {
	rc, err := rardecode.OpenReader(file)
	if err != nil {
		return nil, 0, err
	}
	for {
		h, err := rc.Next()
		if err != nil {
			rc.Close()
			if errors.Is(err, io.EOF) {
				err = fmt.Errorf("entry %q not found", name)
			}
			return nil, 0, err
		}
		if h.Name == name {
			return &entryReader{rc, rc}, h.UnPackedSize, nil
		}
	}
}

func readRAREntry(file, name string) (io.ReadCloser, int64, error) {
	list, err := rardecode.List(file)
	if err != nil {
		return nil, 0, err
	}
	for _, f := range list {
		if f.Name != name {
			continue
		}
		if f.Solid {
			return readSolid(file, name)
		}
		rc, err := f.Open()
		return rc, f.UnPackedSize, err
	}
	return nil, 0, fmt.Errorf("entry %q not found", name)
}

func walkRAR(file string, fn func(name string, r io.Reader) error) error {
	rc, err := rardecode.OpenReader(file)
	if err != nil {
		return err
	}
	defer rc.Close()
	for {
		h, err := rc.Next()
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		if !h.IsDir && isPage(h.Name) {
			if err := fn(h.Name, rc); err != nil {
				return err
			}
		}
	}
}
