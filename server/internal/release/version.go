// Package release compares versions of Cafe and asks GitHub whether there's a newer one
// (backlog B1.8, B1.9).
package release

import (
	"cmp"
	"regexp"
	"strconv"
)

// Version is a release's number: 1.2.3, or 1.2.3-rc.1 for a candidate.
type Version struct {
	Major, Minor, Patch int
	Candidate           int // 0 for the release itself
}

var pattern = regexp.MustCompile(`^v?(\d{1,6})\.(\d{1,6})\.(\d{1,6})(?:-rc\.(\d{1,6}))?(?:[-+].*)?$`)

// Parse reads a version. Builds that aren't releases, such as "dev", have none.
func Parse(s string) (Version, bool) {
	m := pattern.FindStringSubmatch(s)
	if m == nil {
		return Version{}, false
	}
	n := func(i int) int { v, _ := strconv.Atoi(m[i]); return v }
	return Version{n(1), n(2), n(3), n(4)}, true
}

// Compare orders versions; candidates come before their release.
func (v Version) Compare(w Version) int {
	last := func(v Version) int {
		if v.Candidate == 0 {
			return 1 << 30
		}
		return v.Candidate
	}
	return cmp.Or(cmp.Compare(v.Major, w.Major), cmp.Compare(v.Minor, w.Minor), cmp.Compare(v.Patch, w.Patch),
		cmp.Compare(last(v), last(w)))
}

// Newer reports whether a is a newer release than b. It's false when either isn't one.
func Newer(a, b string) bool {
	v, ok := Parse(a)
	w, ok2 := Parse(b)
	return ok && ok2 && v.Compare(w) > 0
}

// TooOld reports whether a client's version is below the oldest that works. A candidate
// counts as its release, and a build that isn't a release always works.
func TooOld(version, oldest string) bool {
	v, ok := Parse(version)
	w, ok2 := Parse(oldest)
	v.Candidate, w.Candidate = 0, 0
	return ok && ok2 && v.Compare(w) < 0
}
