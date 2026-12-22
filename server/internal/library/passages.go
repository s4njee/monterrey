package library

import (
	"strings"
	"unicode/utf8"

	"monterrey/server/internal/rwpm"
	"monterrey/server/internal/store"
)

// Limits per book keep one large publication from overwhelming scan workers
// or SQLite. Chunks overlap so normal phrases crossing a boundary still match.
const (
	maxBookText    = 8 << 20
	maxPassages    = 12_000
	passageBytes   = 3072
	passageOverlap = 160
)

type passageBuilder struct {
	items []store.Passage
	bytes int
}

func (b *passageBuilder) hasRoom() bool { return b.bytes < maxBookText && len(b.items) < maxPassages }

// add splits normalized, space-separated text without cutting UTF-8. Chunk
// coordinates refer back to the unsplit resource for locator progression.
func (b *passageBuilder) add(href string, position, positions int, text string) {
	length := len(text)
	for start := 0; start < length && b.hasRoom(); {
		end := min(length, start+passageBytes, start+maxBookText-b.bytes)
		if end < length {
			for end > start && !utf8.RuneStart(text[end]) {
				end--
			}
			if split := strings.LastIndexByte(text[start:end], ' '); split >= (end-start)/2 && split != 0 {
				end = start + split
			}
		}
		if end <= start {
			break
		}
		chunk := text[start:end]
		b.items = append(b.items, store.Passage{
			Href: href, Position: position, Positions: positions, Body: chunk,
			Start: float64(start) / float64(length), Span: float64(end-start) / float64(length),
		})
		b.bytes += len(chunk)
		if end == length || end-start <= passageOverlap || !b.hasRoom() {
			break
		}
		next := end - passageOverlap
		for !utf8.RuneStart(text[next]) {
			next++
		}
		if space := strings.IndexByte(text[next:end], ' '); space >= 0 {
			next += space + 1
		}
		start = next
	}
}

// PagePassages splits the text of one PDF page for the search index.
func PagePassages(page int, text string) []store.Passage {
	b := passageBuilder{}
	b.add(PDFHref, page, 1, rwpm.NormalizeText(text))
	return b.items
}
