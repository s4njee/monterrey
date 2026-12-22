package comics

import (
	"regexp"
	"strconv"
	"strings"
)

// Name is what a comic's file or folder name says about it (design/comic-names.json).
type Name struct {
	Year, Month int // cover date; Month 0 when only the year is known, Year 0 when neither
	// YearTag means the date is only a year in brackets, such as "(2016)": often the
	// series' start or the release year rather than the cover date.
	YearTag bool
	Series  string // with its volume, e.g. "Amazing Spider-Man v1"; "" for a one-off
	Number  string // issue number without leading zeros, e.g. "50", "700.4", "-1"
	Title   string // e.g. "Amazing Spider-Man v1 #50 (Sony Pictures Edition)"
	// Stem is the name without its date and tags, e.g. "Amazing Spider-Man v1 050".
	Stem string
}

// Index is the issue number as a number, for ordering a series.
func (n Name) Index() (float64, bool) {
	f, err := strconv.ParseFloat(n.Number, 64)
	return f, err == nil && n.Number != ""
}

var (
	comicExt   = regexp.MustCompile(`(?i)\.(cbz|cbr|cb7|cbt|zip|rar)$`)
	datePrefix = regexp.MustCompile(`^((?:19|20)\d\d)(\d\d)\s+(?:\*\s*)?`)
	// A tag in brackets: (…) or […], including a mismatched "[TPB}".
	tag       = regexp.MustCompile(`\s*([(\[])([^()\[\]{}]*)[)\]}]`)
	notes     = regexp.MustCompile(`(?i)\b(fc only|cover only|not yet scanned)\b`)
	coverSet  = regexp.MustCompile(`(?i)\s+\d+ of \d+ covers?$`)
	volume    = regexp.MustCompile(`(?i)\s+vol(?:ume)?\.?\s*(\d+)\b`)
	issue     = regexp.MustCompile(`^(.*?)\s+#?(-?\d+(?:\.\d+)?[a-z]?)$`)
	yearLike  = regexp.MustCompile(`^(19|20)\d\d$`)
	tagNumber = regexp.MustCompile(`^#?(\d{1,4})$`)
	// An inline date: "2019-11-27", or a strip's "19781101-19781130".
	inlineDate  = regexp.MustCompile(`[,\s]*\b((?:19|20)\d\d)-?(0[1-9]|1[0-2])-?(?:[0-2]\d|3[01])\b(?:-\d{8}\b)?`)
	releaseTag  = regexp.MustCompile(`(?i)digital|webrip|scan|empire|minutemen|dcp|novus|c2c|hybrid|-hd\b|^f$|^of \d+$|^\d+ covers?$`)
	spaceRuns   = regexp.MustCompile(`\s+`)
	volumeShort = regexp.MustCompile(`(?i)\bv(\d+)$`)
)

// ParseName reads a comic file or folder name.
func ParseName(s string) Name {
	var n Name
	s = strings.TrimSpace(comicExt.ReplaceAllString(strings.TrimSpace(s), ""))
	if m := datePrefix.FindStringSubmatch(s); m != nil {
		n.Year, _ = strconv.Atoi(m[1])
		if month, _ := strconv.Atoi(m[2]); month >= 1 && month <= 12 {
			n.Month = month
		}
		s = s[len(m[0]):]
	}

	// Tags: dates fill in a missing date, release groups and notes go, editions stay.
	var editions []string
	var numberTag string
	s = tag.ReplaceAllStringFunc(s, func(t string) string {
		m := tag.FindStringSubmatch(t)
		square, body := m[1] == "[", strings.TrimSpace(m[2])
		switch {
		case yearLike.MatchString(body):
			if n.Year == 0 {
				n.Year, _ = strconv.Atoi(body)
				n.YearTag = true
			}
		case len(body) == 8 && yearLike.MatchString(body[:4]) && isDigits(body):
			if n.Year == 0 {
				n.Year, _ = strconv.Atoi(body[:4])
				if month, _ := strconv.Atoi(body[4:6]); month >= 1 && month <= 12 {
					n.Month = month
				}
			}
		case !square && tagNumber.MatchString(body):
			numberTag = tagNumber.FindStringSubmatch(body)[1]
		case square, body == "", releaseTag.MatchString(body), strings.Contains(body, "-"):
		default:
			editions = append(editions, body)
		}
		return " "
	})
	if m := inlineDate.FindStringSubmatchIndex(s); m != nil {
		if n.Year == 0 {
			n.Year, _ = strconv.Atoi(s[m[2]:m[3]])
			n.Month, _ = strconv.Atoi(s[m[4]:m[5]])
		}
		s = s[:m[0]] + " " + s[m[1]:]
	}
	s = notes.ReplaceAllString(s, " ")
	s = strings.TrimSpace(spaceRuns.ReplaceAllString(s, " "))
	if loc := coverSet.FindStringIndex(s); loc != nil {
		s = s[:loc[0]]
		editions = append(editions, "Covers")
	}
	n.Stem = s
	s = volume.ReplaceAllString(s, " v$1")

	if m := issue.FindStringSubmatch(s); m != nil && !(yearLike.MatchString(m[2]) && !strings.HasPrefix(m[2], "0") && !volumeShort.MatchString(m[1])) {
		n.Series = strings.TrimRight(strings.TrimSpace(m[1]), " -#")
		n.Number = trimZeros(m[2])
		if n.Series == "" {
			n.Number = ""
		}
	}
	if n.Number == "" && numberTag != "" && s != "" {
		n.Series, n.Number = strings.TrimRight(s, " -,"), trimZeros(numberTag)
	}
	if n.Number != "" {
		n.Title = n.Series + " #" + n.Number
	} else {
		n.Title = s
	}
	for _, e := range editions {
		n.Title += " (" + e + ")"
	}
	return n
}

func isDigits(s string) bool {
	for _, r := range s {
		if r < '0' || r > '9' {
			return false
		}
	}
	return s != ""
}

// trimZeros writes "007" as "7", "-01" as "-1" and "000" as "0".
func trimZeros(num string) string {
	sign := ""
	if strings.HasPrefix(num, "-") {
		sign, num = "-", num[1:]
	}
	num = strings.TrimLeft(num, "0")
	if num == "" || num[0] == '.' {
		num = "0" + num
	}
	return sign + num
}

var (
	folderDay   = regexp.MustCompile(`^((?:19|20)\d\d)[.\-]?(0[1-9]|1[0-2])[.\-]?(?:[0-2]\d|3[01])\b`)
	folderMonth = regexp.MustCompile(`\b((?:19|20)\d\d) (0[1-9]|1[0-2])$`)
	folderYear  = regexp.MustCompile(`(?:[A-Za-z]|\()((?:19|20)\d\d)\)?(?:-Pt\d+)?$`)
)

// FolderDate is the date a folder's name gives the comics in it: a release day
// ("20180124", "2019.02.20 Marvel Week+"), a year and month ("CMC 2012 02"), an
// issue folder's date prefix, or a year at the end ("Part 12 (2014)").
func FolderDate(name string) (year, month int) {
	name = strings.TrimSpace(name)
	for _, re := range []*regexp.Regexp{folderDay, folderMonth, datePrefix} {
		if m := re.FindStringSubmatch(name); m != nil {
			year, _ = strconv.Atoi(m[1])
			if month, _ = strconv.Atoi(m[2]); month > 12 {
				month = 0
			}
			return year, month
		}
	}
	if m := folderYear.FindStringSubmatch(name); m != nil {
		year, _ = strconv.Atoi(m[1])
	}
	return year, 0
}
