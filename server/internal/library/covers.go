package library

import (
	"bytes"
	"context"
	"fmt"
	"image"
	_ "image/gif" // cover formats
	"image/jpeg"
	_ "image/png" //
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/readium/go-toolkit/pkg/fetcher"
	"github.com/readium/go-toolkit/pkg/manifest"
	"github.com/readium/go-toolkit/pkg/pub"
	"github.com/readium/go-toolkit/pkg/util/url"
	"golang.org/x/image/draw"
	_ "golang.org/x/image/webp" // cover format

	"monterrey/server/internal/comics"
	"monterrey/server/internal/convert"
)

// Cover sizes, by width in pixels. Grid covers render ~121pt wide (×2 for
// retina); the detail hero is 190pt (×2.5).
var CoverSizes = map[string]int{"sm": 260, "md": 480}

// epubCover finds the cover image: the manifest link with rel=cover, else the
// first image referenced by the first reading-order document.
func epubCover(ctx context.Context, p *pub.Publication) []byte {
	if l := p.Manifest.LinkWithRel("cover"); l != nil && l.MediaType != nil && l.MediaType.IsBitmap() {
		if data := readLink(ctx, p, *l); data != nil {
			return data
		}
	}
	if len(p.Manifest.ReadingOrder) == 0 {
		return nil
	}
	first := p.Manifest.ReadingOrder[0]
	res := p.Get(ctx, first)
	doc, rerr := fetcher.ReadResourceAsString(ctx, res)
	res.Close()
	if rerr != nil {
		return nil
	}
	m := imgRefRE.FindStringSubmatch(doc)
	if m == nil {
		return nil
	}
	ref := m[1]
	if ref == "" {
		ref = m[2]
	}
	resolved := path.Join(path.Dir(first.Href.String()), ref)
	u, err := url.URLFromDecodedPath(resolved)
	if err != nil {
		return nil
	}
	l := p.LinkWithHref(u)
	if l == nil {
		return nil
	}
	return readLink(ctx, p, *l)
}

var imgRefRE = regexp.MustCompile(`(?is)<img[^>]+src\s*=\s*["']([^"']+)["']|<image[^>]+(?:xlink:)?href\s*=\s*["']([^"']+)["']`)

func readLink(ctx context.Context, p *pub.Publication, l manifest.Link) []byte {
	res := p.Get(ctx, l)
	defer res.Close()
	data, err := res.Read(ctx, 0, 0)
	if err != nil || len(data) == 0 {
		return nil
	}
	return data
}

// CoverPath is where a cover size is cached.
func CoverPath(dataDir, bookID, size string) string {
	return filepath.Join(dataDir, "covers", bookID[:2], bookID+"-"+size+".jpg")
}

// writeCovers decodes the original cover and writes JPEG thumbnails for each size.
// (The standard library has no WebP encoder; JPEG keeps the image CGO-free.)
func writeCovers(dataDir, bookID string, original []byte) (err error) {
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("cover parser panic: %v", r)
		}
	}()
	img, err := comics.Decode(bytes.NewReader(original))
	if err != nil {
		return fmt.Errorf("decode cover: %w", err)
	}
	for name, width := range CoverSizes {
		out := resize(img, width)
		var buf bytes.Buffer
		if err := jpeg.Encode(&buf, out, &jpeg.Options{Quality: 85}); err != nil {
			return err
		}
		dst := CoverPath(dataDir, bookID, name)
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			return err
		}
		tmp := dst + ".tmp"
		if err := os.WriteFile(tmp, buf.Bytes(), 0o644); err != nil {
			return err
		}
		if err := os.Rename(tmp, dst); err != nil {
			return err
		}
	}
	return nil
}

// resize scales img to the given width (never upscales), preserving aspect ratio.
func resize(img image.Image, width int) image.Image {
	b := img.Bounds()
	if b.Dx() <= width {
		return img
	}
	h := max(1, b.Dy()*width/b.Dx())
	if out := shrink(img, width, h); out != nil {
		return out
	}
	dst := image.NewRGBA(image.Rect(0, 0, width, h))
	draw.CatmullRom.Scale(dst, dst.Bounds(), img, b, draw.Over, nil)
	return dst
}

// ResizeTo is resize exported for page streaming.
func ResizeTo(img image.Image, width int) image.Image { return resize(img, width) }

// LibraryCover is the name that a library's own cover is kept under, beside the books' covers.
// Books' ids are hexadecimal, so none is called this.
func LibraryCover(id int64) string { return fmt.Sprintf("library-%d", id) }

// SetLibraryCover makes a picture a library's own cover.
func (s *Scanner) SetLibraryCover(id int64, picture []byte) error {
	if err := writeCovers(s.DataDir, LibraryCover(id), picture); err != nil {
		return fmt.Errorf("%w: %w", ErrNoCover, err)
	}
	return nil
}

// RemoveLibraryCover deletes a library's own cover.
func (s *Scanner) RemoveLibraryCover(id int64) { removeCovers(s.DataDir, LibraryCover(id)) }

func removeCovers(dataDir, bookID string) {
	for name := range CoverSizes {
		_ = os.Remove(CoverPath(dataDir, bookID, name))
	}
}

// comicFormats are the formats a comics-only library indexes.
var comicFormats = map[string]bool{"cbz": true, "cbr": true, "cb7": true, "cbt": true, "images": true}

// IsBookFile reports whether the scanner reads a file with this name (EPUB, PDF, CBZ,
// CBR, CB7, CBT, Kindle and FB2). The second and later parts of a split archive aren't
// books, and text files usually aren't: a library reads those only when asked to.
func IsBookFile(name string) bool {
	return formatOf(name) != "" && convert.GroupOf(name) != convert.Text
}

// formatOf decides by extension. A file that is converted has its extension for a
// format (mobi, txt); its book is an "epub".
func formatOf(name string) string {
	if comics.LaterPart(name) {
		return ""
	}
	switch strings.ToLower(filepath.Ext(name)) {
	case ".cb7":
		return "cb7"
	case ".cbt":
		return "cbt"
	case ".epub":
		return "epub"
	case ".cbz":
		return "cbz"
	case ".cbr":
		return "cbr"
	case ".pdf":
		return "pdf"
	}
	if convert.GroupOf(name) != "" {
		return strings.ToLower(filepath.Ext(name)[1:])
	}
	return ""
}

// readAs is the format of the book a file of this format becomes.
func readAs(format string) string {
	if convert.GroupOf("x."+format) != "" {
		return "epub"
	}
	return format
}
