package comics

import (
	"path"
	"regexp"
	"strings"
)

// issueDir matches an issue folder's name, which starts with its cover date:
// "200408 Amazing Spider-Man v1 050 (Sony Pictures Edition)".
var issueDir = regexp.MustCompile(`^\d{6} `)

// Issue is one issue folder inside an archive and its pages.
type Issue struct {
	// Dir is the folder's path inside the archive, without a trailing slash, or ""
	// for pages that aren't in any issue folder.
	Dir   string
	Pages []int // indexes into Archive.Pages, in reading order
}

// Name is the issue folder's own name, without its parents.
func (i Issue) Name() string { return path.Base(strings.ReplaceAll(i.Dir, `\`, "/")) }

// Issues groups the archive's pages by the deepest issue folder above each one, in
// the order of their first pages. An archive packed from a whole series holds one
// folder per issue; most archives hold one issue, or none named by date.
func (a *Archive) Issues() []Issue {
	var out []Issue
	at := map[string]int{}
	for n, p := range a.Pages {
		dir := issueOf(p.Name)
		i, ok := at[dir]
		if !ok {
			i = len(out)
			at[dir] = i
			out = append(out, Issue{Dir: dir})
		}
		out[i].Pages = append(out[i].Pages, n)
	}
	return out
}

// issueOf is the path of the deepest issue folder holding an entry, or "". Some
// archivers write Windows separators, so both kinds count.
func issueOf(name string) string {
	end := strings.LastIndexAny(name, `/\`)
	for end > 0 {
		start := strings.LastIndexAny(name[:end], `/\`) + 1
		if issueDir.MatchString(name[start:end]) {
			return name[:end]
		}
		end = start - 1
	}
	return ""
}
