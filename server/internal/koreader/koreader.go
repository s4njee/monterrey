// Package koreader understands what KOReader sends to a progress server (backlog B12.2): the
// hash it knows a file by, and its places in an EPUB. The desktop has the same rules
// (desktop/core/src/koreader.rs), and design/koreader.json has the cases both are tested with.
package koreader

import (
	"archive/zip"
	"crypto/md5"
	"encoding/hex"
	"encoding/xml"
	"errors"
	"io"
	"net/url"
	"os"
	"path"
	"regexp"
	"strconv"
	"strings"
	"unicode"
)

// Digest is KOReader's "binary" hash of a file: the MD5 of 1024 bytes at the start and at
// 1 KB, 4 KB, 16 KB and so on, up to 1 GB.
func Digest(file string) (string, error) {
	f, err := os.Open(file)
	if err != nil {
		return "", err
	}
	defer f.Close()
	return digest(f)
}

func digest(r io.ReaderAt) (string, error) {
	sum := md5.New()
	block := make([]byte, 1024)
	for i := -1; i <= 10; i++ {
		offset := int64(0)
		if i >= 0 {
			offset = 1024 << (2 * i)
		}
		n, err := r.ReadAt(block, offset)
		sum.Write(block[:n])
		if err != nil && !errors.Is(err, io.EOF) {
			return "", err
		}
		if n == 0 {
			break
		}
	}
	return hex.EncodeToString(sum.Sum(nil)), nil
}

type step struct {
	name   string // an element's, or text()
	index  int    // among its siblings of that name, from 1
	offset int    // characters into the text
}

// Pointer is a place in an EPUB: which file of the spine, and the way to it inside.
type Pointer struct {
	Fragment int // from 1, counting every page the spine lists
	steps    []step
}

var (
	pointerPath = regexp.MustCompile(`^/body(?:\[1\])?/DocFragment(?:\[(\d{1,6})\])?(/.*|\.\d+)?$`)
	pointerStep = regexp.MustCompile(`^([A-Za-z][\w:.-]*?|text\(\))(?:\[(\d{1,6})\])?(?:\.(\d{1,9}))?$`)
	// boxes are elements KOReader's engine adds while it lays a page out.
	boxes = map[string]bool{"autoBoxing": true, "tabularBox": true, "rubyBox": true, "mathBox": true, "floatBox": true, "inlineBox": true, "pseudoElem": true}
)

// ParsePointer reads a place such as /body/DocFragment[8]/body/div/p[12]/text().45.
func ParsePointer(progress string) (Pointer, bool) {
	m := pointerPath.FindStringSubmatch(progress)
	if m == nil || len(progress) > 4096 {
		return Pointer{}, false
	}
	number := func(s string, missing int) int {
		if n, err := strconv.Atoi(s); err == nil {
			return n
		}
		return missing
	}
	p := Pointer{Fragment: number(m[1], 1)}
	if p.Fragment < 1 {
		return Pointer{}, false
	}
	if !strings.HasPrefix(m[2], "/") {
		return p, true
	}
	for i, part := range strings.Split(m[2][1:], "/") {
		s := pointerStep.FindStringSubmatch(part)
		if s == nil {
			break // as near as it can be followed
		}
		if i == 0 && s[1] == "body" || boxes[s[1]] {
			continue
		}
		p.steps = append(p.steps, step{strings.ToLower(s[1]), number(s[2], 1), number(s[3], 0)})
	}
	return p, true
}

func letters(s string) (n int) {
	for _, r := range s {
		if !unicode.IsSpace(r) {
			n++
		}
	}
	return n
}

// Progression is how far into a page's text the pointer is, from 0 to 1, counting characters
// that aren't spaces. A step that isn't there leaves it at the last one that is.
func (p Pointer) Progression(markup string) float64 {
	d := xml.NewDecoder(strings.NewReader(markup))
	d.Strict = false
	d.Entity = xml.HTMLEntity
	d.CharsetReader = func(_ string, r io.Reader) (io.Reader, error) { return r, nil }
	type element struct {
		name  string
		seen  map[string]int
		texts int
	}
	var open []element // from body
	matched, at, count := 0, 0, 0
	hidden := ""
	for {
		token, err := d.RawToken()
		if err != nil {
			break
		}
		switch t := token.(type) {
		case xml.StartElement:
			name := strings.ToLower(t.Name.Local)
			if hidden != "" {
				continue
			}
			if len(open) == 0 {
				if name == "body" {
					open = append(open, element{name: name, seen: map[string]int{}})
				}
				continue
			}
			parent := &open[len(open)-1]
			parent.seen[name]++
			if matched == len(open)-1 && matched < len(p.steps) && p.steps[matched].name == name && p.steps[matched].index == parent.seen[name] {
				matched++
				at = count
			}
			open = append(open, element{name: name, seen: map[string]int{}})
			if name == "script" || name == "style" {
				hidden = name
			}
		case xml.EndElement:
			name := strings.ToLower(t.Name.Local)
			if hidden != "" && name != hidden {
				continue
			}
			hidden = ""
			// An element left open is closed by its parent's end.
			for i := len(open) - 1; i >= 0; i-- {
				if open[i].name == name {
					open = open[:i]
					if i <= matched { // the last element on the way is behind: the next step isn't in it
						matched = len(p.steps)
					}
					break
				}
			}
		case xml.CharData:
			if hidden != "" || len(open) == 0 {
				continue
			}
			text := string(t)
			n := letters(text)
			if n == 0 {
				continue
			}
			parent := &open[len(open)-1]
			parent.texts++
			if matched == len(open)-1 && matched < len(p.steps) && p.steps[matched].name == "text()" && p.steps[matched].index == parent.texts {
				runes := []rune(text)
				at = count + letters(string(runes[:min(p.steps[matched].offset, len(runes))]))
				matched = len(p.steps) // nothing is inside a text
			}
			count += n
		}
	}
	if count == 0 {
		return 0
	}
	return float64(at) / float64(count)
}

const (
	maxPages  = 20_000
	maxMarkup = 32 << 20
)

// Place finds a pointer in an EPUB: the file's path inside it, and how far into its text.
func Place(file string, p Pointer) (href string, progression float64, err error) {
	z, err := zip.OpenReader(file)
	if err != nil {
		return "", 0, err
	}
	defer z.Close()
	read := func(name string, into any) error {
		f, err := z.Open(name)
		if err != nil {
			return err
		}
		defer f.Close()
		r := io.LimitReader(f, maxMarkup)
		if s, ok := into.(*string); ok {
			data, err := io.ReadAll(r)
			*s = string(data)
			return err
		}
		d := xml.NewDecoder(r)
		d.Strict = false
		d.CharsetReader = func(_ string, r io.Reader) (io.Reader, error) { return r, nil }
		return d.Decode(into)
	}
	var container struct {
		Roots []struct {
			Path string `xml:"full-path,attr"`
		} `xml:"rootfiles>rootfile"`
	}
	if err := read("META-INF/container.xml", &container); err != nil {
		return "", 0, err
	}
	if len(container.Roots) == 0 {
		return "", 0, errors.New("no package document")
	}
	var opf struct {
		Items []struct {
			ID   string `xml:"id,attr"`
			Href string `xml:"href,attr"`
			Type string `xml:"media-type,attr"`
		} `xml:"manifest>item"`
		Spine []struct {
			ID string `xml:"idref,attr"`
		} `xml:"spine>itemref"`
	}
	if err := read(container.Roots[0].Path, &opf); err != nil {
		return "", 0, err
	}
	pages := map[string]string{}
	for _, item := range opf.Items {
		if item.Type == "application/xhtml+xml" || item.Type == "text/html" {
			pages[item.ID] = item.Href
		}
	}
	n := 0
	for _, ref := range opf.Spine[:min(len(opf.Spine), maxPages)] {
		page, ok := pages[ref.ID]
		if !ok {
			continue
		}
		if n++; n < p.Fragment {
			continue
		}
		if decoded, err := url.PathUnescape(page); err == nil {
			page = decoded
		}
		href = path.Join(path.Dir(container.Roots[0].Path), page)
		var markup string
		if err := read(href, &markup); err != nil {
			return href, 0, nil // still the right file
		}
		return href, p.Progression(markup), nil
	}
	return "", 0, errors.New("the spine has no such page")
}
