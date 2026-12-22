package comics

import (
	"path"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"
)

// Tagged is what a comic's ComicInfo.xml says about its place in a series, kept with
// the book so that it can be placed again when its library's kind changes.
type Tagged struct {
	Series string `json:"series,omitempty"`
	Number string `json:"number,omitempty"`
	Volume string `json:"volume,omitempty"`
	Format string `json:"format,omitempty"`
	Title  string `json:"title,omitempty"`
	// Folder is the one issue folder inside the archive, which names it better than
	// the file does.
	Folder string `json:"folder,omitempty"`
	// Rating is Calibre's, 1 to 5 (B11.6). It places nothing.
	Rating int `json:"rating,omitempty"`
}

// Tagged is the part of ComicInfo that places the comic.
func (c *ComicInfo) Tagged() Tagged {
	if c == nil {
		return Tagged{}
	}
	return Tagged{Series: c.Series, Number: strings.TrimSpace(c.Number), Volume: strings.TrimSpace(c.Volume),
		Format: strings.TrimSpace(c.Format), Title: c.Title}
}

// Place is where a comic belongs in a series, and its title (design/series-names.json).
type Place struct {
	Series string // "" for a one-off
	Volume *float64
	// Chapter is set for a manga chapter, not for a comic's issue number.
	Chapter *float64
	// Number is the place in the series: the chapter, else the volume, else the issue.
	Number *float64
	// Special is an annual, one-shot or extra, listed apart from the numbered ones.
	Special bool
	Title   string
}

var (
	// "(v02)" beside a chapter.
	volumeTag = regexp.MustCompile(`(?i)[(\[]\s*v(?:ol(?:ume)?)?\.?\s*(\d+(?:\.\d+)?)\s*[)\]]`)
	volumeAny = regexp.MustCompile(`(?i)(?:^|[\s,_-])(?:v|vol\.?|volume)\s*(\d+(?:\.\d+)?)\b`)
	// A collected volume of a western comic: "v01" or "Vol. 1", at the end or before
	// " - " and its own title.
	volumeCollected = regexp.MustCompile(`(?i)(?:^|[\s,_-])(?:v(0\d|\d\d+)|(?:vol\.?|volume)\s*(\d+))(?:$|\s+-\s)`)
	chapterManga    = regexp.MustCompile(`(?i)(?:^|[\s,_-])(?:c|ch\.?|chap\.?|chapter)\s*(\d+(?:\.\d+)?)\b`)
	chapterAny      = regexp.MustCompile(`(?i)(?:^|[\s,_-])(?:c(\d{3,}(?:\.\d+)?)|(?:ch\.?|chap\.?|chapter)\s*(\d+(?:\.\d+)?))\b`)
	numberAlone     = regexp.MustCompile(`^#?(\d+(?:\.\d+)?)$`)
	numberLast      = regexp.MustCompile(`^#?(\d+(?:\.\d+)?)\b`)
	specialNumber   = regexp.MustCompile(`(?i)(?:^|[\s,_-])sp\s?(\d+)$`)
	specialWord     = regexp.MustCompile(`(?i)(?:^|[\s,_-]+)(?:specials?|one-?\s?shot|omake|extras?|side stor(?:y|ies)|art ?book)$`)
	specialFormats  = []string{"special", "annual", "one-shot", "one shot", "oneshot", "omake", "side story", "artbook", "art book"}
	firstVolume     = regexp.MustCompile(`(?i)\s+v0*1$`)
	namedVolume     = regexp.MustCompile(`(?i)(?:\sv\d+|\(\d{4}\))$`)
)

const edges = " -,_#"

func number(s string) *float64 {
	f, err := strconv.ParseFloat(strings.TrimSpace(s), 64)
	if err != nil {
		return nil
	}
	return &f
}

func numberText(f float64) string { return strconv.FormatFloat(f, 'f', -1, 64) }

// firstGroup is the first group of m that matched.
func firstGroup(m []string) string {
	for _, g := range m[1:] {
		if g != "" {
			return g
		}
	}
	return ""
}

// folderSeries is the series a comic's folder names: "" at the top of the library.
func folderSeries(file string) string {
	dir := path.Dir(file)
	if dir == "." || dir == "/" {
		return ""
	}
	stem := ParseName(path.Base(dir)).Stem
	if at := volumeAny.FindStringIndex(stem); at != nil && at[0] > 0 {
		stem = stem[:at[0]]
	}
	return strings.Trim(stem, edges)
}

// PlaceComic places a comic by its ComicInfo, then its name, then its folder. file is
// its path in the library; part, when set, is its folder inside an archive of several.
func PlaceComic(kind, file, part string, info Tagged) Place {
	manga := kind == "manga"
	name := path.Base(file)
	if part = firstOf(part, info.Folder); part != "" {
		name = path.Base(strings.ReplaceAll(part, `\`, "/"))
		file = path.Join(strings.TrimSuffix(file, path.Ext(file)), name)
	}
	n := ParseName(name)
	p := byName(manga, name, file, n)
	hadVolume, hadChapter := p.Volume, p.Chapter

	if info.Series != "" {
		p.Series = strings.TrimSpace(info.Series)
		// A number the name gave stands when ComicInfo has none.
		volume := number(info.Volume)
		if volume != nil && *volume <= 0 {
			volume = nil
		}
		if num := number(info.Number); num != nil {
			p.Number, p.Chapter, p.Special = num, nil, false
			if manga && (volume != nil || hadChapter != nil) && !(hadVolume != nil && hadChapter == nil && *hadVolume == *num) {
				p.Chapter = num
			}
		}
		switch {
		case manga:
			if volume != nil && *volume < 1000 {
				p.Volume = volume
				if p.Number == nil {
					p.Number = volume
				}
			}
		case volume != nil && !namedVolume.MatchString(p.Series):
			if *volume >= 1000 {
				p.Series += " (" + numberText(*volume) + ")"
			} else if *volume > 1 {
				p.Series += " v" + numberText(*volume)
			}
		}
	} else if num := number(info.Number); num != nil && p.Series != "" {
		p.Number = num
		if p.Chapter != nil {
			p.Chapter = num
		}
	}
	special := slices.Contains(specialFormats, strings.ToLower(info.Format)) ||
		info.Series == "" && slices.ContainsFunc(n.editions(), func(e string) bool { return slices.Contains(specialFormats, strings.ToLower(e)) })
	if special && p.Series != "" {
		p.Special, p.Volume, p.Chapter = true, nil, nil
	}

	switch {
	case info.Series != "" && p.Number != nil:
		p.Title = numbered(info.Series, info.Number, p)
		if info.Title != "" {
			p.Title += ": " + info.Title
		}
	case info.Title != "":
		p.Title = info.Title
	}
	if p.Title == "" {
		p.Title = "Untitled"
	}
	return p
}

// editions are the tags kept in a name's title, such as "Annual".
func (n Name) editions() []string {
	var out []string
	for _, m := range tag.FindAllStringSubmatch(n.Title, -1) {
		out = append(out, m[2])
	}
	return out
}

// numbered is a title made of a series and a number: "One Piece Ch. 12".
func numbered(series, issue string, p Place) string {
	switch {
	case p.Chapter != nil:
		return series + " Ch. " + numberText(*p.Chapter)
	case p.Volume != nil:
		return series + " Vol. " + numberText(*p.Volume)
	case issue != "":
		return series + " #" + issue
	}
	return series + " #" + numberText(*p.Number)
}

func byName(manga bool, name, file string, n Name) Place {
	p := Place{Series: n.Series, Title: n.Title}
	f, issue := n.Index()
	if issue && n.Series != "" {
		p.Number = &f
	}
	stem := n.Stem

	// A special beside the series it belongs to.
	if manga {
		if m := specialNumber.FindStringSubmatchIndex(stem); m != nil {
			if series := firstOf(strings.Trim(stem[:m[0]], edges), folderSeries(file)); series != "" {
				return Place{Series: series, Special: true, Number: number(stem[m[2]:m[3]]), Title: n.Title}
			}
		}
		if m := specialWord.FindStringIndex(stem); m != nil {
			folder := folderSeries(file)
			own := strings.Trim(stem[:m[0]], edges)
			if folder != "" && (own == "" || SeriesKey(own) == SeriesKey(folder)) {
				return Place{Series: folder, Special: true, Title: n.Title}
			}
		}
	}

	// Where the volume and chapter are written.
	var volume, chapter *float64
	start, end := len(stem), 0
	mark := func(at []int) { start, end = min(start, at[0]), max(end, at[1]) }
	chapterRe := chapterAny
	if manga {
		chapterRe = chapterManga
	}
	if m := chapterRe.FindStringSubmatchIndex(stem); m != nil {
		chapter = number(firstGroup(chapterRe.FindStringSubmatch(stem)))
		mark(m)
	}
	switch {
	case manga:
		if m := volumeAny.FindStringSubmatchIndex(stem); m != nil {
			volume = number(stem[m[2]:m[3]])
			mark(m)
		} else if m := volumeTag.FindStringSubmatch(name); m != nil {
			volume = number(m[1])
			if chapter == nil {
				start, end = len(stem), len(stem)
			}
		}
	case chapter == nil:
		// With an issue number after it, it's a relaunch and part of the series' name.
		if m := volumeCollected.FindStringSubmatchIndex(stem); m != nil && (m[1] == len(stem) || !issue) {
			volume = number(firstGroup(volumeCollected.FindStringSubmatch(stem)))
			mark(m)
		}
	}
	if volume != nil || chapter != nil {
		rest := strings.TrimLeft(stem[min(end, len(stem)):], edges)
		if manga && chapter == nil {
			// "Naruto v1 003": what follows the volume is the chapter.
			if m := numberLast.FindStringSubmatch(rest); m != nil {
				chapter, rest = number(m[1]), strings.TrimLeft(rest[len(m[0]):], edges)
			}
		}
		series := strings.Trim(stem[:start], edges)
		if series == "" {
			series = folderSeries(file)
		}
		if series != "" {
			q := Place{Series: series, Volume: volume, Chapter: chapter, Number: chapter}
			if chapter == nil {
				q.Number = volume
			}
			q.Title = numbered(series, "", q)
			if rest = strings.Trim(rest, edges); rest != "" {
				q.Title += ": " + rest
			}
			return q
		}
	}

	// "012.cbz" in a folder named for its series.
	if m := numberAlone.FindStringSubmatch(stem); m != nil && !yearLike.MatchString(stem) {
		if series := folderSeries(file); series != "" {
			q := Place{Series: series, Number: number(m[1])}
			q.Title = numbered(series, "", q)
			return q
		}
	}
	return p
}

func firstOf(options ...string) string {
	for _, s := range options {
		if s != "" {
			return s
		}
	}
	return ""
}

// SeriesKey is what two names of the same series have in common. A first volume's "v1"
// is left out, since most names don't have it.
func SeriesKey(name string) string {
	name = strings.ToLower(strings.TrimSpace(name))
	name = firstVolume.ReplaceAllString(name, "")
	key := strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsNumber(r) || unicode.IsMark(r) {
			return r
		}
		return -1
	}, name)
	if key == "" {
		return name
	}
	return key
}
