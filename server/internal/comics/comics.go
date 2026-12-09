// Package comics reads comic archives (CBZ and CBR): page order, page sizes and
// ComicInfo.xml.
//
// It replaces go-toolkit's image parser for CBZ (see docs/adr/0002): that parser
// panics on unrecognised entries such as Thumbs.db, sorts pages lexically
// ("10.jpg" before "2.jpg") and ignores ComicInfo.xml. An archive is read as ZIP or
// RAR by its first bytes, since many .cbr files are ZIPs and some .cbz files RARs.
package comics

import (
	"archive/zip"
	"bufio"
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"image"
	_ "image/gif"  // page formats
	_ "image/jpeg" //
	_ "image/png"  //
	"io"
	"os"
	"path"
	"sort"
	"strings"

	_ "github.com/gen2brain/avif" // page format
	_ "golang.org/x/image/webp"   // page format
)

// Page is one image in reading order.
type Page struct {
	Name   string // path inside the archive
	Width  int    // 0 if the format can't be decoded here
	Height int
	Size   int64
}

// Spread reports a landscape page, typically a double-page spread.
func (p Page) Spread() bool { return p.Width > 0 && p.Width > p.Height }

// Kind is an archive's container format.
type Kind string

const (
	ZIP Kind = "zip" // CBZ
	RAR Kind = "rar" // CBR
)

// ErrNotComic means a file is neither a ZIP nor a RAR archive.
var ErrNotComic = errors.New("not a ZIP or RAR archive")

// Sniff tells a ZIP from a RAR archive by its first bytes.
func Sniff(file string) (Kind, error) {
	f, err := os.Open(file)
	if err != nil {
		return "", err
	}
	defer f.Close()
	head := make([]byte, 7)
	n, _ := io.ReadFull(f, head)
	switch head = head[:n]; {
	case bytes.HasPrefix(head, []byte("PK\x03\x04")), bytes.HasPrefix(head, []byte("PK\x05\x06")):
		return ZIP, nil
	case bytes.HasPrefix(head, []byte("Rar!\x1a\x07")):
		return RAR, nil
	}
	return "", ErrNotComic
}

type Archive struct {
	Kind  Kind
	src   source
	Pages []Page
	Info  *ComicInfo // nil if the archive has no ComicInfo.xml
	// CoverIndex is the FrontCover page from ComicInfo, else 0.
	CoverIndex int
}

// source opens entries of one archive by name.
type source interface {
	open(name string) (io.ReadCloser, error)
	Close() error
}

var imageExts = map[string]bool{".jpg": true, ".jpeg": true, ".png": true, ".gif": true, ".webp": true, ".avif": true, ".bmp": true}

// isPage reports whether an entry is a page image (not junk, not a folder).
func isPage(name string) bool {
	return !junk(name) && imageExts[strings.ToLower(path.Ext(name))]
}

func isComicInfo(name string) bool { return strings.EqualFold(path.Base(name), "ComicInfo.xml") }

// ErrNoPages means the archive contains no images.
var ErrNoPages = errors.New("no images in archive")

// Open reads the archive's directory, filters out junk, orders pages naturally,
// reads each page's dimensions and parses ComicInfo.xml if present.
func Open(file string) (*Archive, error) {
	kind, err := Sniff(file)
	if err != nil {
		return nil, err
	}
	var a *Archive
	if kind == RAR {
		a, err = openRAR(file)
	} else {
		a, err = openZIP(file)
	}
	if err != nil {
		return nil, err
	}
	if len(a.Pages) == 0 {
		a.Close()
		return nil, ErrNoPages
	}
	sort.SliceStable(a.Pages, func(i, j int) bool { return NaturalLess(a.Pages[i].Name, a.Pages[j].Name) })
	if a.Info != nil {
		for _, p := range a.Info.Pages {
			if strings.EqualFold(p.Type, "FrontCover") && p.Image >= 0 && p.Image < len(a.Pages) {
				a.CoverIndex = p.Image
				break
			}
		}
	}
	return a, nil
}

func openZIP(file string) (*Archive, error) {
	zr, err := zip.OpenReader(file)
	if err != nil {
		return nil, err
	}
	src := &zipSource{zr: zr, files: map[string]*zip.File{}}
	a := &Archive{Kind: ZIP, src: src}
	var comicInfo *zip.File
	for _, f := range zr.File {
		if f.FileInfo().IsDir() || junk(f.Name) {
			continue
		}
		if isComicInfo(f.Name) && (comicInfo == nil || strings.Count(f.Name, "/") < strings.Count(comicInfo.Name, "/")) {
			comicInfo = f
			continue
		}
		if !isPage(f.Name) {
			continue
		}
		src.files[f.Name] = f
		a.Pages = append(a.Pages, Page{Name: f.Name, Size: int64(f.UncompressedSize64)})
	}
	for i := range a.Pages {
		if rc, err := src.open(a.Pages[i].Name); err == nil {
			a.Pages[i].Width, a.Pages[i].Height = pageSize(rc)
			rc.Close()
		}
	}
	if comicInfo != nil {
		if rc, err := comicInfo.Open(); err == nil {
			a.Info, _ = readComicInfo(rc)
			rc.Close()
		}
	}
	return a, nil
}

type zipSource struct {
	zr    *zip.ReadCloser
	files map[string]*zip.File
}

func (z *zipSource) open(name string) (io.ReadCloser, error) {
	f, ok := z.files[name]
	if !ok {
		return nil, fmt.Errorf("entry %q not found", name)
	}
	return f.Open()
}

func (z *zipSource) Close() error { return z.zr.Close() }

// pageSize reads an image's dimensions from its header, or 0×0 if the format
// can't be read here.
func pageSize(r io.Reader) (width, height int) {
	br := bufio.NewReader(r)
	if head, _ := br.Peek(12); isAVIF(head) {
		head, _ := io.ReadAll(io.LimitReader(br, avifHeader))
		width, height, _ = avifSize(head)
		return width, height
	}
	cfg, _, err := image.DecodeConfig(br)
	if err != nil {
		return 0, 0
	}
	return cfg.Width, cfg.Height
}

func (a *Archive) Close() error { return a.src.Close() }

// OpenPage returns a reader for page n (0-based).
func (a *Archive) OpenPage(n int) (io.ReadCloser, Page, error) {
	if n < 0 || n >= len(a.Pages) {
		return nil, Page{}, fmt.Errorf("page %d out of range (0-%d)", n, len(a.Pages)-1)
	}
	p := a.Pages[n]
	rc, err := a.src.open(p.Name)
	return rc, p, err
}

// junk filters macOS resource forks, hidden files and OS thumbnails.
func junk(name string) bool {
	for _, part := range strings.Split(name, "/") {
		if part == "__MACOSX" || strings.HasPrefix(part, ".") {
			return true
		}
	}
	switch strings.ToLower(path.Base(name)) {
	case "thumbs.db", "desktop.ini":
		return true
	}
	return false
}

// NaturalLess compares strings treating digit runs as numbers, case-insensitively:
// "page2" < "page10".
func NaturalLess(a, b string) bool {
	a, b = strings.ToLower(a), strings.ToLower(b)
	for a != "" && b != "" {
		ca, cb := chunk(a), chunk(b)
		a, b = a[len(ca):], b[len(cb):]
		if ca == cb {
			continue
		}
		da, db := isDigit(ca), isDigit(cb)
		if da && db {
			na, nb := strings.TrimLeft(ca, "0"), strings.TrimLeft(cb, "0")
			if len(na) != len(nb) {
				return len(na) < len(nb)
			}
			if na != nb {
				return na < nb
			}
			return len(ca) < len(cb) // "01" before "1"
		}
		return ca < cb
	}
	return len(a) < len(b)
}

func isDigit(s string) bool { return s != "" && s[0] >= '0' && s[0] <= '9' }

func chunk(s string) string {
	digit := isDigit(s)
	for i, r := range s {
		if (r >= '0' && r <= '9') != digit {
			return s[:i]
		}
	}
	return s
}

// ComicInfo is the subset of the Anansi ComicInfo.xml schema we use.
type ComicInfo struct {
	Title       string `xml:"Title"`
	Series      string `xml:"Series"`
	Number      string `xml:"Number"`
	Volume      string `xml:"Volume"`
	Summary     string `xml:"Summary"`
	Year        int    `xml:"Year"`
	Month       int    `xml:"Month"`
	Writer      string `xml:"Writer"`
	Penciller   string `xml:"Penciller"`
	Publisher   string `xml:"Publisher"`
	LanguageISO string `xml:"LanguageISO"`
	Manga       string `xml:"Manga"` // Yes | YesAndRightToLeft | No | Unknown
	Pages       []struct {
		Image int    `xml:"Image,attr"`
		Type  string `xml:"Type,attr"`
	} `xml:"Pages>Page"`
}

// RightToLeft reports manga reading order.
func (c *ComicInfo) RightToLeft() bool {
	return c != nil && strings.EqualFold(c.Manga, "YesAndRightToLeft")
}

func readComicInfo(r io.Reader) (*ComicInfo, error) {
	var info ComicInfo
	if err := xml.NewDecoder(io.LimitReader(r, 1<<20)).Decode(&info); err != nil {
		return nil, err
	}
	return &info, nil
}

// ReadEntry opens one entry of the archive without listing or measuring pages
// (the page list is already in the database). Closing the reader closes the archive.
func ReadEntry(file, name string) (io.ReadCloser, int64, error) {
	kind, err := Sniff(file)
	if err != nil {
		return nil, 0, err
	}
	if kind == RAR {
		return readRAREntry(file, name)
	}
	zr, err := zip.OpenReader(file)
	if err != nil {
		return nil, 0, err
	}
	for _, f := range zr.File {
		if f.Name == name {
			rc, err := f.Open()
			if err != nil {
				zr.Close()
				return nil, 0, err
			}
			return &entryReader{rc, zr}, int64(f.UncompressedSize64), nil
		}
	}
	zr.Close()
	return nil, 0, fmt.Errorf("entry %q not found", name)
}

type entryReader struct {
	io.Reader
	closer io.Closer
}

func (e *entryReader) Close() error { return e.closer.Close() }

// Walk calls fn with each page image of the archive in the order the archive
// stores them, reading the archive once (a solid RAR is decompressed once).
func Walk(file string, fn func(name string, r io.Reader) error) error {
	kind, err := Sniff(file)
	if err != nil {
		return err
	}
	if kind == RAR {
		return walkRAR(file, fn)
	}
	zr, err := zip.OpenReader(file)
	if err != nil {
		return err
	}
	defer zr.Close()
	for _, f := range zr.File {
		if f.FileInfo().IsDir() || !isPage(f.Name) {
			continue
		}
		rc, err := f.Open()
		if err != nil {
			return err
		}
		err = fn(f.Name, rc)
		rc.Close()
		if err != nil {
			return err
		}
	}
	return nil
}
