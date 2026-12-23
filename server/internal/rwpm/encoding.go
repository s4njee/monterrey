package rwpm

import (
	"bytes"
	"context"
	"errors"
	"io"
	"path"
	"regexp"
	"strings"
	"unicode/utf8"

	"github.com/readium/go-toolkit/pkg/archive"
	"github.com/readium/go-toolkit/pkg/util/url"
	"golang.org/x/net/html/charset"
)

// declaredEncoding finds the encoding an XML declaration names.
var declaredEncoding = regexp.MustCompile(`^\s*<\?xml[^>]*?\sencoding\s*=\s*["']([A-Za-z0-9._:-]+)["']`)

var utf8BOM = []byte("\xef\xbb\xbf")

// toUTF8 returns an XML document as UTF-8, and whether that changed it. Go's XML decoder,
// which the toolkit uses, refuses any document that names another encoding, even one that is
// plain ASCII. The desktop follows the same rules (read_markup in desktop/core/src/epub.rs);
// design/epub-encodings.json holds both to them:
//
//  1. a UTF-16 byte order mark decides;
//  2. text that is valid UTF-8 is read as UTF-8, whatever it says it is;
//  3. otherwise the declaration decides, with its label read as browsers do (ISO-8859-1
//     means Windows-1252).
//
// Anything else is left as it is, for the parser to say what is wrong with it.
func toUTF8(data []byte) ([]byte, bool) {
	label := ""
	switch {
	case bytes.HasPrefix(data, []byte{0xff, 0xfe}):
		label = "utf-16le"
	case bytes.HasPrefix(data, []byte{0xfe, 0xff}):
		label = "utf-16be"
	}
	text := data
	if label != "" {
		text = data[2:]
	} else {
		m := declaredEncoding.FindSubmatch(bytes.TrimPrefix(data, utf8BOM))
		if m == nil || strings.EqualFold(string(m[1]), "utf-8") {
			return data, false
		}
		if !utf8.Valid(data) {
			// A document in UTF-16 can't be read far enough to find that it says so.
			if label = strings.ToLower(string(m[1])); strings.HasPrefix(label, "utf-16") {
				return data, false
			}
		}
	}
	if label != "" {
		enc, _ := charset.Lookup(label)
		if enc == nil {
			return data, false
		}
		decoded, err := enc.NewDecoder().Bytes(text)
		if err != nil {
			return data, false
		}
		text = decoded
	}
	text = bytes.TrimPrefix(text, utf8BOM)
	if at := declaredEncoding.FindSubmatchIndex(text); at != nil {
		text = bytes.Join([][]byte{text[:at[2]], []byte("utf-8"), text[at[3]:]}, nil)
	}
	return text, true
}

// utf8Archives opens EPUBs so that the files describing the book read as UTF-8.
type utf8Archives struct{ archive.ArchiveFactory }

func (f utf8Archives) Open(ctx context.Context, location url.URL, password string) (archive.Archive, error) {
	a, err := f.ArchiveFactory.Open(ctx, location, password)
	if err != nil {
		return nil, err
	}
	return utf8Archive{a}, nil
}

type utf8Archive struct{ archive.Archive }

// Entry converts the container, package document and NCX when they need it. Chapters are left
// alone: browsers read their encodings themselves.
func (a utf8Archive) Entry(name string) (archive.Entry, error) {
	e, err := a.Archive.Entry(name)
	if err != nil {
		return nil, err
	}
	switch strings.ToLower(path.Ext(name)) {
	case ".opf", ".ncx", ".xml":
	default:
		return e, nil
	}
	data, err := e.Read(0, 0)
	if err != nil {
		return e, nil // whoever reads it gets the same error
	}
	if text, changed := toUTF8(data); changed {
		return utf8Entry{e, text}, nil
	}
	return e, nil
}

// utf8Entry is a converted entry, which is no longer compressed.
type utf8Entry struct {
	archive.Entry
	data []byte
}

func (e utf8Entry) Length() uint64                              { return uint64(len(e.data)) }
func (e utf8Entry) CompressedLength() uint64                    { return 0 }
func (e utf8Entry) CompressedAs(archive.CompressionMethod) bool { return false }
func (e utf8Entry) CRC32Checksum() *uint32                      { return nil }

// Read takes an inclusive range, as the toolkit's entries do; 0, 0 is everything.
func (e utf8Entry) Read(start, end int64) ([]byte, error) {
	if start == 0 && end == 0 {
		return bytes.Clone(e.data), nil
	}
	if end < start {
		return nil, errors.New("range not satisfiable")
	}
	size := int64(len(e.data))
	start, end = min(max(start, 0), size), min(max(end+1, 0), size)
	return bytes.Clone(e.data[start:end]), nil
}

func (e utf8Entry) Stream(w io.Writer, start, end int64) (int64, error) {
	data, err := e.Read(start, end)
	if err != nil {
		return 0, err
	}
	n, err := w.Write(data)
	return int64(n), err
}

func (e utf8Entry) StreamCompressed(io.Writer) (int64, error)     { return 0, errors.ErrUnsupported }
func (e utf8Entry) StreamCompressedGzip(io.Writer) (int64, error) { return 0, errors.ErrUnsupported }
func (e utf8Entry) ReadCompressed() ([]byte, error)               { return nil, errors.ErrUnsupported }
func (e utf8Entry) ReadCompressedGzip() ([]byte, error)           { return nil, errors.ErrUnsupported }
