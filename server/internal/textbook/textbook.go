// Package textbook turns plain text, Markdown and web pages into EPUBs with chapters
// (backlog B11.5), so they open with the usual type settings, contents and highlights.
//
// The desktop has the same rules in desktop/core/src/textbook. design/text-books.json
// has cases both must answer alike. The same file always gives the same EPUB, because
// readers' places and highlights point into it.
package textbook

import (
	"bytes"
	"encoding/base64"
	"errors"
	"net/url"
	"path"
	"regexp"
	"strconv"
	"strings"
	"unicode/utf16"
	"unicode/utf8"

	"golang.org/x/net/html"
	"golang.org/x/net/html/charset"
	"golang.org/x/text/encoding/charmap"
)

// Version changes when the EPUBs made from the same file change.
const Version = 1

// MaxBytes is the largest file read.
const MaxBytes = 32 << 20

var (
	ErrEmpty    = errors.New("the file has no text")
	ErrTooLarge = errors.New("the text is larger than 32 MB")
)

// Kinds of file, by extension.
const (
	Text     = "txt"
	Markdown = "md"
	HTML     = "html"
)

// KindOf is the kind of a file, or "".
func KindOf(name string) string {
	switch strings.ToLower(path.Ext(name)) {
	case ".txt", ".text":
		return Text
	case ".md", ".markdown":
		return Markdown
	case ".html", ".htm", ".xhtml":
		return HTML
	}
	return ""
}

// Book is a text's chapters.
type Book struct {
	Title    string
	Author   string
	Language string
	Chapters []Chapter
	Images   []Image
}

// Chapter is one file of the EPUB. One without a title goes on from the one before,
// which was too long for a single file.
type Chapter struct {
	Title string
	HTML  string // the body, as XHTML
}

// Image is a picture in the text.
type Image struct {
	Name string // images/1.png
	Type string
	Data []byte
}

// Load reads a picture the text names by a path relative to its own folder.
type Load func(name string) ([]byte, error)

// block is a paragraph, heading, list, table and so on, as XHTML.
type block struct {
	html  string
	level int    // of a heading
	text  string // of a heading
}

// Read reads a file. name is its file name.
func Read(name string, data []byte, load Load) (*Book, error) {
	if len(data) > MaxBytes {
		return nil, ErrTooLarge
	}
	kind := KindOf(name)
	b := &Book{}
	var blocks []block
	level := 0 // of the headings that start chapters; 0 finds it
	switch kind {
	case Text:
		blocks = b.plain(decode(data))
		level = 1
	case Markdown:
		src := b.frontMatter(decode(data))
		blocks = b.page(markdownHTML(src), load)
	case HTML:
		blocks = b.page(decodeHTML(data), load)
	default:
		return nil, errors.New("not a text, Markdown or HTML file")
	}
	if len(blocks) == 0 {
		return nil, ErrEmpty
	}
	if b.Title == "" && kind != Text {
		for _, bl := range blocks {
			if bl.level > 0 {
				if bl.level == 1 {
					b.Title = bl.text
				}
				break
			}
		}
	}
	if b.Title == "" {
		b.Title = strings.TrimSpace(strings.ReplaceAll(strings.TrimSuffix(name, path.Ext(name)), "_", " "))
	}
	b.split(blocks, level)
	return b, nil
}

// decode reads text as UTF-8 or UTF-16, or as Windows-1252 when it is neither.
func decode(data []byte) string {
	var s string
	switch {
	case bytes.HasPrefix(data, []byte{0xFF, 0xFE}), bytes.HasPrefix(data, []byte{0xFE, 0xFF}):
		big := data[0] == 0xFE
		units := make([]uint16, 0, len(data)/2)
		for i := 2; i+1 < len(data); i += 2 {
			if big {
				units = append(units, uint16(data[i])<<8|uint16(data[i+1]))
			} else {
				units = append(units, uint16(data[i+1])<<8|uint16(data[i]))
			}
		}
		s = string(utf16.Decode(units))
	case utf8.Valid(data):
		s = strings.TrimPrefix(string(data), "\uFEFF")
	default:
		out, _ := charmap.Windows1252.NewDecoder().Bytes(data)
		s = string(out)
	}
	return strings.ReplaceAll(strings.ReplaceAll(s, "\r\n", "\n"), "\r", "\n")
}

// decodeHTML also goes by the encoding a page names.
func decodeHTML(data []byte) string {
	if !utf8.Valid(data) && !bytes.HasPrefix(data, []byte{0xFF, 0xFE}) && !bytes.HasPrefix(data, []byte{0xFE, 0xFF}) {
		if enc, _, _ := charset.DetermineEncoding(data[:min(len(data), 1024)], ""); enc != nil {
			if out, err := enc.NewDecoder().Bytes(data); err == nil {
				return strings.ReplaceAll(strings.ReplaceAll(string(out), "\r\n", "\n"), "\r", "\n")
			}
		}
	}
	return decode(data)
}

// frontMatter takes the title and author from the --- block some Markdown starts with.
func (b *Book) frontMatter(s string) string {
	rest, ok := strings.CutPrefix(s, "---\n")
	if !ok {
		return s
	}
	head, body, ok := strings.Cut(rest, "\n---\n")
	if !ok {
		return s
	}
	for _, l := range strings.Split(head, "\n") {
		key, value, ok := strings.Cut(l, ":")
		if value = strings.Trim(strings.TrimSpace(value), `"'`); !ok || value == "" {
			continue
		}
		switch strings.ToLower(strings.TrimSpace(key)) {
		case "title":
			b.Title = value
		case "author":
			b.Author = value
		case "lang", "language":
			b.Language = value
		}
	}
	return body
}

// --- plain text ----------------------------------------------------------------------

const numberWords = `one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|(?:twenty|thirty|forty|fifty|sixty)(?:[- ](?:one|two|three|four|five|six|seven|eight|nine))?|the first|the second|the third|the last`

var (
	numbered = regexp.MustCompile(`(?i)^(?:chapter|part|book|volume|section|act|scene|canto|letter|stave|episode)\s+(?:the\s+)?(?:[0-9]{1,4}|[ivxlcdm]{1,8}|` + numberWords + `)(?:$|[\s.:,;)\]–—-].*$)`)
	named    = regexp.MustCompile(`(?i)^(?:prologue|epilogue|introduction|preface|foreword|afterword|conclusion|interlude|appendix(?:\s+[0-9a-z]{1,3})?)(?:$|[.:–—-].*$)`)
	chinese  = regexp.MustCompile(`^第\s*[0-9０-９零〇一二三四五六七八九十百千两]+\s*[章回卷节節部話话].*$`)
	bare     = regexp.MustCompile(`^(?:[0-9]{1,3}|[IVXLC]{1,7})\.?$`)
	credit   = regexp.MustCompile(`^(Title|Author|Language):\s+(.+)$`)
)

func heading(s string) bool {
	return utf8.RuneCountInString(s) <= 80 && (numbered.MatchString(s) || named.MatchString(s) || chinese.MatchString(s))
}

func (b *Book) plain(s string) []block {
	lines := strings.Split(strings.ReplaceAll(s, "\f", "\n\n"), "\n")
	full, gaps := 0, 0
	for i, l := range lines {
		if blank(l) {
			gaps++
		} else {
			full++
		}
		// Project Gutenberg's texts say what they are at the top.
		if m := credit.FindStringSubmatch(strings.TrimSpace(l)); m != nil && i < 60 {
			switch v := strings.TrimSpace(m[2]); {
			case m[1] == "Title" && b.Title == "":
				b.Title = v
			case m[1] == "Author" && b.Author == "":
				b.Author = v
			}
		}
	}
	// Without empty lines between them, each line is a paragraph.
	each := full > 20 && gaps*20 < full

	var paras [][]string
	for i := 0; i < len(lines); {
		if blank(lines[i]) {
			i++
			continue
		}
		var p []string
		for ; i < len(lines) && !blank(lines[i]); i++ {
			p = append(p, strings.TrimSpace(lines[i]))
			if each {
				i++
				break
			}
		}
		paras = append(paras, p)
	}

	isHeading := func(p []string) bool {
		return len(p) <= 2 && heading(p[0]) && (len(p) == 1 || !heading(p[1]) && utf8.RuneCountInString(p[1]) <= 60)
	}
	found, bares := 0, 0
	for _, p := range paras {
		if isHeading(p) {
			found++
		} else if len(p) == 1 && bare.MatchString(p[0]) {
			bares++
		}
	}
	// Some books number their chapters and no more.
	if found == 0 && bares >= 3 {
		isHeading = func(p []string) bool { return len(p) == 1 && bare.MatchString(p[0]) }
	}

	var out []block
	for _, p := range paras {
		if isHeading(p) {
			title := p[0]
			if len(p) == 2 {
				if strings.HasSuffix(title, ".") || strings.HasSuffix(title, ":") {
					title += " " + p[1]
				} else {
					title += ": " + p[1]
				}
			}
			out = append(out, block{html: "<h2>" + joinEscaped(p, "<br/>") + "</h2>", level: 1, text: title})
			continue
		}
		// Lines cut to a width are one paragraph; short ones are verse, or a list.
		sep := " "
		for _, l := range p[:len(p)-1] {
			if utf8.RuneCountInString(l) < 45 {
				sep = "<br/>"
				break
			}
		}
		out = append(out, block{html: "<p>" + joinEscaped(p, sep) + "</p>"})
	}
	return out
}

func joinEscaped(lines []string, sep string) string {
	out := make([]string, len(lines))
	for i, l := range lines {
		out[i] = escape(l)
	}
	return strings.Join(out, sep)
}

// escape writes text for XHTML, without the characters XML can't hold.
func escape(s string) string {
	var out strings.Builder
	for _, r := range s {
		switch {
		case r == '&':
			out.WriteString("&amp;")
		case r == '<':
			out.WriteString("&lt;")
		case r == '>':
			out.WriteString("&gt;")
		case r == '"':
			out.WriteString("&quot;")
		case r < 0x20 && r != '\t' && r != '\n', r == 0x7F, r == 0xFFFE, r == 0xFFFF:
		default:
			out.WriteRune(r)
		}
	}
	return out.String()
}

// --- web pages -----------------------------------------------------------------------

const (
	tagInline = iota + 1
	tagBlock
	tagContainer
	tagDropped
)

var tags = map[string]int{}

func init() {
	for kind, names := range map[int]string{
		tagInline:    "a em strong b i u s del ins sub sup code small mark q cite abbr kbd samp var br img ruby rt rp bdi bdo wbr",
		tagBlock:     "p h1 h2 h3 h4 h5 h6 blockquote ul ol dl pre table figure hr",
		tagContainer: "html body div section article main header footer aside center form fieldset details summary hgroup address",
		tagDropped: "head script style template noscript iframe object embed svg math canvas video audio button input select " +
			"textarea nav link meta dialog title map area",
	} {
		for _, name := range strings.Fields(names) {
			tags[name] = kind
		}
	}
}

// inside are tags kept only within the blocks they belong to.
var inside = map[string]bool{"li": true, "dt": true, "dd": true, "thead": true, "tbody": true, "tfoot": true, "tr": true, "td": true, "th": true, "caption": true, "figcaption": true}

type page struct {
	book   *Book
	load   Load
	images map[string]string // by address
	blocks []block
	line   strings.Builder // text outside any paragraph
}

// page reads a web page's text. A page that marks its main part is only that part.
func (b *Book) page(src string, load Load) []block {
	doc, err := html.Parse(strings.NewReader(src))
	if err != nil {
		return nil
	}
	var mains, articles []*html.Node
	var body *html.Node
	for n := range doc.Descendants() {
		if n.Type != html.ElementNode {
			continue
		}
		switch n.Data {
		case "html":
			if b.Language == "" {
				b.Language = attr(n, "lang")
			}
		case "title":
			if b.Title == "" && n.Parent != nil && n.Parent.Data == "head" {
				b.Title = text(n)
			}
		case "meta":
			if b.Author == "" && strings.EqualFold(attr(n, "name"), "author") {
				b.Author = strings.TrimSpace(attr(n, "content"))
			}
		case "body":
			body = n
		case "main":
			mains = append(mains, n)
		case "article":
			articles = append(articles, n)
		}
	}
	root := body
	if len(mains) == 1 {
		root = mains[0]
	} else if len(articles) == 1 {
		root = articles[0]
	}
	if root == nil {
		return nil
	}
	p := &page{book: b, load: load, images: map[string]string{}}
	p.flatten(root)
	p.flush()
	return p.blocks
}

func attr(n *html.Node, key string) string {
	for _, a := range n.Attr {
		if a.Namespace == "" && a.Key == key {
			return a.Val
		}
	}
	return ""
}

// text is what an element says, on one line.
func text(n *html.Node) string {
	var out strings.Builder
	for d := range n.Descendants() {
		if d.Type == html.TextNode {
			out.WriteString(d.Data)
		} else if d.Type == html.ElementNode && d.Data == "br" {
			out.WriteString(" ")
		}
	}
	return strings.Join(strings.Fields(out.String()), " ")
}

func (p *page) flush() {
	line := strings.TrimSpace(p.line.String())
	p.line.Reset()
	if line != "" {
		p.blocks = append(p.blocks, block{html: "<p>" + line + "</p>"})
	}
}

// flatten takes the paragraphs out of the containers around them.
func (p *page) flatten(n *html.Node) {
	for c := n.FirstChild; c != nil; c = c.NextSibling {
		if c.Type == html.TextNode {
			p.line.WriteString(escape(c.Data))
			continue
		}
		if c.Type != html.ElementNode {
			continue
		}
		switch tags[c.Data] {
		case tagDropped:
		case tagInline:
			p.render(&p.line, c)
		case tagBlock:
			p.flush()
			var out strings.Builder
			p.render(&out, c)
			b := block{html: out.String()}
			if len(c.Data) == 2 && c.Data[0] == 'h' && c.Data != "hr" {
				if b.text = text(c); b.text != "" {
					b.level = int(c.Data[1] - '0')
				} else if !strings.Contains(b.html, "<img") {
					continue
				}
			} else if c.Data == "p" && text(c) == "" && !strings.Contains(b.html, "<img") && attr(c, "id") == "" {
				continue // spacing
			}
			p.blocks = append(p.blocks, b)
		case tagContainer:
			p.flush()
			if id := attr(c, "id"); id != "" {
				p.blocks = append(p.blocks, block{html: `<div id="` + escape(id) + `"></div>`})
			}
			p.flatten(c)
			p.flush()
		default: // span, font and tags nobody knows
			p.flatten(c)
		}
	}
}

var renamed = map[string]string{"strike": "s", "tt": "code"}

func (p *page) render(out *strings.Builder, n *html.Node) {
	if n.Type == html.TextNode {
		out.WriteString(escape(n.Data))
		return
	}
	if n.Type != html.ElementNode {
		return
	}
	tag := n.Data
	if r := renamed[tag]; r != "" {
		tag = r
	}
	kind := tags[tag]
	if kind == tagDropped {
		return
	}
	if kind == tagContainer {
		tag, kind = "div", tagBlock
	}
	if tag == "img" {
		p.picture(out, n)
		return
	}
	keep := kind != 0 || inside[tag]
	if keep {
		out.WriteString("<" + tag)
		for _, key := range []string{"id", "lang", "dir", "title", "href", "colspan", "rowspan", "start"} {
			v := attr(n, key)
			if v == "" || key == "href" && (tag != "a" || !linked(v)) ||
				(key == "colspan" || key == "rowspan") && tag != "td" && tag != "th" || key == "start" && tag != "ol" {
				continue
			}
			if key == "colspan" || key == "rowspan" || key == "start" {
				if _, err := strconv.ParseUint(v, 10, 16); err != nil {
					continue
				}
			}
			out.WriteString(" " + key + `="` + escape(v) + `"`)
		}
		if tag == "br" || tag == "hr" || tag == "wbr" {
			out.WriteString("/>")
			return
		}
		out.WriteString(">")
	}
	for c := n.FirstChild; c != nil; c = c.NextSibling {
		p.render(out, c)
	}
	if keep {
		out.WriteString("</" + tag + ">")
	}
}

func linked(href string) bool {
	l := strings.ToLower(href)
	return strings.HasPrefix(l, "http://") || strings.HasPrefix(l, "https://") || strings.HasPrefix(l, "mailto:") || len(l) > 1 && l[0] == '#'
}

// picture writes an image that comes with the text, or what it shows when it doesn't.
func (p *page) picture(out *strings.Builder, n *html.Node) {
	src, alt := attr(n, "src"), strings.TrimSpace(attr(n, "alt"))
	name, seen := p.images[src]
	if !seen {
		if data := p.fetch(src); data != nil {
			if kind := imageType(data); kind != "" {
				name = "images/" + strconv.Itoa(len(p.book.Images)+1) + "." + kind
				p.book.Images = append(p.book.Images, Image{Name: name, Type: "image/" + strings.Replace(kind, "jpg", "jpeg", 1), Data: data})
			}
		}
		p.images[src] = name
	}
	if name != "" {
		out.WriteString(`<img src="` + name + `" alt="` + escape(alt) + `"/>`)
	} else if alt != "" {
		out.WriteString("[" + escape(alt) + "]")
	}
}

const maxImage = 32 << 20

func (p *page) fetch(src string) []byte {
	if rest, ok := strings.CutPrefix(src, "data:"); ok {
		head, body, ok := strings.Cut(rest, ",")
		if !ok || !strings.HasSuffix(head, ";base64") {
			return nil
		}
		data, err := base64.StdEncoding.DecodeString(strings.Join(strings.Fields(body), ""))
		if err != nil {
			return nil
		}
		return data
	}
	u, err := url.Parse(src)
	if err != nil || p.load == nil || u.Scheme != "" || u.Host != "" || u.Path == "" {
		return nil
	}
	// Only from the text's own folder and those in it.
	name := path.Clean(strings.ReplaceAll(u.Path, `\`, "/"))
	if path.IsAbs(name) || name == ".." || strings.HasPrefix(name, "../") {
		return nil
	}
	data, err := p.load(name)
	if err != nil || len(data) > maxImage {
		return nil
	}
	return data
}

func imageType(data []byte) string {
	switch {
	case bytes.HasPrefix(data, []byte{0xFF, 0xD8, 0xFF}):
		return "jpg"
	case bytes.HasPrefix(data, []byte("\x89PNG\r\n\x1a\n")):
		return "png"
	case bytes.HasPrefix(data, []byte("GIF8")):
		return "gif"
	case len(data) > 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP":
		return "webp"
	}
	return ""
}

// --- chapters ------------------------------------------------------------------------

// fileBytes is about how much one file of the EPUB holds: readers lay out a file at a time.
const fileBytes = 200 << 10

var (
	idPattern   = regexp.MustCompile(` id="([^"]*)"`)
	hrefPattern = regexp.MustCompile(` href="#([^"]*)"`)
)

// split makes chapters of the blocks: at the highest level of heading there are two or
// more of.
func (b *Book) split(blocks []block, level int) {
	if level == 0 {
		count := [7]int{}
		for _, bl := range blocks {
			count[bl.level]++
		}
		for l := 1; l <= 3; l++ {
			if count[l] >= 2 {
				level = l
				break
			}
		}
	}
	var chapters [][]block
	var now []block
	empty := func() bool { // nothing but headings so far
		for _, bl := range now {
			if bl.level == 0 && !strings.HasSuffix(bl.html, "></div>") {
				return false
			}
		}
		return true
	}
	for _, bl := range blocks {
		if bl.level > 0 && bl.level == level && !empty() {
			chapters = append(chapters, now)
			now = nil
		}
		now = append(now, bl)
	}
	chapters = append(chapters, now)

	for i, c := range chapters {
		title, run := "", 0
		for _, bl := range c {
			if bl.level == 0 {
				if strings.HasSuffix(bl.html, "></div>") {
					continue
				}
				break
			}
			run++
			if run == 2 && len(c) > 2 && len([]rune(title+bl.text)) <= 80 {
				title += " – " + bl.text
			} else {
				title = bl.text // a contents list ends with the chapter it leads to
			}
		}
		if title == "" {
			for _, bl := range c {
				if bl.level > 0 && i > 0 {
					title = bl.text
					break
				}
			}
		}
		if title == "" {
			title = b.Title
		}
		var out strings.Builder
		for _, bl := range c {
			if out.Len() > 0 && out.Len()+len(bl.html) > fileBytes {
				b.Chapters = append(b.Chapters, Chapter{Title: title, HTML: out.String()})
				title = ""
				out.Reset()
			}
			out.WriteString(bl.html + "\n")
		}
		b.Chapters = append(b.Chapters, Chapter{Title: title, HTML: out.String()})
	}

	// Links within the text may lead to another file now, and to nothing at all.
	files := map[string]int{}
	for i := range b.Chapters {
		b.Chapters[i].HTML = idPattern.ReplaceAllStringFunc(b.Chapters[i].HTML, func(m string) string {
			id := m[5 : len(m)-1]
			if _, seen := files[id]; seen || strings.ContainsAny(id, " \t\n") {
				return ""
			}
			files[id] = i
			return m
		})
	}
	for i := range b.Chapters {
		b.Chapters[i].HTML = hrefPattern.ReplaceAllStringFunc(b.Chapters[i].HTML, func(m string) string {
			id := m[8 : len(m)-1]
			to, ok := files[id]
			if !ok {
				return ""
			}
			if to == i {
				return m
			}
			return ` href="` + ChapterFile(to) + "#" + id + `"`
		})
	}
}

// ChapterFile is the name of the i-th chapter's file.
func ChapterFile(i int) string { return "c" + strconv.Itoa(i+1) + ".xhtml" }
