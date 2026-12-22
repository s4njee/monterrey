package library

import (
	"encoding/xml"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"monterrey/server/internal/comics"
	"monterrey/server/internal/store"
)

// Calibre keeps every book in a folder of its own, with what the reader said of it in
// metadata.opf and its cover in cover.jpg. A book there takes its details from them, not
// from the file, which Calibre leaves as it was (backlog B11.6). The rules are the
// desktop's too: design/calibre-metadata.json.

type calibreBook struct {
	Title       string   `json:"title"`
	SortTitle   string   `json:"sortTitle"`
	Authors     []string `json:"authors"`
	Series      string   `json:"series"`
	Number      string   `json:"number"`
	Tags        []string `json:"tags"`
	Publisher   string   `json:"publisher"`
	Year        int64    `json:"year"`
	Description string   `json:"description"`
	ISBN        string   `json:"isbn"`
	Rating      int      `json:"rating"` // 1-5, 0 for none
}

// calibreVersion is when the files beside a book last changed, in seconds, or 0 when it
// isn't in a Calibre library. A newer time reads the book again.
func calibreVersion(file string) int {
	dir := filepath.Dir(file)
	st, err := os.Stat(filepath.Join(dir, "metadata.opf"))
	if err != nil || !st.Mode().IsRegular() {
		return 0
	}
	at := st.ModTime().Unix()
	if cover, err := os.Stat(filepath.Join(dir, "cover.jpg")); err == nil {
		at = max(at, cover.ModTime().Unix())
	}
	return int(max(at, 1))
}

// sidecarSteps leaves room under a sidecar's time for the format's own version.
const sidecarSteps = 1000

func readSidecar(file string, limit int64) []byte {
	f, err := os.Open(file)
	if err != nil {
		return nil
	}
	defer f.Close()
	if st, err := f.Stat(); err != nil || !st.Mode().IsRegular() || st.Size() > limit {
		return nil
	}
	data, _ := io.ReadAll(io.LimitReader(f, limit))
	return data
}

// addCalibre gives a book read from file its details from Calibre's files beside it.
func addCalibre(ex *extracted, file string) {
	data := readSidecar(filepath.Join(filepath.Dir(file), "metadata.opf"), 4<<20)
	if data == nil {
		return
	}
	c := parseCalibre(data)
	if c == nil {
		return
	}
	b := &ex.book
	if comicFormats[b.Format] {
		// A comic is titled by its series and number (B10.1).
		title := c.Title
		if c.Series != "" {
			b.Tagged = comics.Tagged{Series: c.Series, Number: c.Number, Format: b.Tagged.Format}
			if strings.Contains(strings.ToLower(title), strings.ToLower(c.Series)) {
				title = ""
			}
		}
		if title != "" && (c.Series != "" || b.Tagged.Series == "") {
			b.Tagged.Title = title
		}
	} else {
		if c.Title != "" {
			b.Title, b.SortTitle = c.Title, SortTitle(c.Title)
			if c.SortTitle != "" {
				b.SortTitle = c.SortTitle
			}
		}
		if c.Series != "" {
			b.Tagged = comics.Tagged{Series: c.Series, Number: c.Number}
		}
	}
	if len(c.Authors) > 0 {
		b.Authors = nil
		for _, name := range c.Authors {
			b.Authors = append(b.Authors, store.Author{Name: name, Sort: sortName(name)})
		}
		b.SortAuthor = b.Authors[0].Sort
	}
	if len(c.Tags) > 0 {
		b.Credits.Genres = c.Tags
	}
	if c.Publisher != "" {
		b.Publisher = c.Publisher
	}
	if c.Year != 0 && (b.Year == nil || !comicFormats[b.Format]) {
		b.Year = &c.Year
	}
	if c.Description != "" {
		b.Description = c.Description
	}
	if c.ISBN != "" && !slices.ContainsFunc(b.Identifiers, func(id string) bool { return strings.Contains(id, c.ISBN) }) {
		b.Identifiers = append(b.Identifiers, "urn:isbn:"+c.ISBN)
	}
	b.Tagged.Rating = c.Rating
	if cover := readSidecar(filepath.Join(filepath.Dir(file), "cover.jpg"), 32<<20); len(cover) > 0 {
		ex.cover = cover
	}
}

// parseCalibre reads a metadata.opf, or returns nil when Calibre didn't write it.
func parseCalibre(data []byte) *calibreBook {
	var opf struct {
		Titles   []string `xml:"metadata>title"`
		Creators []struct {
			Role string `xml:"role,attr"`
			Name string `xml:",chardata"`
		} `xml:"metadata>creator"`
		Subjects     []string `xml:"metadata>subject"`
		Publishers   []string `xml:"metadata>publisher"`
		Dates        []string `xml:"metadata>date"`
		Descriptions []string `xml:"metadata>description"`
		Identifiers  []struct {
			Scheme string `xml:"scheme,attr"`
			Value  string `xml:",chardata"`
		} `xml:"metadata>identifier"`
		Metas []struct {
			Name    string `xml:"name,attr"`
			Content string `xml:"content,attr"`
		} `xml:"metadata>meta"`
	}
	if xml.Unmarshal(data, &opf) != nil {
		return nil
	}
	clean := func(s string) string { return strings.Join(strings.Fields(s), " ") }
	first := func(all []string) string {
		for _, s := range all {
			if s = clean(s); s != "" && s != "Unknown" {
				return s
			}
		}
		return ""
	}
	c := calibreBook{Title: first(opf.Titles), Publisher: first(opf.Publishers), Authors: []string{}, Tags: []string{}}
	ours := false
	for _, id := range opf.Identifiers {
		switch strings.ToLower(id.Scheme) {
		case "calibre":
			ours = true
		case "isbn":
			c.ISBN = clean(id.Value)
		}
	}
	if !ours {
		return nil
	}
	for _, by := range opf.Creators {
		if name := clean(by.Name); name != "" && name != "Unknown" && (by.Role == "" || by.Role == "aut") && !slices.Contains(c.Authors, name) {
			c.Authors = append(c.Authors, name)
		}
	}
	for _, tag := range opf.Subjects {
		if tag = clean(tag); tag != "" && !slices.Contains(c.Tags, tag) && len(c.Tags) < 50 {
			c.Tags = append(c.Tags, tag)
		}
	}
	if len(opf.Descriptions) > 0 {
		c.Description = plainText(opf.Descriptions[0])
	}
	if date := first(opf.Dates); len(date) >= 4 {
		// Calibre writes the year 101 for "no date".
		if year, err := strconv.ParseInt(date[:4], 10, 64); err == nil && year > 101 {
			c.Year = year
		}
	}
	number := ""
	for _, m := range opf.Metas {
		content := clean(m.Content)
		switch m.Name {
		case "calibre:series":
			c.Series = content
		case "calibre:series_index":
			if f, err := strconv.ParseFloat(content, 64); err == nil {
				number = strconv.FormatFloat(f, 'f', -1, 64)
			}
		case "calibre:title_sort":
			c.SortTitle = content
		case "calibre:rating": // out of 10
			if f, err := strconv.ParseFloat(content, 64); err == nil && f > 0 && f <= 10 {
				c.Rating = int(f+1) / 2
			}
		}
	}
	if c.Series != "" {
		c.Number = number
	}
	if c.Title == "" {
		c.SortTitle = ""
	}
	return &c
}
