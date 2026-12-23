// The OPDS 1.2 Atom and 2.0 JSON catalogs share navigation and access rules.
package httpapi

import (
	"crypto/sha256"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"mime"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"monterrey/server/internal/store"
)

const (
	opdsAtomNav    = "application/atom+xml;profile=opds-catalog;kind=navigation"
	opdsAtomAcq    = "application/atom+xml;profile=opds-catalog;kind=acquisition"
	opdsJSON       = "application/opds+json"
	opdsOpenSearch = "application/opensearchdescription+xml"
	opdsAcq        = "http://opds-spec.org/acquisition"
	opdsImage      = "http://opds-spec.org/image"
	opdsThumb      = opdsImage + "/thumbnail"
	opdsPSE        = "http://vaemendis.net/opds-pse/stream"
	opdsPSENS      = "http://vaemendis.net/opds-pse/ns"
	opdsSearchNS   = "http://a9.com/-/spec/opensearch/1.1/"
	opdsLimit      = 50
)

type opdsView struct {
	version, section, title, up string
	query                       url.Values
	page, total                 int
	books                       []store.BookWithState
	nav                         []opdsNavItem
	acquisitions                bool
	downloads                   bool // the reader may download books
}

type opdsNavItem struct {
	title, section, rel string
	query               url.Values
	acquisitions        bool
}

func (v *opdsView) mediaType(acquisitions bool) string {
	if v.version == "v2" {
		return opdsJSON
	}
	if acquisitions {
		return opdsAtomAcq
	}
	return opdsAtomNav
}

func (v *opdsView) href(section string, query url.Values) string {
	path := "/opds/" + v.version + "/" + section
	if len(query) > 0 {
		path += "?" + query.Encode()
	}
	return path
}

func (v *opdsView) pageHref(page int) string {
	query := url.Values{}
	for name, values := range v.query {
		query[name] = values
	}
	if page > 1 {
		query.Set("page", strconv.Itoa(page))
	}
	return v.href(v.section, query)
}

func (v *opdsView) links() []opdsLink {
	links := []opdsLink{
		{Rel: "self", Href: v.pageHref(v.page), Type: v.mediaType(v.acquisitions)},
		{Rel: "start", Href: v.href("", nil), Type: v.mediaType(false)},
	}
	if v.section != "" {
		links = append(links, opdsLink{Rel: "up", Href: v.href(v.up, nil), Type: v.mediaType(false)})
	}
	if v.version == "v1" {
		links = append(links, opdsLink{Rel: "search", Href: v.href("search.xml", nil), Type: opdsOpenSearch},
			opdsLink{Rel: "alternate", Href: "/opds/v2/", Type: opdsJSON})
	} else {
		links = append(links, opdsLink{Rel: "search", Href: v.href("search", nil) + "{?query}", Type: opdsJSON, Templated: true},
			opdsLink{Rel: "alternate", Href: "/opds/v1/", Type: opdsAtomNav})
	}
	if v.page > 1 {
		links = append(links, opdsLink{Rel: "previous", Href: v.pageHref(v.page - 1), Type: v.mediaType(v.acquisitions)})
	}
	if v.page*opdsLimit < v.total {
		links = append(links, opdsLink{Rel: "next", Href: v.pageHref(v.page + 1), Type: v.mediaType(v.acquisitions)})
	}
	return links
}

func opdsVersion(accept string) string {
	// Explicit endpoints are unambiguous. At /opds prefer Atom for legacy
	// readers and browsers unless OPDS JSON is explicitly preferred.
	atom, modern := -1.0, -1.0
	for _, value := range strings.Split(accept, ",") {
		mt, params, err := mime.ParseMediaType(strings.TrimSpace(value))
		if err != nil {
			continue
		}
		quality := 1.0
		if q, ok := params["q"]; ok {
			quality, err = strconv.ParseFloat(q, 64)
		}
		if err != nil || !(quality >= 0 && quality <= 1) {
			continue
		}
		switch mt {
		case "application/atom+xml":
			atom = max(atom, quality)
		case opdsJSON:
			modern = max(modern, quality)
		}
	}
	if modern > 0 && modern >= atom {
		return "v2"
	}
	return "v1"
}

func (a *api) opdsFeed(w http.ResponseWriter, r *http.Request) {
	version, section := r.PathValue("version"), r.PathValue("section")
	if version == "" {
		w.Header().Add("Vary", "Accept")
		version = opdsVersion(strings.Join(r.Header.Values("Accept"), ","))
	}
	if version != "v1" && version != "v2" {
		writeError(w, http.StatusNotFound, "unknown OPDS version")
		return
	}
	v := opdsView{version: version, section: section, query: make(url.Values), page: 1, downloads: currentUser(r).CanDownload}
	if section == "search.xml" && version == "v1" {
		writeOPDSXML(w, opdsOpenSearch, opdsSearchDescription{
			Namespace: opdsSearchNS, Name: "Monterrey", Description: "Search books by title, author or series",
			URL: opdsSearchURL{Type: opdsAtomAcq, Template: v.href("search", nil) + "?q={searchTerms}"},
		})
		return
	}
	q := r.URL.Query()
	if page := q.Get("page"); page != "" {
		num, err := strconv.Atoi(page)
		if err != nil || num < 1 || num > 100_000 {
			writeError(w, http.StatusBadRequest, "invalid catalog page")
			return
		}
		v.page = num
	}
	ctx := r.Context()
	uid := currentUser(r).ID
	opts := store.ListOptions{UserID: uid, Sort: "title", Limit: opdsLimit, Offset: (v.page - 1) * opdsLimit}
	switch section {
	case "":
		v.title = "Monterrey"
		v.nav = []opdsNavItem{
			{title: "Libraries", section: "libraries"},
			{title: "Series", section: "series"},
			{title: "Collections", section: "collections"},
			{title: "Recently added", section: "recent", rel: "http://opds-spec.org/sort/new", acquisitions: true},
			{title: "All books", section: "all", acquisitions: true},
		}
	case "libraries", "library":
		libs, err := a.Store.Libraries(ctx, uid)
		if err != nil {
			a.internal(w, r, err)
			return
		}
		if section == "libraries" {
			v.title = "Libraries"
			for _, lib := range libs {
				v.nav = append(v.nav, opdsNavItem{title: lib.Name, section: "library", query: url.Values{"id": {strconv.FormatInt(lib.ID, 10)}}, acquisitions: true})
			}
		} else {
			id, err := strconv.ParseInt(q.Get("id"), 10, 64)
			if err != nil || id < 1 {
				writeError(w, http.StatusBadRequest, "invalid library id")
				return
			}
			for _, lib := range libs {
				if lib.ID == id {
					v.title = lib.Name
					break
				}
			}
			if v.title == "" {
				writeError(w, http.StatusNotFound, "library not found")
				return
			}
			v.query.Set("id", strconv.FormatInt(id, 10))
			v.up, v.acquisitions, opts.LibraryID = "libraries", true, id
		}
	case "series", "collections":
		name, id := q.Get("name"), ""
		if section == "series" {
			id = q.Get("id")
		}
		v.title = map[string]string{"series": "Series", "collections": "Collections"}[section]
		if id != "" {
			series, _, err := a.Store.SeriesForUser(ctx, uid, id)
			if err != nil {
				if !notFound(w, err) {
					a.internal(w, r, err)
				}
				return
			}
			v.title, v.up, v.acquisitions = series.Name, section, true
			v.query.Set("id", id)
			opts.SeriesID, opts.Sort = id, "series"
		} else if name != "" {
			if len(name) > 2048 {
				writeError(w, http.StatusBadRequest, "catalog name is too long")
				return
			}
			v.title, v.up = name, section
			v.query.Set("name", name)
			v.acquisitions = true
			if section == "series" {
				opts.Series, opts.Sort = name, "series"
			} else {
				opts.Collection = name
			}
		} else if section == "series" {
			series, err := a.Store.ListSeries(ctx, store.SeriesOptions{ListOptions: opts})
			if err != nil {
				a.internal(w, r, err)
				return
			}
			for _, s := range series.Series {
				v.nav = append(v.nav, opdsNavItem{title: s.Name, section: section, query: url.Values{"id": {s.ID}}, acquisitions: true})
			}
			v.total = series.Total
		} else {
			collections, err := a.Store.Collections(ctx, uid)
			if err != nil {
				a.internal(w, r, err)
				return
			}
			for _, c := range collections {
				v.nav = append(v.nav, opdsNavItem{title: c.Name, section: section, query: url.Values{"name": {c.Name}}, acquisitions: true})
			}
		}
	case "recent":
		v.title, v.acquisitions, opts.Sort = "Recently added", true, "added"
	case "all":
		v.title, v.acquisitions = "All books", true
	case "search":
		term := "q"
		if version == "v2" {
			term = "query"
		}
		search := strings.TrimSpace(q.Get(term))
		if len(search) > 512 {
			writeError(w, http.StatusBadRequest, "search query is too long")
			return
		}
		v.title, v.acquisitions, opts.Query = "Search results", true, search
		if search != "" {
			v.query.Set(term, search)
		}
	default:
		writeError(w, http.StatusNotFound, "catalog section not found")
		return
	}
	if v.acquisitions {
		if section != "search" || opts.Query != "" {
			found, err := a.Store.ListBooks(ctx, opts)
			if err != nil {
				a.internal(w, r, err)
				return
			}
			v.books, v.total = found.Books, found.Total
		}
	} else if v.total == 0 { // the series come a page at a time already
		v.total = len(v.nav)
		offset := min(v.total, opts.Offset)
		v.nav = v.nav[offset:min(v.total, offset+opdsLimit)]
	}
	if v.version == "v2" {
		v.writeJSON(w)
		return
	}
	v.writeAtom(w)
}

type opdsLink struct {
	Rel        string              `json:"rel" xml:"rel,attr"`
	Href       string              `json:"href" xml:"href,attr"`
	Type       string              `json:"type,omitempty" xml:"type,attr,omitempty"`
	Title      string              `json:"title,omitempty" xml:"title,attr,omitempty"`
	Templated  bool                `json:"templated,omitempty" xml:"-"`
	Properties *opdsLinkProperties `json:"properties,omitempty" xml:"-"`
	Count      int                 `json:"-" xml:"pse:count,attr,omitempty"`
}

type opdsLinkProperties struct {
	NumberOfItems int `json:"numberOfItems"`
}

// seriesQuery leads to a book's series.
func seriesQuery(b store.BookWithState) url.Values {
	if b.SeriesID == "" {
		return url.Values{"name": {b.Series}}
	}
	return url.Values{"id": {b.SeriesID}}
}

func (v *opdsView) navLink(item opdsNavItem) opdsLink {
	rel := item.rel
	if rel == "" {
		rel = "subsection"
	}
	return opdsLink{Rel: rel, Href: v.href(item.section, item.query), Type: v.mediaType(item.acquisitions), Title: item.title}
}

// opdsPublicationLinks are a book's file, for a reader who may download, its pages for one
// that streams comics, and its cover.
func opdsPublicationLinks(b store.BookWithState, downloads bool) (links, images []opdsLink) {
	path := "/opds/books/" + url.PathEscape(b.ID)
	mime := bookMediaTypes[b.Format]
	if b.Part != "" {
		mime = "application/vnd.comicbook+zip"
	}
	links = []opdsLink{}
	if downloads {
		links = append(links, opdsLink{Rel: opdsAcq, Href: path + "/file", Type: mime})
	}
	if n := len(b.Pages); comicFormat(b.Format) && n > 0 {
		links = append(links, opdsLink{Rel: opdsPSE, Href: path + "/page/{pageNumber}?maxWidth={maxWidth}", Type: "image/jpeg",
			Templated: true, Count: n, Properties: &opdsLinkProperties{NumberOfItems: n}})
	}
	if b.HasCover {
		revision := fmt.Sprintf("&v=%d", b.UpdatedAt)
		images = []opdsLink{
			{Rel: opdsImage, Href: path + "/cover?size=md" + revision, Type: "image/jpeg"},
			{Rel: opdsThumb, Href: path + "/cover?size=sm" + revision, Type: "image/jpeg"},
		}
	}
	return
}

func opdsID(href string) string {
	hash := sha256.Sum256([]byte(href))
	return fmt.Sprintf("urn:monterrey:opds:%x", hash[:16])
}

type opdsSearchDescription struct {
	XMLName     xml.Name      `xml:"OpenSearchDescription"`
	Namespace   string        `xml:"xmlns,attr"`
	Name        string        `xml:"ShortName"`
	Description string        `xml:"Description"`
	URL         opdsSearchURL `xml:"Url"`
}
type opdsSearchURL struct {
	Type     string `xml:"type,attr"`
	Template string `xml:"template,attr"`
}

// Marshal before writing headers so a bad entry cannot send a partial feed.
func writeOPDSXML(w http.ResponseWriter, kind string, doc any) {
	body, err := xml.Marshal(doc)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not encode catalog")
		return
	}
	w.Header().Set("Content-Type", kind)
	_, _ = w.Write(append([]byte(xml.Header), body...))
}

type opdsAtomFeed struct {
	XMLName      xml.Name        `xml:"feed"`
	Namespace    string          `xml:"xmlns,attr"`
	PSE          string          `xml:"xmlns:pse,attr"`
	DC           string          `xml:"xmlns:dcterms,attr"`
	Search       string          `xml:"xmlns:opensearch,attr"`
	ID           string          `xml:"id"`
	Title        string          `xml:"title"`
	Updated      string          `xml:"updated"`
	Author       opdsPerson      `xml:"author"`
	Links        []opdsLink      `xml:"link"`
	Total        int             `xml:"opensearch:totalResults"`
	ItemsPerPage int             `xml:"opensearch:itemsPerPage"`
	StartIndex   int             `xml:"opensearch:startIndex"`
	Entries      []opdsAtomEntry `xml:"entry"`
}
type opdsPerson struct {
	Name string `xml:"name" json:"name"`
}
type opdsAtomEntry struct {
	ID          string       `xml:"id"`
	Title       string       `xml:"title"`
	Updated     string       `xml:"updated"`
	Authors     []opdsPerson `xml:"author"`
	Summary     string       `xml:"summary,omitempty"`
	Language    string       `xml:"dcterms:language,omitempty"`
	Publisher   string       `xml:"dcterms:publisher,omitempty"`
	Identifiers []string     `xml:"dcterms:identifier"`
	Links       []opdsLink   `xml:"link"`
}

func opdsAuthors(b store.BookWithState) []opdsPerson {
	var authors []opdsPerson
	for _, author := range b.Authors {
		if author.Name != "" {
			authors = append(authors, opdsPerson{Name: author.Name})
		}
	}
	return authors
}

func (v *opdsView) writeAtom(w http.ResponseWriter) {
	updated := int64(0)
	for _, b := range v.books {
		updated = max(updated, b.UpdatedAt)
	}
	date := time.Unix(updated, 0).UTC().Format(time.RFC3339)
	doc := opdsAtomFeed{Namespace: "http://www.w3.org/2005/Atom", PSE: opdsPSENS,
		DC: "http://purl.org/dc/terms/", Search: opdsSearchNS, ID: opdsID(v.pageHref(1)), Title: v.title,
		Updated: date, Author: opdsPerson{Name: "Monterrey"}, Links: v.links(), Total: v.total, ItemsPerPage: opdsLimit}
	if v.total > (v.page-1)*opdsLimit {
		doc.StartIndex = (v.page-1)*opdsLimit + 1
	}
	for _, n := range v.nav {
		link := v.navLink(n)
		doc.Entries = append(doc.Entries, opdsAtomEntry{ID: opdsID(link.Href), Title: n.title, Updated: date, Links: []opdsLink{link}})
	}
	for _, b := range v.books {
		links, images := opdsPublicationLinks(b, v.downloads)
		links = append(links, images...)
		if b.Series != "" {
			links = append(links, opdsLink{Rel: "collection", Href: v.href("series", seriesQuery(b)), Title: b.Series, Type: opdsAtomAcq})
		}
		doc.Entries = append(doc.Entries, opdsAtomEntry{ID: "urn:monterrey:book:" + b.ID, Title: b.Title,
			Updated: time.Unix(b.UpdatedAt, 0).UTC().Format(time.RFC3339), Authors: opdsAuthors(b), Summary: b.Description,
			Language: b.Language, Publisher: b.Publisher, Identifiers: b.Identifiers, Links: links})
	}
	writeOPDSXML(w, v.mediaType(v.acquisitions), doc)
}

type opdsJSONPublication struct {
	Metadata map[string]any `json:"metadata"`
	Links    []opdsLink     `json:"links"`
	Images   []opdsLink     `json:"images,omitempty"`
}

func (v *opdsView) writeJSON(w http.ResponseWriter) {
	feed := map[string]any{
		"metadata": map[string]any{"title": v.title, "numberOfItems": v.total, "currentPage": v.page, "itemsPerPage": opdsLimit},
		"links":    v.links(),
	}
	if len(v.books) == 0 && len(v.nav) == 0 {
		// The OPDS 2.0 schema requires a nonempty collection.
		feed["navigation"] = []opdsLink{{Rel: "start", Href: v.href("", nil), Type: opdsJSON, Title: "No items on this page. Back to catalog"}}
	} else if v.acquisitions {
		pub := make([]opdsJSONPublication, 0, len(v.books))
		for _, b := range v.books {
			md := map[string]any{"title": b.Title, "identifier": "urn:monterrey:book:" + b.ID}
			if b.Description != "" {
				md["description"] = b.Description
			}
			if b.Language != "" {
				md["language"] = b.Language
			}
			if b.Publisher != "" {
				md["publisher"] = opdsPerson{Name: b.Publisher}
			}
			if authors := opdsAuthors(b); len(authors) > 0 {
				md["author"] = authors
			}
			if b.Series != "" {
				series := map[string]any{"name": b.Series, "links": []opdsLink{{
					Href: v.href("series", seriesQuery(b)), Rel: "collection", Type: opdsJSON,
				}}}
				if b.SeriesIndex != nil {
					series["position"] = *b.SeriesIndex
				}
				md["belongsTo"] = map[string]any{"series": []any{series}}
			}
			links, images := opdsPublicationLinks(b, v.downloads)
			pub = append(pub, opdsJSONPublication{Metadata: md, Links: links, Images: images})
		}
		feed["publications"] = pub
	} else {
		nav := make([]opdsLink, 0, len(v.nav))
		for _, n := range v.nav {
			nav = append(nav, v.navLink(n))
		}
		feed["navigation"] = nav
	}
	w.Header().Set("Content-Type", opdsJSON)
	_ = json.NewEncoder(w).Encode(feed)
}
