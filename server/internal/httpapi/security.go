package httpapi

import (
	"net/http"
	"strings"
)

// Response policies (backlog B14.4). Books are other people's files, so nothing in one may
// run as the app: what the API sends is never a page that can run scripts, and the web app
// only runs its own.

const (
	// contentPolicy covers everything the API and the catalog send. Opened as a page, a
	// book's chapter keeps its pictures and styles and gets an origin of its own.
	contentPolicy = "default-src 'none'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; " +
		"media-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; sandbox"

	// appPolicy covers the web app. Its EPUB pages are blob: frames, which inherit it, so a
	// book's scripts are refused there too. WebAssembly draws PDFs and AVIF pages.
	appPolicy = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' blob: 'unsafe-inline'; " +
		"img-src 'self' blob: data:; font-src 'self' blob: data:; media-src 'self' blob:; connect-src 'self' blob: data:; " +
		"worker-src 'self' blob:; frame-src 'self' blob:; manifest-src 'self'; object-src 'none'; base-uri 'self'; " +
		"form-action 'self'; frame-ancestors 'self'"
)

func securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "same-origin")
		p := r.URL.Path
		if strings.HasPrefix(p, "/api/") || p == "/opds" || strings.HasPrefix(p, "/opds/") || strings.HasPrefix(p, "/spike/") {
			h.Set("Content-Security-Policy", contentPolicy)
			h.Set("X-Frame-Options", "DENY")
		} else {
			h.Set("Content-Security-Policy", appPolicy)
			h.Set("X-Frame-Options", "SAMEORIGIN")
		}
		next.ServeHTTP(w, r)
	})
}
