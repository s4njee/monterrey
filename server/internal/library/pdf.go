package library

import (
	"context"
	"fmt"
	"math"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"

	"monterrey/server/internal/freecomics"
	"monterrey/server/internal/pdfdoc"
	"monterrey/server/internal/rwpm"
	"monterrey/server/internal/store"
)

// PDFHref names a PDF's single reading-order item. Its positions are the pages,
// so contents entries and reading positions work as they do for EPUBs, and a
// locator's position is its page number.
const PDFHref = "publication.pdf"

// extractPDF reads a PDF; quickly, it leaves out the cover and the text.
func extractPDF(ctx context.Context, file string, quick bool) (*extracted, error) {
	inspect := pdfdoc.InspectWithText
	if quick {
		inspect = pdfdoc.InspectQuickly
	}
	info, err := inspect(ctx, file)
	if err != nil {
		return nil, err
	}
	b := store.Book{
		Format:           "pdf",
		Title:            pdfTitle(info.Title, file),
		Description:      plainText(info.Subject),
		ReadingDirection: "ltr",
		PageCount:        info.Pages,
		Spine:            []store.SpineItem{{Href: PDFHref, Positions: info.Pages}},
		TOC:              pdfTOC(info.Outline, info.Pages),
	}
	// Page sizes let readers lay pages out before drawing them, as for comics.
	// A PDF page's name is its printed number (PR-5).
	for i, s := range info.Sizes {
		name := strconv.Itoa(i + 1)
		if i < len(info.Labels) {
			name = info.Labels[i]
		}
		b.Pages = append(b.Pages, store.Page{Name: name,
			Width: int(math.Round(s.Width)), Height: int(math.Round(s.Height)), Spread: s.Width > s.Height})
	}
	b.SortTitle = SortTitle(b.Title)
	for _, name := range pdfAuthors(info.Author) {
		b.Authors = append(b.Authors, store.Author{Name: name, Sort: sortName(name)})
	}
	if len(b.Authors) > 0 {
		b.SortAuthor = b.Authors[0].Sort
	}
	if st, err := os.Stat(file); err == nil {
		if year := freecomics.YearOf(filepath.Base(file), st.Size()); year > 0 {
			info.Year = year // a free comic's PDF has the date it was scanned (B9.5)
		}
	}
	if info.Year > 0 {
		y := int64(info.Year)
		b.Year = &y
	}
	text := passageBuilder{}
	for _, page := range info.Text {
		if !text.hasRoom() {
			break
		}
		text.add(PDFHref, page.Page, 1, rwpm.NormalizeText(page.Text))
	}
	return &extracted{book: b, cover: info.Cover, text: text.items}, nil
}

// pdfTOC turns the outline into contents entries. Each entry's progression puts
// it on its page (the middle of the page's slice, so rounding can't move it).
func pdfTOC(entries []pdfdoc.Entry, pages int) []store.TOCEntry {
	var out []store.TOCEntry
	for _, e := range entries {
		out = append(out, store.TOCEntry{
			Title:       e.Title,
			Href:        fmt.Sprintf("%s#page=%d", PDFHref, e.Page),
			Progression: (float64(e.Page) - 0.5) / float64(pages),
			Children:    pdfTOC(e.Children, pages),
		})
	}
	return out
}

// pdfTitle is the PDF's own title unless it's one a program filled in
// ("Microsoft Word - draft3.docx", "Untitled"); then it's the file name.
func pdfTitle(title, file string) string {
	stem := strings.TrimSuffix(path.Base(file), path.Ext(file))
	t := strings.TrimSpace(title)
	for _, prefix := range []string{"Microsoft Word - ", "Microsoft PowerPoint - ", "Microsoft Excel - "} {
		t = strings.TrimPrefix(t, prefix)
	}
	switch strings.ToLower(path.Ext(t)) {
	case ".doc", ".docx", ".odt", ".rtf", ".pdf", ".ps", ".dvi", ".tex", ".indd", ".qxd", ".pages", ".ppt", ".pptx", ".xls", ".xlsx":
		return stem
	}
	switch strings.ToLower(t) {
	case "", "untitled", "untitled document", "title", "document", "unknown", "no title":
		return stem
	}
	return t
}

// pdfAuthors splits an Author entry on ";" and "&", dropping account names a
// word processor fills in.
func pdfAuthors(s string) []string {
	var out []string
	for _, part := range strings.FieldsFunc(s, func(r rune) bool { return r == ';' || r == '&' }) {
		name := strings.TrimSpace(part)
		switch strings.ToLower(name) {
		case "", "administrator", "admin", "user", "owner", "unknown", "author":
			continue
		}
		out = append(out, name)
	}
	return out
}
