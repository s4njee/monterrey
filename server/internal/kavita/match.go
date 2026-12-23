package kavita

import (
	"cmp"
	"maps"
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
	// SeriesID and Series are its series here, "" for a book on its own.
	SeriesID, Series string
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
	missing := []string{} // never null: the page counts them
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

// Difference is a file that Kavita has in one series and Cafe in another. Here is "" for a
// book that is on its own.
type Difference struct {
	Path   string `json:"path"`
	Kavita string `json:"kavita"`
	Here   string `json:"here"`
}

// Differences lists the files that the two servers group differently (backlog B13.7). A
// series there is taken to be the one here that shares the most files with it; the files
// outside such a pair are listed. A series that only has another name is the same series.
func (d *Data) Differences(matches map[string][]Book) []Difference {
	type pair struct {
		theirs int
		here   string // a series, or a book on its own
	}
	type member struct {
		pair
		Difference
	}
	files := map[pair]int{}
	named := map[pair]bool{} // called the same on both
	var members []member
	for _, c := range d.Chapters {
		s := d.Series[c.Series]
		for _, f := range c.Files {
			seen := map[pair]bool{}
			for _, b := range matches[f.Path] {
				p := pair{c.Series, "series " + b.SeriesID}
				if b.SeriesID == "" {
					p.here = "book " + b.ID
				}
				if seen[p] {
					continue
				}
				seen[p] = true
				files[p]++
				named[p] = strings.EqualFold(s.Name, b.Series)
				members = append(members, member{p, Difference{f.Path, s.Name, b.Series}})
			}
		}
	}
	pairs := slices.SortedFunc(maps.Keys(files), func(a, b pair) int {
		if n := cmp.Compare(files[b], files[a]); n != 0 {
			return n
		}
		if named[a] != named[b] {
			if named[a] {
				return -1
			}
			return 1
		}
		return cmp.Or(cmp.Compare(a.theirs, b.theirs), cmp.Compare(a.here, b.here))
	})
	same, theirs, here := map[pair]bool{}, map[int]bool{}, map[string]bool{}
	for _, p := range pairs {
		if !theirs[p.theirs] && !here[p.here] {
			same[p], theirs[p.theirs], here[p.here] = true, true, true
		}
	}
	out := []Difference{}
	for _, m := range members {
		if !same[m.pair] {
			out = append(out, m.Difference)
		}
	}
	slices.SortFunc(out, func(a, b Difference) int {
		return cmp.Or(cmp.Compare(a.Kavita, b.Kavita), cmp.Compare(a.Path, b.Path), cmp.Compare(a.Here, b.Here))
	})
	return out
}
