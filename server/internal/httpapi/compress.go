package httpapi

import (
	"compress/gzip"
	"mime"
	"net/http"
	"strings"
	"sync"
)

// compressible are the types sent compressed: the web app's scripts and styles, the API's
// lists and the catalog. Covers, pages and books are compressed already.
var compressible = map[string]bool{
	"application/json": true, "text/javascript": true, "application/javascript": true, "text/css": true,
	"text/html": true, "image/svg+xml": true, "application/wasm": true, "application/atom+xml": true,
	"application/opds+json": true,
}

// compressFrom is the size, in bytes, an answer is compressed from. A smaller one fits in one
// packet either way.
const compressFrom = 1400

var gzips = sync.Pool{New: func() any {
	w, _ := gzip.NewWriterLevel(nil, 5) // near the smallest, for half the work
	return w
}}

// compress sends lists and scripts gzipped to clients that take it (B16.12): the web app's
// first page is a third of the size over Wi-Fi.
func compress(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.Header.Get("Range") != "" || !takesGzip(r.Header.Get("Accept-Encoding")) {
			next.ServeHTTP(w, r)
			return
		}
		c := &compressor{ResponseWriter: w}
		next.ServeHTTP(c, r)
		c.close()
	})
}

func takesGzip(accept string) bool {
	for _, part := range strings.Split(accept, ",") {
		name, q, _ := strings.Cut(strings.TrimSpace(part), ";")
		if strings.EqualFold(strings.TrimSpace(name), "gzip") {
			q = strings.ReplaceAll(q, " ", "")
			return q != "q=0" && !strings.HasPrefix(q, "q=0.000") && q != "q=0.0" && q != "q=0.00"
		}
	}
	return false
}

// compressor holds an answer back until it knows whether it's worth compressing.
type compressor struct {
	http.ResponseWriter
	status  int
	held    []byte
	gz      *gzip.Writer
	decided bool // the headers are sent
}

// Unwrap lets http.ResponseController reach the connection.
func (c *compressor) Unwrap() http.ResponseWriter { return c.ResponseWriter }

func (c *compressor) WriteHeader(status int) {
	if c.status != 0 {
		return
	}
	if status >= 100 && status < 200 {
		c.ResponseWriter.WriteHeader(status)
		return
	}
	c.status = status
	h := c.Header()
	kind, _, _ := mime.ParseMediaType(h.Get("Content-Type"))
	if status != http.StatusOK || !compressible[kind] || h.Get("Content-Encoding") != "" || h.Get("ETag") != "" || h.Get("Content-Disposition") != "" {
		c.decided = true
		c.ResponseWriter.WriteHeader(status)
		return
	}
	h.Add("Vary", "Accept-Encoding")
}

func (c *compressor) Write(p []byte) (int, error) {
	if c.status == 0 {
		if c.Header().Get("Content-Type") == "" {
			c.Header().Set("Content-Type", http.DetectContentType(p))
		}
		c.WriteHeader(http.StatusOK)
	}
	switch {
	case c.gz != nil:
		return c.gz.Write(p)
	case c.decided:
		return c.ResponseWriter.Write(p)
	case len(c.held)+len(p) < compressFrom:
		c.held = append(c.held, p...)
		return len(p), nil
	}
	c.decided = true
	c.Header().Del("Content-Length")
	c.Header().Del("Accept-Ranges")
	c.Header().Set("Content-Encoding", "gzip")
	c.ResponseWriter.WriteHeader(c.status)
	c.gz = gzips.Get().(*gzip.Writer)
	c.gz.Reset(c.ResponseWriter)
	if _, err := c.gz.Write(c.held); err != nil {
		return 0, err
	}
	c.held = nil
	return c.gz.Write(p)
}

// close sends what's left. An answer cut short by a panic is left cut short.
func (c *compressor) close() {
	switch {
	case c.gz != nil:
		_ = c.gz.Close()
		gzips.Put(c.gz)
	case c.status != 0 && !c.decided:
		c.ResponseWriter.WriteHeader(c.status)
		_, _ = c.ResponseWriter.Write(c.held)
	}
}
