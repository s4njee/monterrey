package library

import (
	"cmp"
	"context"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"

	"monterrey/server/internal/comics"
	"monterrey/server/internal/store"
)

// hints are the dates that comics' names and folders give, gathered as a library is
// walked, by series and issue number (see hintKey). The chronology keeps an empty
// placeholder, under its date, for each comic that was moved into Marvel/, where
// many archives' names have no date (backlog-comics C2.2).
type hints map[string][]hint

type hint struct {
	year, month int
	volume      string // "v1", or "" when the name has none
}

// add records the date a comic file's name gives it. A placeholder (an empty file)
// may take its date from its folders instead: the chronology's 2010s parts keep
// them in folders named by release day or year.
func (h hints) add(root, file string, placeholder bool) {
	n := comics.ParseName(filepath.Base(file))
	key, volume, ok := hintKey(n.Series, n.Number)
	if !ok {
		return
	}
	year, month := n.Year, n.Month
	if n.YearTag {
		year, month = 0, 0
	}
	if year == 0 && placeholder {
		for dir := filepath.Dir(file); len(dir) > len(root); dir = filepath.Dir(dir) {
			if year, month = comics.FolderDate(filepath.Base(dir)); year > 0 {
				break
			}
		}
	}
	if year > 0 {
		h[key] = append(h[key], hint{year, month, volume})
	}
}

var volumeSuffix = regexp.MustCompile(`(?i)\s+v(\d+)$`)

// hintKey matches comics across differently written names: "The Amazing
// Spider-Man v1" #50 and "Amazing Spider-Man" #050 are both "amazingspiderman#50".
// The volume is returned apart, since many names leave it out.
func hintKey(series, number string) (key, volume string, ok bool) {
	f, err := strconv.ParseFloat(number, 64)
	if series == "" || err != nil {
		return "", "", false
	}
	key, volume = seriesKey(series)
	return key + "#" + strconv.FormatFloat(f, 'f', -1, 64), volume, true
}

func seriesKey(series string) (key, volume string) {
	s := strings.ToLower(series)
	if m := volumeSuffix.FindStringSubmatchIndex(s); m != nil {
		v, _ := strconv.Atoi(s[m[2]:m[3]])
		volume, s = "v"+strconv.Itoa(v), s[:m[0]]
	}
	s = strings.TrimPrefix(s, "the ")
	return strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			return r
		}
		return -1
	}, s), volume
}

// pickHint chooses a comic's date from the hints for its series and number. With a
// year already (from a "(2016)" in its name, or an earlier hint), only a hint within
// a year of it counts, since those years are often a series' first year or a
// release year. Without one, the hints must agree within a year: the same series
// and number in several volumes can't be told apart.
func pickHint(cands []hint, volume string, year *int64) (hint, bool) {
	if volume != "" {
		if same := slices.DeleteFunc(slices.Clone(cands), func(h hint) bool { return h.volume != volume }); len(same) > 0 {
			cands = same
		}
	}
	if len(cands) == 0 {
		return hint{}, false
	}
	earlier := func(a, b hint) int { return cmp.Or(cmp.Compare(a.year, b.year), cmp.Compare(a.month, b.month)) }
	if year != nil {
		best, found := hint{}, false
		dist := func(h hint) int { return max(h.year-int(*year), int(*year)-h.year) }
		for _, h := range cands {
			if d := dist(h); d <= 1 && (!found || d < dist(best) || d == dist(best) && earlier(h, best) < 0) {
				best, found = h, true
			}
		}
		return best, found
	}
	first, last := slices.MinFunc(cands, earlier), slices.MaxFunc(cands, earlier)
	return first, last.year-first.year <= 1
}

// dateComics runs after each scan. It dates the library's comics whose own names
// don't, from the hints and then from their series' other issues, and marks copies
// of the same issue so they're listed once (backlog-comics C2.2, C2.3).
func (s *Scanner) dateComics(ctx context.Context, libraryID int64, h hints) error {
	all, err := s.Store.ComicDates(ctx, libraryID)
	if err != nil || len(all) == 0 {
		return err
	}
	before := slices.Clone(all)
	dateAll(all, h)
	if err := markDuplicates(all, func(ids []string) (map[string]int64, error) { return s.Store.PartSizes(ctx, ids) }); err != nil {
		return err
	}

	// An admin's choice between copies stands (B10.11).
	choices, err := s.Store.DuplicateChoices(ctx, libraryID)
	if err != nil {
		return err
	}
	for i := range all {
		if as, ok := choices[all[i].ID]; ok {
			all[i].DuplicateOf = as
		}
	}

	var changed []store.ComicDate
	for i, c := range all {
		if !sameDate(c, before[i]) {
			changed = append(changed, c)
		}
	}
	if len(changed) == 0 {
		return nil
	}
	return s.Store.SetComicDates(ctx, changed)
}

// dateAll dates comics from hints, then from their series.
func dateAll(all []store.ComicDate, h hints) {
	// Series dates are worked out again each time, from the issues dated otherwise.
	for i := range all {
		if c := &all[i]; c.DateSource == "series" {
			c.Year, c.Month, c.DateSource = nil, nil, ""
		}
	}
	for i := range all {
		c := &all[i]
		if c.DateSource != "" && c.DateSource != "year" && c.DateSource != "hint" || c.SeriesIndex == nil {
			continue
		}
		key, volume, ok := hintKey(c.Series, strconv.FormatFloat(*c.SeriesIndex, 'f', -1, 64))
		if !ok {
			continue
		}
		if hn, ok := pickHint(h[key], volume, c.Year); ok {
			c.Year, c.Month, c.DateSource = ptr(int64(hn.year)), nil, "hint"
			if hn.month > 0 {
				c.Month = ptr(int64(hn.month))
			}
		}
	}
	dateFromSeries(all)
}

// dateFromSeries gives an undated issue the date of its series' nearest dated issue
// before it, or else after it.
func dateFromSeries(all []store.ComicDate) {
	series := map[string][]*store.ComicDate{}
	for i := range all {
		if c := &all[i]; c.Series != "" && c.SeriesIndex != nil {
			k := strings.ToLower(c.Series)
			series[k] = append(series[k], c)
		}
	}
	for _, issues := range series {
		slices.SortStableFunc(issues, func(a, b *store.ComicDate) int { return cmp.Compare(*a.SeriesIndex, *b.SeriesIndex) })
		var dated []*store.ComicDate
		for _, c := range issues {
			if c.Year != nil {
				dated = append(dated, c)
			}
		}
		if len(dated) == 0 || len(dated) == len(issues) {
			continue
		}
		for _, c := range issues {
			if c.Year != nil || c.DateSource == "edited" {
				continue
			}
			// The last dated issue numbered at or before this one, or the first after it.
			n, _ := slices.BinarySearchFunc(dated, *c.SeriesIndex, func(d *store.ComicDate, x float64) int {
				return cmp.Compare(*d.SeriesIndex, x)
			})
			for n < len(dated) && *dated[n].SeriesIndex <= *c.SeriesIndex {
				n++
			}
			from := dated[max(n-1, 0)]
			c.Year, c.Month, c.DateSource = from.Year, from.Month, "series"
		}
	}
}

var volumeWord = regexp.MustCompile(`\bv\d+\b`)

// markDuplicates lists each issue once when a library holds it more than once, as
// when it's both in Marvel/ and the chronology: the same title, apart from its
// volume, and the same cover date. The copy with the most pages is kept, then the
// larger one; partSizes gives the sizes of issues of archives of several.
func markDuplicates(all []store.ComicDate, partSizes func(ids []string) (map[string]int64, error)) error {
	groups := map[string][]int{}
	for i := range all {
		c := &all[i]
		c.DuplicateOf = ""
		if c.Year == nil || c.DateSource == "series" {
			continue
		}
		month := int64(0)
		if c.Month != nil {
			month = *c.Month
		}
		title := strings.Map(func(r rune) rune {
			if unicode.IsLetter(r) || unicode.IsDigit(r) || r == '#' {
				return r
			}
			return -1
		}, volumeWord.ReplaceAllString(strings.ToLower(c.Title), ""))
		k := title + "|" + strconv.FormatInt(*c.Year, 10) + "|" + strconv.FormatInt(month, 10)
		groups[k] = append(groups[k], i)
	}
	var parts []string
	for _, g := range groups {
		for _, i := range g {
			if len(g) > 1 && all[i].Size == 0 {
				parts = append(parts, all[i].ID)
			}
		}
	}
	sizes, err := partSizes(parts)
	if err != nil {
		return err
	}
	size := func(c store.ComicDate) int64 { return max(c.Size, sizes[c.ID]) }
	for _, g := range groups {
		if len(g) < 2 {
			continue
		}
		keep := slices.MinFunc(g, func(a, b int) int {
			x, y := all[a], all[b]
			return cmp.Or(-cmp.Compare(x.PageCount, y.PageCount), -cmp.Compare(size(x), size(y)), cmp.Compare(x.ID, y.ID))
		})
		for _, i := range g {
			if i != keep {
				all[i].DuplicateOf = all[keep].ID
			}
		}
	}
	return nil
}

func sameDate(a, b store.ComicDate) bool {
	eq := func(x, y *int64) bool { return x == nil && y == nil || x != nil && y != nil && *x == *y }
	return eq(a.Year, b.Year) && eq(a.Month, b.Month) && a.DateSource == b.DateSource && a.DuplicateOf == b.DuplicateOf
}

func ptr[T any](v T) *T { return &v }
