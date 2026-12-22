package textbook

import (
	"regexp"
	"strconv"
	"strings"
)

// A Markdown reader for books: headings, lists, quotes, code, tables, links and
// images, as GitHub reads them in ordinary use. HTML in the text passes through to
// the HTML reader, which cleans it. The desktop has the same one
// (desktop/core/src/textbook/markdown.rs); design/text-books.json holds both to the
// same answers.

type markdown struct {
	refs map[string]string // link addresses by name
}

var (
	mdRef       = regexp.MustCompile(`^ {0,3}\[([^\]^][^\]]*)\]:\s*<?([^\s>]+)>?(?:\s+["'(].*["')])?\s*$`)
	mdATX       = regexp.MustCompile(`^ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$`)
	mdItem      = regexp.MustCompile(`^( {0,3})([-*+]|\d{1,9}[.)])( +|$)`)
	mdSetext    = regexp.MustCompile(`^ {0,3}(=+|-+)[ \t]*$`)
	mdTableRule = regexp.MustCompile(`^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$`)
	mdHTML      = regexp.MustCompile(`^ {0,3}<(?:[a-zA-Z/!?])`)
	mdTag       = regexp.MustCompile(`^(?:</?[a-zA-Z][^<>]*>|<!--.*?-->)`)
	mdAutolink  = regexp.MustCompile(`^<((?:https?|mailto):[^\s<>]*)>`)
	mdEntity    = regexp.MustCompile(`^&(?:[a-zA-Z][a-zA-Z0-9]{1,31}|#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6});`)
)

func markdownHTML(src string) string {
	lines := strings.Split(strings.ReplaceAll(src, "\t", "    "), "\n")
	md := markdown{refs: map[string]string{}}
	kept := lines[:0:0]
	fence := ""
	for _, l := range lines {
		if f := fenceOf(l); fence == "" && f != "" {
			fence = f
		} else if fence != "" && closesFence(l, fence) {
			fence = ""
		} else if fence == "" {
			if m := mdRef.FindStringSubmatch(l); m != nil {
				name := refName(m[1])
				if _, seen := md.refs[name]; !seen {
					md.refs[name] = m[2]
				}
				continue
			}
		}
		kept = append(kept, l)
	}
	return md.blocks(kept)
}

func refName(s string) string { return strings.ToLower(strings.Join(strings.Fields(s), " ")) }

func blank(s string) bool { return strings.TrimSpace(s) == "" }

func indent(s string) int { return len(s) - len(strings.TrimLeft(s, " ")) }

// fenceOf is the ``` or ~~~ that opens a code block, or "".
func fenceOf(l string) string {
	if indent(l) > 3 {
		return ""
	}
	t := strings.TrimLeft(l, " ")
	for _, c := range []string{"`", "~"} {
		n := len(t) - len(strings.TrimLeft(t, c))
		if n >= 3 && (c == "~" || !strings.Contains(t[n:], "`")) {
			return t[:n]
		}
	}
	return ""
}

func closesFence(l, fence string) bool {
	t := strings.TrimSpace(l)
	return indent(l) <= 3 && len(t) >= len(fence) && strings.Trim(t, fence[:1]) == ""
}

func isRule(l string) bool {
	if indent(l) > 3 {
		return false
	}
	t := strings.ReplaceAll(strings.TrimSpace(l), " ", "")
	return len(t) >= 3 && (strings.Trim(t, "-") == "" || strings.Trim(t, "*") == "" || strings.Trim(t, "_") == "")
}

func isQuote(l string) bool {
	return indent(l) <= 3 && strings.HasPrefix(strings.TrimLeft(l, " "), ">")
}

// interrupts reports whether a line ends the paragraph before it.
func interrupts(l string) bool {
	if fenceOf(l) != "" || mdATX.MatchString(l) || isRule(l) || isQuote(l) || mdHTML.MatchString(l) && mdTag.MatchString(strings.TrimLeft(l, " ")) {
		return true
	}
	m := mdItem.FindStringSubmatch(l)
	return m != nil && m[3] != "" && (len(m[2]) == 1 || m[2] == "1." || m[2] == "1)")
}

func (md *markdown) blocks(lines []string) string {
	var out strings.Builder
	for i := 0; i < len(lines); {
		l := lines[i]
		switch {
		case blank(l):
			i++
		case fenceOf(l) != "":
			fence, from := fenceOf(l), indent(l)
			i++
			var code []string
			for ; i < len(lines) && !closesFence(lines[i], fence); i++ {
				code = append(code, lines[i][min(from, indent(lines[i])):])
			}
			i++
			writeCode(&out, code)
		case indent(l) >= 4:
			var code []string
			for ; i < len(lines) && (blank(lines[i]) || indent(lines[i]) >= 4); i++ {
				code = append(code, lines[i][min(4, indent(lines[i])):])
			}
			for len(code) > 0 && blank(code[len(code)-1]) {
				code = code[:len(code)-1]
			}
			writeCode(&out, code)
		case mdATX.MatchString(l):
			m := mdATX.FindStringSubmatch(l)
			tag := "h" + strconv.Itoa(len(m[1]))
			out.WriteString("<" + tag + ">" + md.inline(strings.TrimSpace(m[2])) + "</" + tag + ">\n")
			i++
		case isRule(l):
			out.WriteString("<hr>\n")
			i++
		case isQuote(l):
			var in []string
			for ; i < len(lines) && !blank(lines[i]) && (isQuote(lines[i]) || !interrupts(lines[i])); i++ {
				t := lines[i]
				if isQuote(t) {
					t = strings.TrimPrefix(strings.TrimPrefix(strings.TrimLeft(t, " "), ">"), " ")
				}
				in = append(in, t)
			}
			out.WriteString("<blockquote>\n" + md.blocks(in) + "</blockquote>\n")
		case mdItem.MatchString(l):
			i = md.list(&out, lines, i)
		case mdHTML.MatchString(l) && mdTag.MatchString(strings.TrimLeft(l, " ")):
			for ; i < len(lines) && !blank(lines[i]); i++ {
				out.WriteString(lines[i] + "\n")
			}
		case strings.Contains(l, "|") && i+1 < len(lines) && strings.Contains(lines[i+1], "|") && mdTableRule.MatchString(lines[i+1]):
			i = md.table(&out, lines, i)
		default:
			var para []string
			level := 0
			for ; i < len(lines) && !blank(lines[i]); i++ {
				if len(para) > 0 {
					if m := mdSetext.FindStringSubmatch(lines[i]); m != nil {
						level = 1
						if m[1][0] == '-' {
							level = 2
						}
						i++
						break
					}
					if interrupts(lines[i]) {
						break
					}
				}
				para = append(para, strings.TrimLeft(lines[i], " "))
			}
			tag := "p"
			if level > 0 {
				tag = "h" + strconv.Itoa(level)
			}
			out.WriteString("<" + tag + ">" + md.inline(strings.TrimRight(strings.Join(para, "\n"), " ")) + "</" + tag + ">\n")
		}
	}
	return out.String()
}

func writeCode(out *strings.Builder, code []string) {
	out.WriteString("<pre><code>" + escape(strings.Join(code, "\n")) + "</code></pre>\n")
}

// list writes the list that starts at line i and returns the line after it.
func (md *markdown) list(out *strings.Builder, lines []string, i int) int {
	first := mdItem.FindStringSubmatch(lines[i])
	kind := first[2][len(first[2])-1:]
	ordered := len(first[2]) > 1
	loose := false
	var items [][]string
	for i < len(lines) {
		m := mdItem.FindStringSubmatch(lines[i])
		if m == nil || m[2][len(m[2])-1:] != kind || (len(m[2]) > 1) != ordered || isRule(lines[i]) {
			break
		}
		width := len(m[0])
		if n := len(m[3]); n == 0 || n > 4 {
			width = len(m[1]) + len(m[2]) + 1
		}
		item := []string{lines[i][min(width, len(lines[i])):]}
		gap := false
		for i++; i < len(lines); i++ {
			l := lines[i]
			if blank(l) {
				gap = true
				item = append(item, "")
				continue
			}
			if indent(l) >= width {
				loose = loose || gap && !nested(item)
				gap = false
				item = append(item, l[width:])
				continue
			}
			if gap || mdItem.MatchString(l) || interrupts(l) {
				break
			}
			item = append(item, l) // the paragraph goes on without its indent
		}
		for len(item) > 0 && blank(item[len(item)-1]) {
			item = item[:len(item)-1]
		}
		items = append(items, item)
		if gap && i < len(lines) {
			if n := mdItem.FindStringSubmatch(lines[i]); n != nil && n[2][len(n[2])-1:] == kind && !isRule(lines[i]) {
				loose = true
			}
		}
	}
	tag := "ul"
	if ordered {
		tag = "ol"
	}
	out.WriteString("<" + tag)
	if n, _ := strconv.Atoi(strings.TrimRight(first[2], ".)")); ordered && n != 1 {
		out.WriteString(` start="` + strconv.Itoa(n) + `"`)
	}
	out.WriteString(">\n")
	for _, item := range items {
		body := strings.TrimSuffix(md.blocks(item), "\n")
		if !loose {
			body = tight(body)
		}
		out.WriteString("<li>" + body + "</li>\n")
	}
	out.WriteString("</" + tag + ">\n")
	return i
}

// nested reports an item whose last line is part of a list inside it, so a gap there
// belongs to that one.
func nested(item []string) bool {
	for k := len(item) - 1; k > 0; k-- {
		if !blank(item[k]) {
			return indent(item[k]) > 0 || mdItem.MatchString(item[k])
		}
	}
	return false
}

// tight drops the paragraph around the text of an item in a list without gaps.
func tight(body string) string {
	if !strings.HasPrefix(body, "<p>") {
		return body
	}
	text, rest, _ := strings.Cut(strings.TrimPrefix(body, "<p>"), "</p>")
	return text + rest
}

func (md *markdown) table(out *strings.Builder, lines []string, i int) int {
	row := func(l, cell string) {
		l = strings.TrimSpace(l)
		l = strings.TrimPrefix(l, "|")
		if strings.HasSuffix(l, "|") && !strings.HasSuffix(l, `\|`) {
			l = strings.TrimSuffix(l, "|")
		}
		out.WriteString("<tr>")
		for _, c := range strings.Split(strings.ReplaceAll(l, `\|`, "\x00"), "|") {
			out.WriteString("<" + cell + ">" + md.inline(strings.TrimSpace(strings.ReplaceAll(c, "\x00", "|"))) + "</" + cell + ">")
		}
		out.WriteString("</tr>\n")
	}
	out.WriteString("<table>\n<thead>\n")
	row(lines[i], "th")
	out.WriteString("</thead>\n<tbody>\n")
	for i += 2; i < len(lines) && !blank(lines[i]) && strings.Contains(lines[i], "|"); i++ {
		row(lines[i], "td")
	}
	out.WriteString("</tbody>\n</table>\n")
	return i
}

const mdPunctuation = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"

func (md *markdown) inline(s string) string {
	var out strings.Builder
	for i := 0; i < len(s); {
		c := s[i]
		switch {
		case c == '\\' && i+1 < len(s) && strings.IndexByte(mdPunctuation, s[i+1]) >= 0:
			out.WriteString(escape(s[i+1 : i+2]))
			i += 2
		case c == '\\' && i+1 < len(s) && s[i+1] == '\n':
			out.WriteString("<br>\n")
			i += 2
		case c == ' ' && strings.HasPrefix(strings.TrimLeft(s[i:], " "), "\n"):
			n := indent(s[i:])
			if n >= 2 {
				out.WriteString("<br>")
			}
			i += n
		case c == '`':
			n := run(s, i)
			end := closeCode(s, i+n, n)
			if end < 0 {
				out.WriteString(s[i : i+n])
				i += n
				break
			}
			code := strings.ReplaceAll(s[i+n:end], "\n", " ")
			if len(code) > 2 && code[0] == ' ' && code[len(code)-1] == ' ' && !blank(code) {
				code = code[1 : len(code)-1]
			}
			out.WriteString("<code>" + escape(code) + "</code>")
			i = end + n
		case c == '<':
			if m := mdAutolink.FindStringSubmatch(s[i:]); m != nil {
				out.WriteString(`<a href="` + escape(m[1]) + `">` + escape(strings.TrimPrefix(m[1], "mailto:")) + "</a>")
				i += len(m[0])
			} else if tag := mdTag.FindString(s[i:]); tag != "" {
				out.WriteString(tag)
				i += len(tag)
			} else {
				out.WriteString("&lt;")
				i++
			}
		case c == '&':
			if e := mdEntity.FindString(s[i:]); e != "" {
				out.WriteString(e)
				i += len(e)
			} else {
				out.WriteString("&amp;")
				i++
			}
		case c == '!' && i+1 < len(s) && s[i+1] == '[':
			if text, to, end, ok := md.link(s, i+1); ok {
				out.WriteString(`<img src="` + escape(to) + `" alt="` + escape(text) + `">`)
				i = end
			} else {
				out.WriteString("!")
				i++
			}
		case c == '[':
			if text, to, end, ok := md.link(s, i); ok {
				out.WriteString(`<a href="` + escape(to) + `">` + md.inline(text) + "</a>")
				i = end
			} else {
				out.WriteString("[")
				i++
			}
		case c == '*' || c == '_' || c == '~':
			n := run(s, i)
			done := false
			for _, k := range []int{3, 2, 1} {
				if n < k || c == '~' && k != 2 || !opens(s, i, n) {
					continue
				}
				end := closing(s, i+n, c, k)
				if end < 0 {
					continue
				}
				in := md.inline(s[i+k : end])
				switch {
				case c == '~':
					in = "<del>" + in + "</del>"
				case k == 3:
					in = "<em><strong>" + in + "</strong></em>"
				case k == 2:
					in = "<strong>" + in + "</strong>"
				default:
					in = "<em>" + in + "</em>"
				}
				out.WriteString(in)
				i, done = end+k, true
				break
			}
			if !done {
				out.WriteString(s[i : i+n])
				i += n
			}
		case c >= 0x80: // part of a longer character
			out.WriteByte(c)
			i++
		default:
			out.WriteString(escape(s[i : i+1]))
			i++
		}
	}
	return out.String()
}

// run is how many times the character at i repeats.
func run(s string, i int) int {
	n := 1
	for i+n < len(s) && s[i+n] == s[i] {
		n++
	}
	return n
}

func closeCode(s string, i, n int) int {
	for i < len(s) {
		if s[i] != '`' {
			i++
			continue
		}
		if k := run(s, i); k == n {
			return i
		} else {
			i += k
		}
	}
	return -1
}

func space(c byte) bool { return c == ' ' || c == '\n' }

// word reports a byte of a word: letters, digits and anything that isn't ASCII.
func word(c byte) bool {
	return c >= 0x80 || c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
}

// opens reports whether the n marks at i can start emphasis.
func opens(s string, i, n int) bool {
	if i+n >= len(s) || space(s[i+n]) {
		return false
	}
	return s[i] != '_' || i == 0 || !word(s[i-1])
}

// closing finds the k marks that end emphasis, from i on.
func closing(s string, i int, c byte, k int) int {
	for i < len(s) {
		switch s[i] {
		case '\\':
			i += 2
		case '`':
			n := run(s, i)
			if end := closeCode(s, i+n, n); end >= 0 {
				i = end
			}
			i += n
		case c:
			n := run(s, i)
			ends := !space(s[i-1]) && (c != '_' || i+n >= len(s) || !word(s[i+n]))
			if ends && n == k {
				return i
			}
			if ends && n > k {
				return i + n - k // the inner marks close first
			}
			i += n
		default:
			i++
		}
	}
	return -1
}

// link reads a link's text and address from its [ on, and where it ends.
func (md *markdown) link(s string, i int) (text, to string, end int, ok bool) {
	depth := 0
	at := -1
	for k := i; k < len(s); k++ {
		switch s[k] {
		case '\\':
			k++
		case '[':
			depth++
		case ']':
			if depth--; depth == 0 {
				at = k
			}
		}
		if at >= 0 {
			break
		}
	}
	if at < 0 {
		return "", "", 0, false
	}
	text = s[i+1 : at]
	if at+1 < len(s) && s[at+1] == '(' {
		depth = 0
		for k := at + 1; k < len(s); k++ {
			switch s[k] {
			case '\\':
				k++
			case '(':
				depth++
			case ')':
				if depth--; depth == 0 {
					return text, address(s[at+2 : k]), k + 1, true
				}
			}
		}
		return "", "", 0, false
	}
	name, end := text, at+1
	if end < len(s) && s[end] == '[' {
		if k := strings.IndexByte(s[end:], ']'); k >= 0 {
			if inner := s[end+1 : end+k]; !blank(inner) {
				name = inner
			}
			end += k + 1
		}
	}
	to, ok = md.refs[refName(name)]
	return text, to, end, ok
}

// address is a link's address without its title.
func address(s string) string {
	s = strings.TrimSpace(s)
	if strings.HasPrefix(s, "<") {
		if k := strings.IndexByte(s, '>'); k > 0 {
			return s[1:k]
		}
	}
	if k := strings.IndexAny(s, " \n"); k > 0 {
		s = s[:k]
	}
	return s
}
