// Package library scans library folders, extracts metadata and covers, and keeps
// the store in sync with the files on disk (plan E1.2).
package library

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"html"
	"io"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"unicode"

	"github.com/readium/go-toolkit/pkg/fetcher"
	"github.com/readium/go-toolkit/pkg/manifest"

	"monterrey/server/internal/comics"
	"monterrey/server/internal/convert"
	"monterrey/server/internal/rwpm"
	"monterrey/server/internal/store"
	"monterrey/server/internal/textbook"
)

// extracted is everything parsed from one file, before it is saved.
type extracted struct {
	book  store.Book
	cover []byte // original cover image bytes, nil if none
	text  []store.Passage
}

// Fingerprint identifies file content cheaply: size plus the first and last 64 KiB.
// It survives renames and moves, so a moved book keeps its id and reading state.
func Fingerprint(file string) (string, error) {
	if st, err := os.Stat(file); err == nil && st.IsDir() {
		return folderFingerprint(file)
	}
	f, err := os.Open(file)
	if err != nil {
		return "", err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return "", err
	}
	h := sha256.New()
	fmt.Fprintf(h, "%d:", st.Size())
	const chunk = 64 << 10
	if _, err := io.CopyN(h, f, chunk); err != nil && err != io.EOF {
		return "", err
	}
	if st.Size() > 2*chunk {
		if _, err := f.Seek(-chunk, io.SeekEnd); err != nil {
			return "", err
		}
		if _, err := io.Copy(h, f); err != nil {
			return "", err
		}
	}
	return hex.EncodeToString(h.Sum(nil))[:32], nil
}

var (
	tagRE    = regexp.MustCompile(`(?s)<[^>]*>`)
	scriptRE = regexp.MustCompile(`(?is)<(script|style|head)\b.*?</(script|style|head)>`)
	blockRE  = regexp.MustCompile(`(?i)</?(p|br|div|li|h[1-6])\b[^>]*>`)
	spaceRE  = regexp.MustCompile(`[ \t\r\f\v]+`)
	blankRE  = regexp.MustCompile(`\n\s*\n\s*`)
)

// PlainText is plainText for other packages.
func PlainText(s string) string { return plainText(s) }

// plainText turns an HTML fragment into readable plain text with paragraph breaks.
func plainText(s string) string {
	s = scriptRE.ReplaceAllString(s, " ")
	s = blockRE.ReplaceAllString(s, "\n")
	s = tagRE.ReplaceAllString(s, " ")
	s = html.UnescapeString(s)
	s = spaceRE.ReplaceAllString(s, " ")
	s = blankRE.ReplaceAllString(s, "\n\n")
	lines := strings.Split(s, "\n")
	for i := range lines {
		lines[i] = strings.TrimSpace(lines[i])
	}
	return strings.TrimSpace(strings.Join(lines, "\n"))
}

// countWords counts words in HTML text. CJK characters count one word each.
func countWords(htmlText string) int {
	text := tagRE.ReplaceAllString(scriptRE.ReplaceAllString(htmlText, " "), " ")
	text = html.UnescapeString(text)
	n := 0
	for _, f := range strings.Fields(text) {
		cjk := 0
		for _, r := range f {
			if unicode.Is(unicode.Han, r) || unicode.Is(unicode.Hiragana, r) || unicode.Is(unicode.Katakana, r) || unicode.Is(unicode.Hangul, r) {
				cjk++
			}
		}
		if cjk > 0 {
			n += cjk
		} else {
			n++
		}
	}
	return n
}

// SortTitle drops a leading English article: "The Age of Innocence" -> "Age of Innocence".
func SortTitle(title string) string { return store.SortTitle(title) }

func sortName(name string) string { return store.SortName(name) }

// ExtractVersion is the version of what extraction stores about a book. Bump it
// when extraction gains data; books saved by an older version are re-extracted
// on the next scan even if the file hasn't changed.
//
//	2: contents entries record where their #fragment falls inside the file.
//	3: EPUBs record their layout (fixed-layout books, F1.2).
//	4: comics are CBZ or CBR by their contents, and AVIF pages have sizes (C1.4, C1.5).
//	5: comic archives of several issues are a book per issue, and comics take their
//	   titles, numbers and cover dates from their names (C2.1, C2.2).
//	6: EPUBs and PDFs index their text for search (always so for those formats).
//	7: PDFs name their pages by the numbers they print (PR-5).
//	8: comics keep ComicInfo's credits, tags and chapters, and a direction only
//	   when the file states one (B8.5, B8.12, B8.13).
//	9: comics keep what ComicInfo says of their series, and have volumes, chapters
//	   and specials (B10.1).
//	EPUBs' 7: their subjects and everyone who made them, not only authors (B10.5).
const ExtractVersion = 5

func extractVersion(format string) int {
	switch format {
	case "cbz", "cbr", "cb7", "cbt", "images":
		return max(ExtractVersion, 9)
	case "pdf":
		return max(ExtractVersion, 7)
	case "epub":
		return max(ExtractVersion, 7)
	}
	if convert.GroupOf("x."+format) != "" { // read as an EPUB, made by a converter of its own version
		return extractVersion("epub")*100 + textbook.Version
	}
	return ExtractVersion
}

// extractEPUB reads an EPUB; quickly, it leaves out the cover and what takes reading the text:
// its words, and where the contents' fragments fall.
func extractEPUB(ctx context.Context, file string, quick bool) (*extracted, error) {
	pub, err := rwpm.Open(ctx, file)
	if err != nil {
		return nil, err
	}
	defer pub.Close()
	m := pub.Manifest.Metadata

	b := store.Book{
		Format:           "epub",
		Title:            strings.TrimSpace(m.Title()),
		Subtitle:         strings.TrimSpace(m.Subtitle()),
		Description:      plainText(m.Description),
		ReadingDirection: "ltr",
	}
	if b.Title == "" {
		b.Title = strings.TrimSuffix(path.Base(file), path.Ext(file))
	}
	b.SortTitle = SortTitle(b.Title)
	if st := strings.TrimSpace(m.SortAs()); st != "" {
		b.SortTitle = st
	}
	for _, a := range m.Authors {
		sort := strings.TrimSpace(a.SortAs())
		if sort == "" {
			sort = sortName(a.Name())
		}
		b.Authors = append(b.Authors, store.Author{Name: a.Name(), Sort: sort})
	}
	if len(b.Authors) > 0 {
		b.SortAuthor = b.Authors[0].Sort
	}
	if series := m.BelongsToSeries(); len(series) > 0 {
		b.Series = series[0].Name()
		b.SeriesIndex = series[0].Position
	} else if coll := m.BelongsToCollections(); len(coll) > 0 && coll[0].Position != nil {
		b.Series = coll[0].Name()
		b.SeriesIndex = coll[0].Position
	}
	b.Tagged = comics.Tagged{Series: b.Series}
	if b.SeriesIndex != nil {
		b.Tagged.Number = strconv.FormatFloat(*b.SeriesIndex, 'f', -1, 64)
	}
	b.Credits = epubCredits(m)
	if len(m.Languages) > 0 {
		b.Language = m.Languages[0]
	}
	if m.Published != nil {
		y := int64(m.Published.Year())
		b.Year = &y
	}
	if len(m.Publishers) > 0 {
		b.Publisher = m.Publishers[0].Name()
	}
	if m.Identifier != "" {
		b.Identifiers = append(b.Identifiers, m.Identifier)
	}
	for _, alt := range m.AltIdentifiers {
		if alt.Value != "" && alt.Value != m.Identifier {
			b.Identifiers = append(b.Identifiers, alt.Value)
		}
	}
	if m.EffectiveReadingProgression() == manifest.RTL {
		b.ReadingDirection = "rtl"
	}
	if pub.Manifest.Metadata.Layout == manifest.LayoutFixed {
		b.Layout = "fixed"
	}

	b.TOC = convertTOC(pub.Manifest.TableOfContents)
	if pl, ok := pub.Manifest.Subcollections["pageList"]; ok && len(pl) > 0 && len(pl[0].Links) > 0 {
		n := int64(len(pl[0].Links))
		b.PrintPageCount = &n
	}

	// Positions and words per reading-order item, for "N pp." and time estimates,
	// and where each element id sits in its file, for contents entries' fragments.
	byRO := pub.PositionsByReadingOrder(ctx)
	ids := map[string]map[string]float64{} // href -> id -> progression in the file
	text := passageBuilder{}
	for i, link := range pub.Manifest.ReadingOrder {
		item := store.SpineItem{Href: link.Href.String()}
		if i < len(byRO) {
			item.Positions = len(byRO[i])
		}
		b.PageCount += item.Positions
		if quick {
			b.Spine = append(b.Spine, item)
			continue
		}
		res := pub.Get(ctx, link)
		if s, rerr := fetcher.ReadResourceAsString(ctx, res); rerr == nil {
			item.Words = countWords(s)
			ids[stripFragment(item.Href)] = idProgressions(s)
			if text.hasRoom() && len(s) <= 8<<20 {
				text.add(item.Href, b.PageCount-item.Positions+1, item.Positions, rwpm.VisibleText(s))
			}
		}
		res.Close()
		b.WordCount += item.Words
		b.Spine = append(b.Spine, item)
	}

	if quick {
		return &extracted{book: b}, nil
	}
	placeFragments(b.TOC, ids)

	return &extracted{book: b, cover: epubCover(ctx, pub), text: text.items}, nil
}

// epubCredits are the people an EPUB names besides its authors, and its subjects.
func epubCredits(m manifest.Metadata) store.Credits {
	names := func(lists ...manifest.Contributors) []string {
		var out []string
		for _, list := range lists {
			for _, c := range list {
				if name := strings.TrimSpace(c.Name()); name != "" && !slices.Contains(out, name) {
					out = append(out, name)
				}
			}
		}
		return out
	}
	c := store.Credits{
		Pencillers: names(m.Artists, m.Pencilers, m.Illustrators), Inkers: names(m.Inkers), Colorists: names(m.Colorists),
		Letterers: names(m.Letterers), Editors: names(m.Editors), Translators: names(m.Translators),
	}
	for _, s := range m.Subjects {
		if name := strings.TrimSpace(s.Name()); name != "" && !slices.Contains(c.Genres, name) && len(c.Genres) < 50 {
			c.Genres = append(c.Genres, name)
		}
	}
	return c
}

var idAttr = regexp.MustCompile(`\sid\s*=\s*["']([^"']+)["']`)

// idProgressions maps each element id in an XHTML file to how far into the file
// it is (0–1). Readium spreads a file's positions evenly over its bytes, so this
// is also how far through the file's positions the element falls.
func idProgressions(doc string) map[string]float64 {
	out := map[string]float64{}
	if len(doc) == 0 {
		return out
	}
	for _, m := range idAttr.FindAllStringSubmatchIndex(doc, -1) {
		id := doc[m[2]:m[3]]
		if _, seen := out[id]; !seen {
			out[id] = float64(m[0]) / float64(len(doc))
		}
	}
	return out
}

// placeFragments sets each contents entry's progression from its #fragment.
func placeFragments(entries []store.TOCEntry, ids map[string]map[string]float64) {
	for i := range entries {
		file, fragment, ok := strings.Cut(entries[i].Href, "#")
		if ok && fragment != "" {
			if f, err := url.PathUnescape(fragment); err == nil {
				fragment = f
			}
			entries[i].Progression = ids[stripFragment(file)][fragment]
		}
		placeFragments(entries[i].Children, ids)
	}
}

func stripFragment(href string) string {
	h, _, _ := strings.Cut(href, "#")
	return strings.TrimPrefix(h, "/")
}

func convertTOC(links manifest.LinkList) []store.TOCEntry {
	var out []store.TOCEntry
	for _, l := range links {
		out = append(out, store.TOCEntry{
			Title:    strings.TrimSpace(l.Title),
			Href:     l.Href.String(),
			Children: convertTOC(l.Children),
		})
	}
	return out
}

// extractComic reads a CBZ or CBR. The format comes from the archive's contents,
// since many .cbr files are ZIPs. An archive that holds several issue folders, as
// when a whole series was packed into one file, gives one book per issue
// (backlog-comics C2.1); titles, numbers and dates come from the names (C2.2).
//
// kind is the library's, whose rules place the comic in a series, and rel its path there.
//
// Read quickly, it has no cover and its pages no sizes.
func extractComic(kind, rel, file string, quick bool) ([]*extracted, error) {
	open := comics.Open
	if quick {
		open = comics.OpenNames
	}
	a, err := open(file)
	if err != nil {
		return nil, err
	}
	defer a.Close()

	format := a.Kind.Format()
	issues := a.Issues()
	var dated []comics.Issue
	for _, is := range issues {
		if is.Dir != "" {
			dated = append(dated, is)
		}
	}
	fileName := comics.ParseName(path.Base(file))

	if len(dated) < 2 {
		name := fileName
		if len(dated) == 1 {
			name = comics.ParseName(dated[0].Name()) // the issue folder names it better
		}
		tagged := a.Info.Tagged()
		if len(dated) == 1 {
			tagged.Folder = dated[0].Name()
		}
		b := comicBook(format, name, a.Info, comics.PlaceComic(kind, rel, "", tagged))
		b.Tagged = tagged
		all := make([]int, len(a.Pages))
		for i := range all {
			all[i] = i
		}
		b.TOC = comicChapters(a)
		return []*extracted{{book: b, cover: comicPages(a, &b, all, a.CoverIndex, quick)}}, nil
	}

	out := make([]*extracted, 0, len(issues))
	for _, is := range issues {
		name := fileName
		if is.Dir != "" {
			name = comics.ParseName(is.Name())
		}
		b := comicBook(format, name, nil, comics.PlaceComic(kind, rel, is.Dir, comics.Tagged{}))
		b.Part = is.Dir
		switch {
		case a.Info.RightToLeft():
			b.ReadingDirection = "rtl"
		case a.Info.LeftToRight():
			b.ReadingDirection = "ltr"
		}
		if a.Info != nil {
			b.Language = a.Info.LanguageISO
		}
		out = append(out, &extracted{book: b, cover: comicPages(a, &b, is.Pages, 0, quick)})
	}
	return out, nil
}

// comicBook is a comic's metadata from its name, with ComicInfo.xml, when there is
// one, taking precedence.
func comicBook(format string, name comics.Name, info *comics.ComicInfo, place comics.Place) store.Book {
	// No direction unless the file states one: a Manga library or the book's
	// language decides the rest (store.Book.Direction).
	b := store.Book{Format: format, Title: place.Title, Series: place.Series, SeriesIndex: place.Number,
		Volume: place.Volume, Chapter: place.Chapter, Special: place.Special}
	if name.Year > 0 {
		y := int64(name.Year)
		b.Year, b.DateSource = &y, "name"
		if name.YearTag {
			b.DateSource = "year"
		}
		if name.Month > 0 {
			m := int64(name.Month)
			b.Month = &m
		}
	}
	if info != nil {
		b.Description = plainText(info.Summary)
		for _, w := range []string{info.Writer, info.Penciller} {
			for _, name := range strings.Split(w, ",") {
				if name = strings.TrimSpace(name); name != "" {
					b.Authors = append(b.Authors, store.Author{Name: name, Sort: sortName(name)})
				}
			}
		}
		if info.Year > 0 {
			y := int64(info.Year)
			b.Year, b.Month, b.DateSource = &y, nil, "info"
			if info.Month >= 1 && info.Month <= 12 {
				m := int64(info.Month)
				b.Month = &m
			}
		}
		b.Language = info.LanguageISO
		b.Publisher = info.Publisher
		switch {
		case info.RightToLeft():
			b.ReadingDirection = "rtl"
		case info.LeftToRight():
			b.ReadingDirection = "ltr"
		}
		b.Credits = comicCredits(info)
	}
	b.SortTitle = SortTitle(b.Title)
	if len(b.Authors) > 0 {
		b.SortAuthor = b.Authors[0].Sort
	}
	return b
}

// comicCredits are the people and tags ComicInfo lists, each a comma-separated
// list in the file.
func comicCredits(info *comics.ComicInfo) store.Credits {
	list := func(s string) []string {
		var out []string
		seen := map[string]bool{}
		for _, part := range strings.Split(s, ",") {
			part = strings.TrimSpace(part)
			if part != "" && !seen[strings.ToLower(part)] {
				seen[strings.ToLower(part)] = true
				out = append(out, part)
			}
		}
		return out
	}
	return store.Credits{
		Writers: list(info.Writer), Pencillers: list(info.Penciller), Inkers: list(info.Inker),
		Colorists: list(info.Colorist), Letterers: list(info.Letterer), CoverArtists: list(info.CoverArtist),
		Editors: list(info.Editor), Translators: list(info.Translator),
		Characters: list(info.Characters), Teams: list(info.Teams), Locations: list(info.Locations),
		StoryArcs: list(info.StoryArc), Genres: list(info.Genre), Tags: list(info.Tags),
		Imprint: strings.TrimSpace(info.Imprint), AgeRating: ageRating(info.AgeRating), Web: webLink(info.Web),
	}
}

func ageRating(s string) string {
	s = strings.TrimSpace(s)
	if strings.EqualFold(s, "Unknown") {
		return ""
	}
	return s
}

// webLink is the first http(s) address in ComicInfo's Web field (it may list several).
func webLink(s string) string {
	for _, f := range strings.Fields(strings.ReplaceAll(s, ",", " ")) {
		if u, err := url.Parse(f); err == nil && (u.Scheme == "http" || u.Scheme == "https") && u.Host != "" {
			return u.String()
		}
	}
	return ""
}

// comicChapters lists the chapters of a collected volume (B8.12): the pages
// ComicInfo bookmarks, else the folders inside the archive when the pages are
// in more than one.
func comicChapters(a *comics.Archive) []store.TOCEntry {
	var toc []store.TOCEntry
	if a.Info != nil {
		seen := map[int]bool{}
		for _, p := range a.Info.Pages {
			title := strings.TrimSpace(p.Bookmark)
			if title == "" || p.Image < 0 || p.Image >= len(a.Pages) || seen[p.Image] {
				continue
			}
			seen[p.Image] = true
			toc = append(toc, store.TOCEntry{Title: title, Href: a.Pages[p.Image].Name})
		}
		sort.SliceStable(toc, func(i, j int) bool { return pageIndex(a, toc[i].Href) < pageIndex(a, toc[j].Href) })
	}
	if len(toc) > 0 {
		return toc
	}
	folder := ""
	for i, p := range a.Pages {
		dir := path.Dir(strings.ReplaceAll(p.Name, `\`, "/"))
		if i > 0 && dir == folder {
			continue
		}
		folder = dir
		title := path.Base(dir)
		if dir == "." {
			title = "Start"
		}
		toc = append(toc, store.TOCEntry{Title: title, Href: p.Name})
	}
	if len(toc) < 2 {
		return nil
	}
	return toc
}

func pageIndex(a *comics.Archive, name string) int {
	for i, p := range a.Pages {
		if p.Name == name {
			return i
		}
	}
	return -1
}

// comicPages gives the book the archive pages at these indexes and returns the
// bytes of its cover, the cover'th of them.
func comicPages(a *comics.Archive, b *store.Book, pages []int, cover int, quick bool) []byte {
	for _, n := range pages {
		p := a.Pages[n]
		pg := store.Page{Name: p.Name, Width: p.Width, Height: p.Height, Spread: p.Spread()}
		if b.Part != "" {
			pg.Size = p.Size
		}
		b.Pages = append(b.Pages, pg)
	}
	b.PageCount = len(pages)
	if quick {
		return nil
	}
	if cover < 0 || cover >= len(pages) {
		cover = 0
	}
	rc, _, err := a.OpenPage(pages[cover])
	if err != nil {
		return nil
	}
	defer rc.Close()
	data, _ := io.ReadAll(io.LimitReader(rc, 64<<20))
	return data
}

// folderFingerprint identifies a folder of images by its pages' names and sizes
// and the start of the first, so a moved folder finds its book again.
func folderFingerprint(dir string) (string, error) {
	pages, _, err := comics.FolderImages(dir)
	if err != nil {
		return "", err
	}
	h := sha256.New()
	fmt.Fprint(h, "folder:")
	for _, name := range pages {
		st, err := os.Stat(filepath.Join(dir, name))
		if err != nil {
			return "", err
		}
		fmt.Fprintf(h, "%s:%d;", name, st.Size())
	}
	if len(pages) > 0 {
		if f, err := os.Open(filepath.Join(dir, pages[0])); err == nil {
			_, _ = io.CopyN(h, f, 64<<10)
			f.Close()
		}
	}
	return hex.EncodeToString(h.Sum(nil))[:32], nil
}

// imageFolder reports a folder that is a comic (B8.6): two images or more
// directly in it and no book files beside them. Its size is its pages', and its
// time the latest of theirs and its own.
func imageFolder(dir string) (size, mtime int64, ok bool) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return 0, 0, false
	}
	for _, e := range entries {
		if !e.IsDir() && IsBookFile(e.Name()) {
			return 0, 0, false
		}
	}
	pages, info, err := comics.FolderImages(dir)
	if err != nil || len(pages) < 2 {
		return 0, 0, false
	}
	if st, err := os.Stat(dir); err == nil {
		mtime = st.ModTime().UnixNano()
	}
	if info != "" {
		pages = append(pages, info)
	}
	for _, name := range pages {
		st, err := os.Stat(filepath.Join(dir, name))
		if err != nil {
			return 0, 0, false
		}
		size += st.Size()
		mtime = max(mtime, st.ModTime().UnixNano())
	}
	return size, mtime, size > 0
}
