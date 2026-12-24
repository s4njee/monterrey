// Package rwpm opens EPUB files with the Readium go-toolkit and serves them as
// Readium Web Publications: a JSON manifest plus the resources it links to.
// The web reader (Readium ts-toolkit) consumes this; see plan S1.4.4.
//
// CBZ is deliberately not handled here: go-toolkit v0.16.2's image parser panics
// on archives containing unrecognised entries (e.g. Thumbs.db), sorts pages
// lexically (10 before 2) and ignores ComicInfo.xml. See docs/adr/0002.
package rwpm

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/readium/go-toolkit/pkg/archive"
	"github.com/readium/go-toolkit/pkg/asset"
	"github.com/readium/go-toolkit/pkg/fetcher"
	"github.com/readium/go-toolkit/pkg/manifest"
	"github.com/readium/go-toolkit/pkg/mediatype"
	"github.com/readium/go-toolkit/pkg/parser"
	"github.com/readium/go-toolkit/pkg/parser/epub"
	"github.com/readium/go-toolkit/pkg/pub"
	"github.com/readium/go-toolkit/pkg/streamer"
	"github.com/readium/go-toolkit/pkg/util/url"
)

// ErrProtected is returned for an EPUB locked with DRM (Adobe ADEPT, Readium
// LCP, or any other cipher): Cafe has no keys, so its text can't be read.
var ErrProtected = errors.New("the book is protected by DRM")

// fontObfuscation names the two schemes that only scramble embedded fonts. A
// book that uses them alone is not protected: readers undo them as they go.
var fontObfuscation = map[string]bool{
	"http://www.idpf.org/2008/embedding": true,
	"http://ns.adobe.com/pdf/enc#RC":     true,
}

// protected reports whether an EPUB's container says its resources are
// encrypted with anything but font obfuscation. A file that isn't a readable
// ZIP is left to the parser, which says what is wrong with it.
func protected(file string) bool {
	z, err := zip.OpenReader(file)
	if err != nil {
		return false
	}
	defer z.Close()
	for _, f := range z.File {
		switch strings.ToLower(f.Name) {
		case "meta-inf/license.lcpl":
			return true
		case "meta-inf/encryption.xml":
			r, err := f.Open()
			if err != nil {
				return false
			}
			var doc struct {
				Data []struct {
					Method struct {
						Algorithm string `xml:"Algorithm,attr"`
					} `xml:"EncryptionMethod"`
				} `xml:"EncryptedData"`
			}
			err = xml.NewDecoder(r).Decode(&doc)
			r.Close()
			if err != nil {
				return false
			}
			for _, d := range doc.Data {
				if !fontObfuscation[d.Method.Algorithm] {
					return true
				}
			}
		}
	}
	return false
}

// Reading a file inside an EPUB takes as much memory as it says it unpacks to, and a small
// EPUB can say anything. Text is parsed whole, so its limit is lower.
const (
	maxText     = 64 << 20
	MaxResource = 256 << 20
)

// ErrTooLarge is returned for an EPUB holding a file too large to open.
var ErrTooLarge = errors.New("a file inside the book is too large to open")

func checkSizes(file string) error {
	z, err := zip.OpenReader(file)
	if err != nil {
		return nil // the parser says what is wrong with it
	}
	defer z.Close()
	for _, f := range z.File {
		limit := uint64(MaxResource)
		switch strings.ToLower(path.Ext(f.Name)) {
		case ".opf", ".ncx", ".xml", ".xhtml", ".html", ".htm", ".css", ".svg", ".js", ".smil":
			limit = maxText
		default:
			// Sound and film stored as they are can't be larger than the EPUB itself.
			if f.Method == zip.Store && f.UncompressedSize64 == f.CompressedSize64 {
				if st, err := os.Stat(file); err == nil && f.UncompressedSize64 <= uint64(st.Size()) {
					continue
				}
			}
		}
		if f.UncompressedSize64 > limit {
			return fmt.Errorf("%w: %s", ErrTooLarge, path.Base(f.Name))
		}
	}
	return nil
}

// Open parses a local EPUB. Panics inside the toolkit are turned into errors so
// one malformed book can't take the server down.
func Open(ctx context.Context, file string) (p *pub.Publication, err error) {
	defer func() {
		if r := recover(); r != nil {
			p, err = nil, fmt.Errorf("readium parser panic: %v", r)
		}
	}()
	if err := checkSizes(file); err != nil {
		return nil, err
	}
	if protected(file) {
		return nil, ErrProtected
	}
	abs, err := filepath.Abs(file)
	if err != nil {
		return nil, err
	}
	u, err := url.FromFilepath(abs)
	if err != nil {
		return nil, err
	}
	s := streamer.New(streamer.Config{
		IgnoreDefaultParsers: true,
		Parsers:              []parser.PublicationParser{epub.NewParser(nil)},
		AddServiceLinks:      true, // exposes /~readium/positions for the web navigator
		InferPageCount:       true,
		ArchiveFactory:       utf8Archives{archive.NewArchiveFactory()},
		OnCreatePublication: func(b *pub.Builder) error {
			// Recorded narration (B15.6): the readers read the book's own SMIL files, which the
			// manifest links to from each chapter. The toolkit would put its own documents there.
			b.ServicesBuilder.Remove(pub.MediaOverlayService_Name)
			return nil
		},
	})
	return s.Open(ctx, asset.File(u), "")
}

// Library serves every EPUB under a root folder. Publications are opened
// lazily and kept open. This is a development harness (spike S0.3.2) until the
// real library index lands in M1; IDs are base64url-encoded relative paths.
type Library struct {
	root *os.Root
	dir  string

	mu   sync.Mutex
	pubs map[string]*pub.Publication
}

func NewLibrary(dir string) (*Library, error) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, err
	}
	return &Library{root: root, dir: dir, pubs: map[string]*pub.Publication{}}, nil
}

type Entry struct {
	ID    string `json:"id"`
	Path  string `json:"path"`
	Title string `json:"title,omitempty"`
	Error string `json:"error,omitempty"`
}

// List walks the library and opens each file to read its title.
func (l *Library) List(ctx context.Context) ([]Entry, error) {
	var out []Entry
	err := fs.WalkDir(l.root.FS(), ".", func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() && strings.HasPrefix(d.Name(), ".") && p != "." {
			return fs.SkipDir
		}
		ext := strings.ToLower(path.Ext(p))
		if d.IsDir() || ext != ".epub" {
			return nil
		}
		e := Entry{ID: base64.RawURLEncoding.EncodeToString([]byte(p)), Path: p}
		if pb, err := l.get(ctx, e.ID); err != nil {
			e.Error = err.Error()
		} else {
			e.Title = pb.Manifest.Metadata.Title()
		}
		out = append(out, e)
		return nil
	})
	slices.SortFunc(out, func(a, b Entry) int { return strings.Compare(a.Path, b.Path) })
	return out, err
}

var errNotFound = errors.New("publication not found")

func (l *Library) get(ctx context.Context, id string) (*pub.Publication, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if p, ok := l.pubs[id]; ok {
		return p, nil
	}
	rel, err := base64.RawURLEncoding.DecodeString(id)
	if err != nil {
		return nil, errNotFound
	}
	// os.Root refuses paths escaping the library (.., absolute, symlinks).
	if _, err := l.root.Stat(string(rel)); err != nil {
		return nil, errNotFound
	}
	p, err := Open(ctx, filepath.Join(l.dir, string(rel)))
	if err != nil {
		return nil, fmt.Errorf("open %s: %w", rel, err)
	}
	l.pubs[id] = p
	return p, nil
}

// Handler mounts:
//
//	GET {prefix}/                       list of publications
//	GET {prefix}/{id}/manifest.json     Readium Web Publication Manifest
//	GET {prefix}/{id}/{resource...}     a resource linked from the manifest
func (l *Library) Handler(prefix string) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET "+prefix+"/{$}", func(w http.ResponseWriter, r *http.Request) {
		entries, err := l.List(r.Context())
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(entries)
	})
	mux.HandleFunc("GET "+prefix+"/{id}/manifest.json", func(w http.ResponseWriter, r *http.Request) {
		p, err := l.get(r.Context(), r.PathValue("id"))
		if err != nil {
			writeOpenError(w, err)
			return
		}
		ServeManifest(w, r, p, RequestBase(r)+r.URL.Path)
	})
	mux.HandleFunc("GET "+prefix+"/{id}/{resource...}", func(w http.ResponseWriter, r *http.Request) {
		p, err := l.get(r.Context(), r.PathValue("id"))
		if err != nil {
			writeOpenError(w, err)
			return
		}
		ServeResource(w, r, p, r.PathValue("resource"))
	})
	return mux
}

// ServeManifest writes the publication's RWPM with a self link of selfURL
// (absolute). Resource hrefs in the manifest are relative to it.
func ServeManifest(w http.ResponseWriter, r *http.Request, p *pub.Publication, selfURL string) {
	self, err := url.URLFromString(selfURL)
	if err != nil {
		http.Error(w, "bad self url", http.StatusInternalServerError)
		return
	}
	mt := mediatype.ReadiumWebpubManifest
	if slices.Contains(p.Manifest.Metadata.ConformsTo, manifest.ProfileDivina) {
		mt = mediatype.ReadiumDivinaManifest
	}
	data, err := json.Marshal(p.Manifest.ToMap(&manifest.Link{
		Rels:      manifest.Strings{"self"},
		MediaType: &mt,
		Href:      manifest.NewHREF(self),
	}))
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", mt.String())
	w.Header().Set("Cache-Control", "private, no-cache")
	_, _ = w.Write(data)
}

// ServeResource writes one resource (or service document such as
// ~readium/positions.json) of the publication, with Range support.
func ServeResource(w http.ResponseWriter, r *http.Request, p *pub.Publication, resource string) {
	href, err := url.URLFromDecodedPath(path.Clean(resource))
	if err != nil {
		http.Error(w, "bad resource path", http.StatusBadRequest)
		return
	}
	link := p.LinkWithHref(href)
	if link == nil {
		// Services (e.g. ~readium/positions) aren't in the reading order or
		// resources, but Publication.Get still resolves them.
		link = &manifest.Link{Href: manifest.NewHREF(href)}
	}
	res := p.Get(r.Context(), *link)
	defer res.Close()
	size, lerr := res.Length(r.Context())
	// Sound and film (B15.6): players ask for a part at a time, many times over.
	asSent := lerr == nil && size > streamed && storedAsIs(res)
	if lerr == nil && size > MaxResource && !asSent {
		http.Error(w, ErrTooLarge.Error(), http.StatusRequestEntityTooLarge)
		return
	}
	ct := ""
	if l := res.Link(); l.MediaType != nil {
		ct = l.MediaType.String()
	} else if link.MediaType != nil {
		ct = link.MediaType.String()
	}
	if strings.Contains(strings.ToLower(ct), "script") { // no reader runs a book's scripts
		ct = "text/plain; charset=utf-8"
	}
	if ct != "" {
		w.Header().Set("Content-Type", ct)
	}
	var content io.ReadSeeker
	if asSent {
		content = &stream{ctx: r.Context(), res: res, size: size}
	} else {
		// Whole-resource read is fine for EPUB parts and comic pages; ServeContent
		// then handles Range and conditional requests.
		data, err := res.Read(r.Context(), 0, 0)
		if err != nil {
			w.Header().Del("Content-Type")
			http.Error(w, err.Error(), http.StatusNotFound)
			return
		}
		content = bytes.NewReader(data)
	}
	w.Header().Set("Cache-Control", "private, max-age=3600")
	http.ServeContent(w, r, path.Base(resource), time.Time{}, content)
}

// streamed is the size over which a file that isn't compressed is read as it's sent.
const streamed = 1 << 20

func storedAsIs(res fetcher.Resource) bool {
	c, ok := res.(fetcher.CompressedResource)
	return ok && c.CompressedAs(archive.CompressionMethodStore)
}

// stream reads a resource from wherever it's asked to.
type stream struct {
	ctx      context.Context
	res      fetcher.Resource
	at, size int64
}

func (s *stream) Read(p []byte) (int, error) {
	if s.at >= s.size {
		return 0, io.EOF
	}
	if len(p) == 0 {
		return 0, nil
	}
	data, err := s.res.Read(s.ctx, s.at, min(s.at+int64(len(p)), s.size)-1) // the end is inclusive
	if err != nil {
		return 0, err
	}
	if len(data) == 0 {
		return 0, io.ErrUnexpectedEOF
	}
	n := copy(p, data)
	s.at += int64(n)
	return n, nil
}

func (s *stream) Seek(offset int64, whence int) (int64, error) {
	switch whence {
	case io.SeekCurrent:
		offset += s.at
	case io.SeekEnd:
		offset += s.size
	}
	if offset < 0 {
		return 0, errors.New("seek before the start")
	}
	s.at = offset
	return offset, nil
}

func writeOpenError(w http.ResponseWriter, err error) {
	if errors.Is(err, errNotFound) {
		http.Error(w, "publication not found", http.StatusNotFound)
		return
	}
	http.Error(w, err.Error(), http.StatusUnprocessableEntity)
}

// RequestBase is scheme://host of the request (honouring X-Forwarded-Proto).
func RequestBase(r *http.Request) string {
	scheme := "http"
	if r.TLS != nil || r.Header.Get("X-Forwarded-Proto") == "https" {
		scheme = "https"
	}
	return scheme + "://" + r.Host
}

// Cache keeps recently used publications open, keyed by an opaque key (e.g.
// book id + fingerprint, so a changed file is reopened).
type Cache struct {
	mu    sync.Mutex
	max   int
	items map[string]*pub.Publication
	order []string // least recently used first
}

func NewCache(max int) *Cache { return &Cache{max: max, items: map[string]*pub.Publication{}} }

// Get returns the cached publication for key or opens file.
func (c *Cache) Get(ctx context.Context, key, file string) (*pub.Publication, error) {
	c.mu.Lock()
	if p, ok := c.items[key]; ok {
		c.touch(key)
		c.mu.Unlock()
		return p, nil
	}
	c.mu.Unlock()

	p, err := Open(ctx, file)
	if err != nil {
		return nil, err
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if existing, ok := c.items[key]; ok { // opened concurrently
		p.Close()
		c.touch(key)
		return existing, nil
	}
	c.items[key] = p
	c.order = append(c.order, key)
	for len(c.order) > c.max {
		old := c.order[0]
		c.order = c.order[1:]
		// Not closed here: a request may still be serving from it. The fetcher
		// holds a zip reader; it is released when garbage collected.
		delete(c.items, old)
	}
	return p, nil
}

func (c *Cache) touch(key string) {
	for i, k := range c.order {
		if k == key {
			c.order = append(append(c.order[:i:i], c.order[i+1:]...), key)
			return
		}
	}
}
