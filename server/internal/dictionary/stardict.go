package dictionary

import (
	"archive/tar"
	"archive/zip"
	"bufio"
	"bytes"
	"compress/bzip2"
	"compress/gzip"
	"encoding/binary"
	"errors"
	"html"
	"io"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"unicode/utf8"

	"github.com/ulikunitz/xz"
)

// ErrFormat is returned for a file that isn't a StarDict dictionary.
var ErrFormat = errors.New("this isn't a StarDict dictionary: add the .zip, .tar.gz, .tar.bz2 or .tar.xz it came in, with its .ifo, .idx and .dict files")

// ErrTooLarge is returned when a dictionary unpacks to more than maxUnpacked.
var ErrTooLarge = errors.New("this dictionary is larger than 1 GB unpacked")

// maxUnpacked bounds what an upload can unpack to, so a small file can't fill
// the disk. Tests lower it.
var maxUnpacked int64 = 1 << 30

const maxEntryRunes = 32_000

// source is an unpacked StarDict: its four files, uncompressed.
type source struct{ ifo, idx, dict, syn string }

// partOf tells which of a dictionary's files a name is, and whether it's
// gzipped. "" for anything else (res/ pictures and sounds, notes).
func partOf(name string) (part string, zipped bool) {
	name = strings.ToLower(path.Base(strings.ReplaceAll(name, "\\", "/")))
	if strings.HasPrefix(name, "._") { // macOS's extra files in archives
		return "", false
	}
	switch {
	case strings.HasSuffix(name, ".ifo"):
		return "ifo", false
	case strings.HasSuffix(name, ".idx"):
		return "idx", false
	case strings.HasSuffix(name, ".idx.gz"):
		return "idx", true
	case strings.HasSuffix(name, ".dict"):
		return "dict", false
	case strings.HasSuffix(name, ".dict.dz"), strings.HasSuffix(name, ".dict.gz"):
		return "dict", true
	case strings.HasSuffix(name, ".syn"):
		return "syn", false
	case strings.HasSuffix(name, ".syn.dz"), strings.HasSuffix(name, ".syn.gz"):
		return "syn", true
	}
	return "", false
}

// unpack puts the dictionary in an archive's files into dir.
func unpack(archive, dir string) (source, error) {
	var out source
	left := maxUnpacked
	keep := func(name string, r io.Reader) error {
		part, zipped := partOf(name)
		at := map[string]*string{"ifo": &out.ifo, "idx": &out.idx, "dict": &out.dict, "syn": &out.syn}[part]
		if at == nil || *at != "" { // the first dictionary in the archive
			return nil
		}
		if zipped {
			gz, err := gzip.NewReader(r)
			if err != nil {
				return ErrFormat
			}
			r = gz
		}
		file := filepath.Join(dir, part)
		f, err := os.Create(file)
		if err != nil {
			return err
		}
		defer f.Close()
		n, err := io.Copy(f, io.LimitReader(r, left+1))
		if n > left {
			return ErrTooLarge
		}
		if err != nil {
			return damaged(err)
		}
		left -= n
		*at = file
		return f.Close()
	}

	f, err := os.Open(archive)
	if err != nil {
		return out, err
	}
	defer f.Close()
	in := bufio.NewReaderSize(f, 64<<10)
	head, _ := in.Peek(6)
	var tarred io.Reader
	switch {
	case bytes.HasPrefix(head, []byte("PK\x03\x04")):
		z, err := zip.OpenReader(archive)
		if err != nil {
			return out, ErrFormat
		}
		defer z.Close()
		for _, entry := range z.File {
			if part, _ := partOf(entry.Name); part == "" {
				continue
			}
			r, err := entry.Open()
			if err != nil {
				return out, ErrFormat
			}
			err = keep(entry.Name, r)
			r.Close()
			if err != nil {
				return out, err
			}
		}
	case bytes.HasPrefix(head, []byte{0x1f, 0x8b}):
		if tarred, err = gzip.NewReader(in); err != nil {
			return out, ErrFormat
		}
	case bytes.HasPrefix(head, []byte("BZh")):
		tarred = bzip2.NewReader(in)
	case bytes.HasPrefix(head, []byte("\xfd7zXZ\x00")):
		if tarred, err = xz.NewReader(in); err != nil {
			return out, ErrFormat
		}
	default:
		tarred = in
	}
	if tarred != nil {
		// Skipped files (sounds, pictures) are unpacked too: bound them all.
		counted := &io.LimitedReader{R: tarred, N: 2 * maxUnpacked}
		t := tar.NewReader(counted)
		for {
			h, err := t.Next()
			if errors.Is(err, io.EOF) {
				break
			}
			if err != nil {
				if counted.N <= 0 {
					return out, ErrTooLarge
				}
				return out, ErrFormat
			}
			if h.Typeflag == tar.TypeReg {
				if err := keep(h.Name, t); err != nil {
					return out, err
				}
			}
		}
	}
	if out.ifo == "" || out.idx == "" || out.dict == "" {
		return out, ErrFormat
	}
	return out, nil
}

// damaged says a read failure is the archive's, unless it's the disk's.
func damaged(err error) error {
	var disk *os.PathError
	if errors.As(err, &disk) {
		return err
	}
	return ErrFormat
}

// readInfo reads a dictionary's .ifo: "key=value" lines after a first line
// naming the format.
func readInfo(file string) (map[string]string, error) {
	data, err := os.ReadFile(file)
	if err != nil {
		return nil, err
	}
	data = bytes.TrimPrefix(data, []byte("\xef\xbb\xbf"))
	if len(data) > 1<<20 || !bytes.HasPrefix(data, []byte("StarDict's dict ifo file")) {
		return nil, ErrFormat
	}
	info := map[string]string{}
	for line := range strings.Lines(string(data)) {
		if key, value, ok := strings.Cut(strings.TrimSpace(line), "="); ok {
			info[strings.TrimSpace(key)] = strings.TrimSpace(value)
		}
	}
	return info, nil
}

// eachEntry reads a StarDict's words with their text, in the file's order,
// then its other spellings, each with the number of the word it stands for.
func (s source) eachEntry(info map[string]string, entry func(word, body string) error, synonym func(word string, of int) error) error {
	offsetSize := 4
	if bits := info["idxoffsetbits"]; bits == "64" {
		offsetSize = 8
	} else if bits != "" && bits != "32" {
		return ErrFormat
	}
	dict, err := os.Open(s.dict)
	if err != nil {
		return err
	}
	defer dict.Close()
	size, err := dict.Seek(0, io.SeekEnd)
	if err != nil {
		return err
	}
	read := func(file string, tail int, each func(word string, tail []byte) error) error {
		f, err := os.Open(file)
		if err != nil {
			return err
		}
		defer f.Close()
		r := bufio.NewReaderSize(f, 256<<10)
		rest := make([]byte, tail)
		for {
			word, err := r.ReadSlice(0)
			if errors.Is(err, io.EOF) && len(word) == 0 {
				return nil
			}
			if err != nil {
				return ErrFormat // cut off, or a "word" longer than the buffer
			}
			text := strings.ToValidUTF8(string(word[:len(word)-1]), "")
			if _, err := io.ReadFull(r, rest); err != nil {
				return ErrFormat
			}
			if err := each(strings.TrimSpace(text), rest); err != nil {
				return err
			}
		}
	}
	types := info["sametypesequence"]
	var buf []byte
	err = read(s.idx, offsetSize+4, func(word string, tail []byte) error {
		var offset uint64
		if offsetSize == 8 {
			offset = binary.BigEndian.Uint64(tail)
		} else {
			offset = uint64(binary.BigEndian.Uint32(tail))
		}
		length := uint64(binary.BigEndian.Uint32(tail[offsetSize:]))
		if offset > uint64(size) || length > uint64(size)-offset {
			return ErrFormat
		}
		// An entry can be long, but none is worth reading past a few MB.
		length = min(length, 4<<20)
		if uint64(cap(buf)) < length {
			buf = make([]byte, length)
		}
		buf = buf[:length]
		if _, err := dict.ReadAt(buf, int64(offset)); err != nil && !errors.Is(err, io.EOF) {
			return err
		}
		return entry(word, entryText(buf, types))
	})
	if err != nil || s.syn == "" {
		return err
	}
	return read(s.syn, 4, func(word string, tail []byte) error {
		return synonym(word, int(binary.BigEndian.Uint32(tail)))
	})
}

// entryText is an entry's data as plain text. types is the dictionary's
// sametypesequence; without one, each piece of the data starts with its type.
func entryText(data []byte, types string) string {
	var parts []string
	take := func(kind byte, last bool) {
		var piece []byte
		if kind >= 'A' && kind <= 'Z' { // pictures, sounds: a size, then the data
			if last || len(data) < 4 {
				data = nil
			} else {
				data = data[4+min(uint64(binary.BigEndian.Uint32(data)), uint64(len(data)-4)):]
			}
			return
		}
		if end := bytes.IndexByte(data, 0); end >= 0 && !last {
			piece, data = data[:end], data[end+1:]
		} else {
			piece, data = bytes.TrimRight(data, "\x00"), nil
		}
		text := strings.ToValidUTF8(string(piece), "")
		switch kind {
		case 'm', 'l', 'w':
			text = plainText(text)
		case 'g', 'h', 'x', 'k':
			text = markupText(text)
		case 't', 'y':
			if text = plainText(text); text != "" {
				text = "/" + strings.Trim(text, "/[]") + "/"
			}
		default: // 'r' lists files; 'n' is WordNet's own data
			return
		}
		if text != "" {
			parts = append(parts, text)
		}
	}
	if types != "" {
		for i := 0; i < len(types); i++ {
			take(types[i], i == len(types)-1)
		}
	} else {
		for len(data) > 0 {
			kind := data[0]
			data = data[1:]
			take(kind, false)
		}
	}
	text := strings.Join(parts, "\n")
	if utf8.RuneCountInString(text) > maxEntryRunes {
		text = string([]rune(text)[:maxEntryRunes]) + "…"
	}
	return text
}

var (
	unseen     = regexp.MustCompile(`(?is)<(script|style)\b.*?</(script|style)\s*>|<!--.*?-->|<k>.*?</k>`)
	listItem   = regexp.MustCompile(`(?i)<li\b[^>]*>`)
	lineEnd    = regexp.MustCompile(`(?i)<br\b[^>]*>|</?(p|div|li|tr|dt|dd|dl|ul|ol|table|blockquote|h[1-6]|def|ar)\b[^>]*>`)
	tag        = regexp.MustCompile(`</?[A-Za-z][^<>]*>`)
	spaces     = regexp.MustCompile(`[ \t\x{a0}]+`)
	blankLines = regexp.MustCompile(`\n{3,}`)
)

// markupText is what HTML, Pango or XDXF markup says, without the markup.
func markupText(s string) string {
	s = unseen.ReplaceAllString(s, "")
	s = listItem.ReplaceAllString(s, "\n• ")
	s = lineEnd.ReplaceAllString(s, "\n")
	s = html.UnescapeString(tag.ReplaceAllString(s, ""))
	s = plainText(s)
	return strings.ReplaceAll(strings.ReplaceAll(s, "\n\n", "\n"), "•\n", "• ")
}

func plainText(s string) string {
	s = strings.NewReplacer("\r\n", "\n", "\r", "\n").Replace(s)
	lines := strings.Split(s, "\n")
	for i, line := range lines {
		lines[i] = strings.TrimSpace(spaces.ReplaceAllString(line, " "))
	}
	return strings.TrimSpace(blankLines.ReplaceAllString(strings.Join(lines, "\n"), "\n\n"))
}

func infoName(info map[string]string) string {
	name := strings.Join(strings.Fields(strings.ToValidUTF8(html.UnescapeString(info["bookname"]), "")), " ")
	if r := []rune(name); len(r) > 80 {
		name = strings.TrimSpace(string(r[:80]))
	}
	return name
}
