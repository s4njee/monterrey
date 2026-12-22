package kavita

import (
	"cmp"
	"slices"
	"strings"
)

// Book is one of Cafe's books, for matching to Kavita's files.
type Book struct {
	ID      string
	Path    string // with its library's folder
	Library int64
	Bytes   int64
	Pages   int
	Format  string
}

// Match finds the books of each of Kavita's files: several when Cafe lists an archive's
// issues apart. The two servers often see the same folder under different names, so it
// goes by how much of the end of the path agrees. It also returns the paths without a
// book. A file whose name alone agrees has to be the same size too.
func (d *Data) Match(books []Book) (map[string][]Book, []string) {
	split := func(p string) []string {
		return strings.FieldsFunc(strings.ToLower(strings.ReplaceAll(p, `\`, "/")), func(r rune) bool { return r == '/' })
	}
	type file struct {
		parts []string
		books []Book
	}
	byPath := map[string]*file{}
	byName := map[string][]*file{}
	for _, b := range books {
		f := byPath[b.Path]
		if f == nil {
			f = &file{parts: split(b.Path)}
			if len(f.parts) == 0 {
				continue
			}
			byPath[b.Path] = f
			name := f.parts[len(f.parts)-1]
			byName[name] = append(byName[name], f)
		}
		f.books = append(f.books, b)
	}
	matches := map[string][]Book{}
	var missing []string
	for _, c := range d.Chapters {
		for _, theirs := range c.Files {
			parts := split(theirs.Path)
			var best []*file
			most := 0
			if len(parts) > 0 {
				for _, f := range byName[parts[len(parts)-1]] {
					n := 0
					for n < min(len(parts), len(f.parts)) && parts[len(parts)-1-n] == f.parts[len(f.parts)-1-n] {
						n++
					}
					if n > most {
						best, most = nil, n
					}
					if n == most {
						best = append(best, f)
					}
				}
			}
			if len(best) > 1 || most == 1 {
				best = slices.DeleteFunc(best, func(f *file) bool { return theirs.Bytes == 0 || f.books[0].Bytes != theirs.Bytes })
			}
			if len(best) == 1 {
				matches[theirs.Path] = best[0].books
			} else {
				missing = append(missing, theirs.Path)
			}
		}
	}
	slices.SortFunc(missing, cmp.Compare)
	return matches, slices.Compact(missing)
}

// Part is a stretch of a chapter's pages that is one book here.
type Part struct {
	Book
	First, Pages int
}

// Parts lays a chapter's pages over its books. Pages that aren't in a book here are
// counted but left out.
func (c *Chapter) Parts(matches map[string][]Book) []Part {
	var out []Part
	at := 0
	for _, f := range c.Files {
		books := matches[f.Path]
		if len(books) <= 1 {
			pages := f.Pages
			if len(c.Files) == 1 && c.Pages > 0 {
				pages = c.Pages
			}
			if len(books) == 1 {
				out = append(out, Part{books[0], at, max(pages, 1)})
			}
			at += pages
			continue
		}
		for _, b := range books {
			out = append(out, Part{b, at, max(b.Pages, 1)})
			at += b.Pages
		}
	}
	return out
}
