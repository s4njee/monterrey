// Package catalogs reads other servers' OPDS catalogs for this server's readers
// (backlog B13.9): an admin adds one, and only the server ever has its address, key and
// password. The rules for reading a feed are the desktop's (desktop/core/src/opds.rs);
// both run the pages in design/opds.
package catalogs

import (
	"bytes"
	"cmp"
	"encoding/json"
	"encoding/xml"
	"errors"
	"io"
	"maps"
	"net/url"
	"path"
	"slices"
	"strconv"
	"strings"

	"golang.org/x/net/html/charset"

	"monterrey/server/internal/library"
)

// Feed is one page of a catalog.
type Feed struct {
	Title string `json:"title"`
	URL   string `json:"url"`
	// Navigation are pages of the catalog to go to: shelves, libraries, series lists.
	Navigation []Link `json:"navigation"`
	// Entries are books, and series or issues that open to a page of their own.
	Entries []Entry `json:"entries"`
	// Groups are shelves shown on this page, each with a few of its books.
	Groups []Group `json:"groups,omitempty"`
	// Facets are the ways to filter or sort this page.
	Facets   []Facet `json:"facets,omitempty"`
	Next     string  `json:"next,omitempty"`
	Previous string  `json:"previous,omitempty"`
	// Search is the feed's search link: a URI template or an OpenSearch description.
	Search string  `json:"search,omitempty"`
	Total  *uint64 `json:"total,omitempty"`
}

type Link struct {
	Title  string  `json:"title"`
	Href   string  `json:"href"`
	About  string  `json:"about,omitempty"`
	Count  *uint64 `json:"count,omitempty"`
	Active bool    `json:"active,omitempty"`
}

type Group struct {
	Title string `json:"title"`
	// Href is the whole shelf's own page.
	Href       string  `json:"href,omitempty"`
	Navigation []Link  `json:"navigation"`
	Entries    []Entry `json:"entries"`
}

type Facet struct {
	Title string `json:"title"`
	Links []Link `json:"links"`
}

type Entry struct {
	ID      string   `json:"id"`
	Title   string   `json:"title"`
	Authors []string `json:"authors"`
	Summary string   `json:"summary,omitempty"`
	Cover   string   `json:"cover,omitempty"`
	// Open is a catalog page about this entry (a series' issues, a book's formats).
	Open string `json:"open,omitempty"`
	// Formats are files Cafe reads, best first, and OtherFormats labels of the rest.
	Formats      []Format `json:"formats"`
	OtherFormats []string `json:"otherFormats,omitempty"`
	Related      []Link   `json:"related,omitempty"`
	// Pages is OPDS page streaming, for reading a comic without downloading it.
	Pages *Pages `json:"pages,omitempty"`
	// Progress is how much of it was read on the other server, in percent.
	Progress *int `json:"progress,omitempty"`
	// Resume marks the book Kavita puts first to go on with.
	Resume bool `json:"resume,omitempty"`
}

type Format struct {
	Kind  string  `json:"kind"` // one of Kinds
	Href  string  `json:"href"`
	Label string  `json:"label"`
	Size  *uint64 `json:"size,omitempty"`
}

type Pages struct {
	Href  string `json:"href"`
	Count uint64 `json:"count"`
	// LastRead is the last page read on that server, as it counts them.
	LastRead *uint64 `json:"lastRead,omitempty"`
	// At is the page to go on from, counted from 0. The server works it out for its readers,
	// who can't see whose link it is.
	At *uint64 `json:"at,omitempty"`
}

// Kinds are the files Cafe takes from a catalog, best first.
var Kinds = []string{"epub", "pdf", "cbz", "cbr", "cb7", "cbt"}

var errNotFeed = errors.New("not an OPDS feed")

// parse reads an OPDS 1.x (Atom) or 2.0 (JSON) feed loaded from address.
func parse(data []byte, mime string, address *url.URL) (*Feed, error) {
	data = bytes.TrimSpace(bytes.TrimPrefix(data, []byte("\ufeff")))
	switch {
	case bytes.HasPrefix(data, []byte("{")) || strings.Contains(mime, "json"):
		return parseJSON(data, address)
	case bytes.HasPrefix(data, []byte("<")):
		return parseAtom(data, address)
	}
	return nil, errNotFeed
}

func kindOf(mime, href string) string {
	mime, _, _ = strings.Cut(mime, ";")
	mime = strings.ToLower(strings.TrimSpace(mime))
	switch mime {
	case "application/epub+zip":
		return "epub"
	case "application/pdf":
		return "pdf"
	case "application/x-cbz", "application/vnd.comicbook+zip":
		return "cbz"
	case "application/x-cbr", "application/vnd.comicbook-rar", "application/x-rar-compressed", "application/vnd.rar":
		return "cbr"
	case "application/x-cb7", "application/x-7z-compressed":
		return "cb7"
	case "application/x-cbt":
		return "cbt"
	case "application/zip", "application/octet-stream", "application/x-zip-compressed", "":
		// Generic types: go by the file name in the link.
		if u, err := url.Parse(href); err == nil {
			if ext := strings.TrimPrefix(strings.ToLower(path.Ext(u.Path)), "."); slices.Contains(Kinds, ext) {
				return ext
			}
		}
		if strings.Contains(mime, "zip") {
			return "cbz"
		}
	}
	return ""
}

// formatLabel names a file Cafe doesn't read.
func formatLabel(mime, title string) string {
	if title = strings.TrimSpace(title); title != "" {
		return title
	}
	mime, _, _ = strings.Cut(mime, ";")
	mime = strings.TrimSpace(mime)
	switch {
	case mime == "application/x-mobipocket-ebook", mime == "application/vnd.amazon.ebook":
		return "Kindle"
	case mime == "application/x-fictionbook+xml":
		return "FictionBook"
	case mime == "text/html":
		return "Web page"
	case mime == "text/plain":
		return "Plain text"
	case strings.HasPrefix(mime, "audio/"):
		return "Audiobook"
	}
	return strings.ToUpper(strings.TrimPrefix(mime[strings.LastIndexByte(mime, '/')+1:], "x-"))
}

// unescaped reads Kavita's link titles, which are file names as they'd be in an address.
func unescaped(title string) string {
	if strings.Contains(title, "%20") && !strings.Contains(title, " ") {
		if t, err := url.PathUnescape(title); err == nil {
			return t
		}
	}
	return title
}

func catalogType(mime string) bool {
	mime = strings.ToLower(mime)
	return strings.Contains(mime, "opds-catalog") || strings.HasPrefix(mime, "application/atom+xml") || strings.Contains(mime, "opds+json")
}

// resolve makes a link from a feed an absolute http(s) address, or "".
func resolve(base *url.URL, href string) string {
	href = strings.TrimSpace(href)
	if href == "" || strings.HasPrefix(href, "data:") {
		return ""
	}
	u, err := base.Parse(href)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return ""
	}
	return u.String()
}

var braces = strings.NewReplacer("%7B", "{", "%7D", "}", "%7b", "{", "%7d", "}")

// template is resolve for an address with {names} to fill in.
func template(base *url.URL, href string) string { return braces.Replace(resolve(base, href)) }

// rawLink is a link in either format.
type rawLink struct {
	rel               []string
	href, mime, title string
	length, count     *uint64
	lastRead          *uint64 // the last page read, in a page stream's link
	facet             string
	active            bool
}

func (l *rawLink) is(rels ...string) bool {
	return slices.ContainsFunc(l.rel, func(r string) bool { return slices.Contains(rels, r) })
}

const (
	relAcquire = "http://opds-spec.org/acquisition"
	relImage   = "http://opds-spec.org/image"
)

type builder struct {
	entry            Entry
	cover, thumbnail string
	formats          []ranked
	// The shelf an Atom entry is on.
	groupTitle, groupHref string
}

type ranked struct {
	Format
	sample bool
}

func (b *builder) link(base *url.URL, l rawLink) {
	href := resolve(base, l.href)
	if href == "" {
		return
	}
	switch {
	case l.is(relImage, "http://opds-spec.org/cover", "x-stanza-cover-image"):
		b.cover = cmp.Or(b.cover, href)
	case l.is(relImage+"/thumbnail", "x-stanza-cover-image-thumbnail"):
		b.thumbnail = cmp.Or(b.thumbnail, href)
	case l.is("http://vaemendis.net/opds-pse/stream"):
		if l.count == nil || *l.count == 0 {
			return
		}
		if l.lastRead != nil {
			percent := int(min(*l.lastRead, *l.count) * 100 / *l.count)
			b.entry.Progress = &percent
		}
		b.entry.Pages = &Pages{Href: braces.Replace(href), Count: *l.count, LastRead: l.lastRead}
	case l.is(relAcquire, relAcquire+"/open-access", relAcquire+"/sample", relAcquire+"/preview"):
		kind := kindOf(l.mime, href)
		if kind == "" {
			if label := formatLabel(l.mime, l.title); !slices.Contains(b.entry.OtherFormats, label) {
				b.entry.OtherFormats = append(b.entry.OtherFormats, label)
			}
			return
		}
		sample := l.is(relAcquire+"/sample", relAcquire+"/preview")
		label := cmp.Or(unescaped(strings.TrimSpace(l.title)), strings.ToUpper(kind))
		if sample {
			label += " (sample)"
		}
		b.formats = append(b.formats, ranked{Format{Kind: kind, Href: href, Label: label, Size: l.length}, sample})
	case l.is("collection", "http://opds-spec.org/group") && strings.TrimSpace(l.title) != "":
		if b.groupTitle == "" {
			b.groupTitle, b.groupHref = oneLine(l.title), href
		}
	case !catalogType(l.mime):
	case l.is("related"):
		if len(b.entry.Related) < 12 {
			b.entry.Related = append(b.entry.Related, Link{Title: strings.TrimSpace(l.title), Href: href})
		}
	case len(l.rel) == 0 || l.is("subsection", "alternate", "self", "http://opds-spec.org/sort/new", "http://opds-spec.org/sort/popular", "collection"):
		b.entry.Open = cmp.Or(b.entry.Open, href)
	}
}

func (b *builder) finish() Entry {
	e := b.entry
	e.Cover = cmp.Or(b.cover, b.thumbnail)
	flag := func(on bool) int {
		if on {
			return 1
		}
		return 0
	}
	slices.SortStableFunc(b.formats, func(x, y ranked) int {
		rank := func(f ranked) [4]int {
			text := strings.ToLower(f.Label + " " + f.Href)
			return [4]int{
				flag(f.sample), slices.Index(Kinds, f.Kind),
				flag(strings.Contains(text, "noimages") || strings.Contains(text, "no images")),
				flag(!strings.Contains(text, "epub3") && !strings.Contains(text, "epub 3")),
			}
		}
		rx, ry := rank(x), rank(y)
		return slices.Compare(rx[:], ry[:])
	})
	e.Formats = []Format{}
	for _, f := range b.formats {
		e.Formats = append(e.Formats, f.Format)
	}
	if e.Authors == nil {
		e.Authors = []string{}
	}
	e.Title = oneLine(e.Title)
	e.readMarks()
	e.Summary = tidy(e.Summary)
	return e
}

var progressMarks = []struct {
	mark    string
	percent int
}{{"⭘", 0}, {"◔", 25}, {"◑", 50}, {"◕", 75}, {"⬤", 100}}

// readMarks takes Kavita's progress out of a title: "Continue Reading from: ◑ Saga".
func (e *Entry) readMarks() {
	title := e.Title
	for _, prefix := range []string{"Continue Reading from: ", "Continue From: "} {
		if rest, ok := strings.CutPrefix(title, prefix); ok {
			title, e.Resume = rest, true
		}
	}
	for _, m := range progressMarks {
		if rest, ok := strings.CutPrefix(title, m.mark); ok {
			title = strings.TrimSpace(strings.TrimLeft(rest, "\ufe0e"))
			if e.Progress == nil { // the page stream's own count is closer than a quarter
				e.Progress = &m.percent
			}
			break
		}
	}
	e.Title = cmp.Or(title, e.Title)
}

func oneLine(s string) string { return strings.Join(strings.Fields(s), " ") }

func tidy(text string) string {
	var lines []string
	for line := range strings.Lines(text) {
		if line = oneLine(line); line != "" {
			lines = append(lines, line)
		}
	}
	return shorten(strings.Join(lines, "\n"), 2000)
}

func shorten(text string, limit int) string {
	if runes := []rune(text); len(runes) > limit {
		return string(runes[:limit]) + "…"
	}
	return text
}

// place puts an entry on the page. One without a book, a cover or an author is a place
// to go.
func place(e Entry, navigation *[]Link, entries *[]Entry) {
	book := len(e.Formats) > 0 || e.Pages != nil || e.Cover != "" || len(e.Authors) > 0
	switch {
	case e.Open != "" && !book:
		*navigation = append(*navigation, Link{Title: e.Title, Href: e.Open, About: e.Summary})
	case book || len(e.OtherFormats) > 0:
		*entries = append(*entries, e)
	}
}

func (f *Feed) place(b *builder) {
	e := b.finish()
	if b.groupTitle == "" {
		place(e, &f.Navigation, &f.Entries)
		return
	}
	i := slices.IndexFunc(f.Groups, func(g Group) bool { return g.Href == b.groupHref })
	if i < 0 {
		i = len(f.Groups)
		f.Groups = append(f.Groups, Group{Title: b.groupTitle, Href: b.groupHref, Navigation: []Link{}, Entries: []Entry{}})
	}
	place(e, &f.Groups[i].Navigation, &f.Groups[i].Entries)
}

// facet adds a filter to its group.
func (f *Feed) facet(group string, l Link) {
	if l.Href == "" || l.Title == "" {
		return
	}
	group = cmp.Or(oneLine(group), "Show")
	i := slices.IndexFunc(f.Facets, func(x Facet) bool { return x.Title == group })
	if i < 0 {
		i = len(f.Facets)
		f.Facets = append(f.Facets, Facet{Title: group})
	}
	f.Facets[i].Links = append(f.Facets[i].Links, l)
}

func newFeed(address *url.URL) *Feed {
	return &Feed{URL: address.String(), Navigation: []Link{}, Entries: []Entry{}}
}

func number(s string) *uint64 {
	n, err := strconv.ParseUint(strings.TrimSpace(s), 10, 64)
	if err != nil {
		return nil
	}
	return &n
}

// ---- OPDS 1.x -----------------------------------------------------------------------

func xmlDecoder(data []byte) *xml.Decoder {
	d := xml.NewDecoder(bytes.NewReader(data))
	d.Strict = false
	d.Entity = xml.HTMLEntity
	d.CharsetReader = charset.NewReaderLabel
	return d
}

func attributes(e xml.StartElement) map[string]string {
	out := map[string]string{}
	for _, a := range e.Attr {
		out[a.Name.Local] = a.Value
	}
	return out
}

func parseAtom(data []byte, address *url.URL) (*Feed, error) {
	d := xmlDecoder(data)
	feed := newFeed(address)
	var entry *builder
	var names []string
	// The text being read, the depth of its element, and what to do with it at the end.
	var text strings.Builder
	var done func(string)
	depth, inline := 0, false
	capture := func(f func(string)) {
		text.Reset()
		done, depth, inline = f, len(names), false
	}
	fromContent := false
	for {
		token, err := d.Token()
		if errors.Is(err, io.EOF) {
			break
		} else if err != nil {
			return nil, errNotFeed
		}
		switch t := token.(type) {
		case xml.StartElement:
			names = append(names, t.Name.Local)
			at := strings.Join(names, "/")
			if len(names) == 1 && at != "feed" {
				return nil, errNotFeed
			}
			if done != nil {
				switch t.Name.Local {
				case "p", "div", "br", "li", "tr", "h1", "h2", "h3", "h4":
					text.WriteByte('\n')
				}
				continue
			}
			switch at {
			case "feed/title":
				capture(func(s string) { feed.Title = oneLine(s) })
			case "feed/totalResults":
				capture(func(s string) { feed.Total = number(s) })
			case "feed/link":
				feed.link(address, atomLink(t))
			case "feed/entry":
				entry, fromContent = &builder{}, false
			case "feed/entry/link":
				entry.link(address, atomLink(t))
			case "feed/entry/title":
				capture(func(s string) { entry.entry.Title = s })
			case "feed/entry/id":
				capture(func(s string) { entry.entry.ID = strings.TrimSpace(s) })
			case "feed/entry/author/name":
				capture(func(s string) {
					if s = strings.TrimSpace(s); s != "" && len(entry.entry.Authors) < 10 {
						entry.entry.Authors = append(entry.entry.Authors, displayName(s))
					}
				})
			case "feed/entry/summary", "feed/entry/content":
				// The summary is preferred; the content is used when there's none.
				content := t.Name.Local == "content"
				if content && entry.entry.Summary != "" && !fromContent {
					continue
				}
				fromContent = content
				kind := attributes(t)["type"]
				capture(func(s string) {
					// Komga escapes line breaks in text it doesn't call HTML.
					if kind == "html" || kind == "text/html" || strings.Contains(s, "<br") {
						s = library.PlainText(s)
					}
					if strings.TrimSpace(s) != "" {
						entry.entry.Summary = s
					}
				})
				inline = kind == "xhtml" // where line breaks in the source are only spaces
			}
		case xml.CharData:
			if done != nil {
				s := string(t)
				if inline {
					s = strings.NewReplacer("\n", " ", "\r", " ").Replace(s)
				}
				text.WriteString(s)
			}
		case xml.EndElement:
			if done != nil && depth == len(names) {
				done(text.String())
				done = nil
			}
			if len(names) == 2 && names[1] == "entry" && entry != nil {
				feed.place(entry)
				entry = nil
			}
			if len(names) > 0 {
				names = names[:len(names)-1]
			}
		}
	}
	if d.InputOffset() == 0 {
		return nil, errNotFeed
	}
	return feed, nil
}

func atomLink(t xml.StartElement) rawLink {
	a := attributes(t)
	l := rawLink{
		href: a["href"], mime: a["type"], title: a["title"], length: number(a["length"]), count: number(a["count"]),
		lastRead: number(a["lastRead"]), facet: a["facetGroup"], active: a["activeFacet"] == "true",
	}
	if rel, ok := a["rel"]; ok {
		l.rel = []string{strings.TrimSpace(rel)}
	}
	return l
}

func (f *Feed) link(base *url.URL, l rawLink) {
	switch {
	case l.is("next"):
		f.Next = cmp.Or(f.Next, resolve(base, l.href))
	case l.is("previous", "prev"):
		f.Previous = cmp.Or(f.Previous, resolve(base, l.href))
	case l.is("http://opds-spec.org/facet"):
		f.facet(l.facet, Link{Title: oneLine(l.title), Href: resolve(base, l.href), Count: l.count, Active: l.active})
	case l.is("search"):
		atom := strings.Contains(l.mime, "atom") || strings.Contains(l.mime, "opds")
		templated := strings.Contains(l.href, "{")
		// An Atom template beats a description; either beats an unknown type.
		if (atom && templated) || (f.Search == "" && (templated || strings.Contains(l.mime, "opensearchdescription"))) {
			f.Search = template(base, l.href)
		}
	}
}

// displayName reads "Austen, Jane" as "Jane Austen", and drops dates after a name.
func displayName(name string) string {
	parts := strings.Split(name, ", ")
	if len(parts) < 2 || strings.Contains(parts[0], " ") || parts[1] == "" || (parts[1][0] >= '0' && parts[1][0] <= '9') {
		return name
	}
	return parts[1] + " " + parts[0]
}

// searchTemplate is the Atom address template of an OpenSearch description or, failing
// that, any that isn't a web page.
func searchTemplate(data []byte) string {
	d := xmlDecoder(data)
	best, found := 0, ""
	for {
		token, err := d.Token()
		if err != nil {
			return found
		}
		t, ok := token.(xml.StartElement)
		if !ok || t.Name.Local != "Url" {
			continue
		}
		a := attributes(t)
		score := 1
		switch mime := a["type"]; {
		case strings.Contains(mime, "opds-catalog"):
			score = 3
		case strings.Contains(mime, "atom"):
			score = 2
		case strings.Contains(mime, "html"):
			score = 0
		}
		if score > best && a["template"] != "" {
			best, found = score, a["template"]
		}
	}
}

// ---- OPDS 2.0 -----------------------------------------------------------------------

type jsonSection struct {
	Metadata struct {
		Title         text    `json:"title"`
		NumberOfItems *uint64 `json:"numberOfItems"`
	} `json:"metadata"`
	Links        []jsonLink        `json:"links"`
	Navigation   []jsonLink        `json:"navigation"`
	Publications []jsonPublication `json:"publications"`
}

type jsonFeed struct {
	jsonSection
	Groups []jsonSection `json:"groups"`
	Facets []jsonSection `json:"facets"`
}

type jsonPublication struct {
	Metadata struct {
		Identifier  text  `json:"identifier"`
		Title       text  `json:"title"`
		Description text  `json:"description"`
		Author      names `json:"author"`
		Contributor names `json:"contributor"`
	} `json:"metadata"`
	Links  []jsonLink `json:"links"`
	Images []struct {
		Href  text `json:"href"`
		Width size `json:"width"`
	} `json:"images"`
}

type jsonLink struct {
	Rel        rels `json:"rel"`
	Href       text `json:"href"`
	Type       text `json:"type"`
	Title      text `json:"title"`
	Properties struct {
		NumberOfItems size `json:"numberOfItems"`
		Size          size `json:"size"`
	} `json:"properties"`
}

// text is a string, or a map of languages to strings. Anything else is read as "", so
// one odd field doesn't lose the page.
type text string

func (t *text) UnmarshalJSON(data []byte) error {
	var s string
	if json.Unmarshal(data, &s) == nil {
		*t = text(strings.TrimSpace(s))
		return nil
	}
	var by map[string]text
	if json.Unmarshal(data, &by) == nil && len(by) > 0 {
		if en, ok := by["en"]; ok {
			*t = en
		} else {
			*t = by[slices.Min(slices.Collect(maps.Keys(by)))]
		}
	}
	return nil
}

type size struct{ n *uint64 }

func (s *size) UnmarshalJSON(data []byte) error {
	s.n = number(string(data))
	return nil
}

type rels []string

func (r *rels) UnmarshalJSON(data []byte) error {
	var one string
	if json.Unmarshal(data, &one) == nil {
		*r = nil
		if one != "" {
			*r = rels{one}
		}
		return nil
	}
	var many []string
	_ = json.Unmarshal(data, &many)
	*r = many
	return nil
}

// names are contributors: a name, an object with one, or a list of either.
type names []string

func (n *names) UnmarshalJSON(data []byte) error {
	var list []json.RawMessage
	if json.Unmarshal(data, &list) == nil {
		for _, item := range list {
			var more names
			_ = more.UnmarshalJSON(item)
			*n = append(*n, more...)
		}
	} else {
		var name text
		_ = json.Unmarshal(data, &name)
		var object struct {
			Name text `json:"name"`
		}
		if json.Unmarshal(data, &object) == nil {
			name = object.Name
		}
		if name != "" {
			*n = names{string(name)}
		}
	}
	*n = (*n)[:min(len(*n), 10)]
	return nil
}

func (l *jsonLink) raw() rawLink {
	return rawLink{
		rel: l.Rel, href: string(l.Href), mime: string(l.Type), title: string(l.Title),
		length: l.Properties.Size.n, count: l.Properties.NumberOfItems.n,
	}
}

func (s *jsonSection) linkTo(rel string) string {
	for _, l := range s.Links {
		if slices.Contains(l.Rel, rel) {
			return string(l.Href)
		}
	}
	return ""
}

func parseJSON(data []byte, address *url.URL) (*Feed, error) {
	var has map[string]json.RawMessage
	var in jsonFeed
	if json.Unmarshal(data, &has) != nil || json.Unmarshal(data, &in) != nil || (has["metadata"] == nil && has["publications"] == nil) {
		return nil, errNotFeed
	}
	base := address
	if self := in.linkTo("self"); self != "" {
		if u, err := address.Parse(self); err == nil {
			base = u
		}
	}
	feed := newFeed(address)
	feed.Title, feed.Total = string(in.Metadata.Title), in.Metadata.NumberOfItems
	for _, l := range in.Links {
		switch raw := l.raw(); {
		case raw.is("next"):
			feed.Next = cmp.Or(feed.Next, resolve(base, raw.href))
		case raw.is("previous", "prev"):
			feed.Previous = cmp.Or(feed.Previous, resolve(base, raw.href))
		case raw.is("search"):
			feed.Search = cmp.Or(feed.Search, template(base, raw.href))
		}
	}
	in.read(base, &feed.Navigation, &feed.Entries)
	for _, g := range in.Groups {
		group := Group{Title: oneLine(string(g.Metadata.Title)), Href: resolve(base, g.linkTo("self")), Navigation: []Link{}, Entries: []Entry{}}
		g.read(base, &group.Navigation, &group.Entries)
		if len(group.Navigation)+len(group.Entries) > 0 {
			feed.Groups = append(feed.Groups, group)
		}
	}
	for _, f := range in.Facets {
		for _, l := range f.Links {
			feed.facet(string(f.Metadata.Title), Link{
				Title: oneLine(string(l.Title)), Href: resolve(base, string(l.Href)), Count: l.Properties.NumberOfItems.n,
				Active: slices.Contains(l.Rel, "self"),
			})
		}
	}
	return feed, nil
}

func (s *jsonSection) read(base *url.URL, navigation *[]Link, entries *[]Entry) {
	for _, l := range s.Navigation {
		href := resolve(base, string(l.Href))
		if href == "" || l.Title == "" || slices.ContainsFunc(*navigation, func(n Link) bool { return n.Href == href }) {
			continue
		}
		*navigation = append(*navigation, Link{Title: string(l.Title), Href: href, Count: l.Properties.NumberOfItems.n})
	}
	for _, p := range s.Publications {
		m := p.Metadata
		b := builder{entry: Entry{ID: string(m.Identifier), Title: string(m.Title), Authors: m.Author, Summary: library.PlainText(string(m.Description))}}
		if len(m.Author) == 0 {
			b.entry.Authors = m.Contributor
		}
		for _, l := range p.Links {
			if len(l.Rel) == 0 && strings.Contains(string(l.Type), "opds-publication") {
				b.entry.Open = cmp.Or(b.entry.Open, resolve(base, string(l.Href)))
				continue
			}
			b.link(base, l.raw())
		}
		// The smallest image that isn't an icon. One without a size may be any size.
		best := uint64(0)
		for _, image := range p.Images {
			width := uint64(10_000)
			if n := image.Width.n; n != nil && *n > 0 {
				width = *n
			}
			if href := resolve(base, string(image.Href)); href != "" && width >= 120 && (best == 0 || width < best) {
				best, b.cover = width, href
			}
		}
		if b.entry.ID != "" && slices.ContainsFunc(*entries, func(e Entry) bool { return e.ID == b.entry.ID }) {
			continue
		}
		place(b.finish(), navigation, entries)
	}
}
