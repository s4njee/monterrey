// Package httpapi wires the HTTP routes for the Monterrey server.
package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"log/slog"
	"net/http"
	"net/netip"
	"net/url"
	"path/filepath"
	"time"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/backup"
	"monterrey/server/internal/library"
	"monterrey/server/internal/pagecache"
	"monterrey/server/internal/rwpm"
	"monterrey/server/internal/store"
)

// Version and Commit are set at build time with -ldflags "-X monterrey/server/internal/httpapi.Version=..."
// (and .Commit=...): the release version, such as 1.2.3 or 1.2.3-rc.1, and the short commit hash.
var (
	Version = "dev"
	Commit  = ""
)

// APIVersion is bumped on breaking API changes; clients compare it on connect.
const APIVersion = 1

type Options struct {
	Logger  *slog.Logger
	Store   *store.Store
	Scanner *library.Scanner
	DataDir string
	// Web holds the built web app (index.html at its root). May be nil in development.
	Web fs.FS
	// Publications, when set, is mounted at /spike/pubs/ (dev-only RWPM harness, spike S0.3.2).
	Publications      http.Handler
	PublicURL         *url.URL
	AllowRegistration bool
	SessionTTL        time.Duration
	// TrustedProxies are reverse proxies whose X-Forwarded-For is believed when they
	// connect, so sign-in limits count each client behind them separately.
	TrustedProxies []netip.Prefix
	// Background is the server lifetime context, for work that outlives a request (scans).
	Background context.Context
	// PageCache holds resized comic pages; New makes one in DataDir/cache/pages (2 GB) if nil.
	PageCache *pagecache.Cache
	// Backups backs up the database; nil means "Back up now" and backup status are off.
	Backups *backup.Scheduler
	// MinFree is the disk space kept free: below it uploads are refused and pages
	// aren't cached. 0 turns the check off.
	MinFree int64
	// StartedAt is when the server started (for the admin page); New uses now if zero.
	StartedAt time.Time
	// LibraryRoot is the folder admins pick library folders from (SRV-2); "" turns adding
	// libraries in the browser off.
	LibraryRoot string
	// UploadsDir is the uploads library's folder, kept apart from libraries added in Admin.
	UploadsDir string
}

type api struct {
	Options
	log       *slog.Logger
	pubs      *rwpm.Cache
	userLimit *auth.Limiter // per IP + username
	ipLimit   *auth.Limiter // per IP
	opdsAuth  *opdsAuthState
}

// access levels for routes
const (
	public = iota
	user
	admin
	opdsReader
)

type route struct {
	method, pattern string
	access          int
	handler         func(*api, http.ResponseWriter, *http.Request)
}

// routes is the API surface. TestOpenAPICoversRoutes checks it against api/openapi.yaml.
var routes = []route{
	{"GET", "/healthz", public, (*api).healthz},
	{"GET", "/api/info", public, (*api).info},
	{"GET", "/api/setup", public, (*api).setupStatus},
	{"POST", "/api/setup", public, (*api).setup},
	{"POST", "/api/auth/login", public, (*api).login},
	{"POST", "/api/auth/register", public, (*api).register},
	{"POST", "/api/auth/logout", user, (*api).logout},

	{"GET", "/api/me", user, (*api).me},
	{"POST", "/api/me/password", user, (*api).changePassword},
	{"GET", "/api/me/devices", user, (*api).devices},
	{"POST", "/api/me/opds-tokens", user, (*api).createOPDSToken},
	{"PATCH", "/api/me/devices/{id}", user, (*api).renameDevice},
	{"DELETE", "/api/me/devices/{id}", user, (*api).revokeDevice},
	{"GET", "/api/me/settings", user, (*api).getSettings},
	{"PUT", "/api/me/settings", user, (*api).putSettings},
	{"POST", "/api/me/reading-speed", user, (*api).postReadingSpeed},

	{"GET", "/api/libraries", user, (*api).libraries},
	{"GET", "/api/collections", user, (*api).collections},
	{"GET", "/api/home", user, (*api).home},
	{"GET", "/api/sync", user, (*api).syncChanges},
	{"GET", "/api/books", user, (*api).listBooks},
	{"GET", "/api/books/decades", user, (*api).decades},
	{"GET", "/api/books/{id}", user, (*api).bookDetail},
	{"PUT", "/api/books/{id}/state", user, (*api).setBookState},
	{"GET", "/api/books/{id}/progress", user, (*api).getProgress},
	{"PUT", "/api/books/{id}/progress", user, (*api).setProgress},
	{"GET", "/api/books/{id}/highlights", user, (*api).highlights},
	{"PUT", "/api/books/{id}/highlights/{highlightId}", user, (*api).putHighlight},
	{"PUT", "/api/books/{id}/collection", user, (*api).setCollection},
	{"PUT", "/api/books/{id}/marks/{markId}", user, (*api).putMark},
	{"GET", "/api/books/{id}/cover", user, (*api).cover},
	{"GET", "/api/books/{id}/file", user, (*api).file},
	{"GET", "/api/books/{id}/pages", user, (*api).pages},
	{"GET", "/api/books/{id}/pages/{n}", user, (*api).page},
	{"GET", "/api/books/{id}/search", user, (*api).search},
	{"GET", "/api/books/{id}/pub/manifest.json", user, (*api).manifest},
	{"GET", "/api/books/{id}/pub/{path...}", user, (*api).resource},

	{"GET", "/api/admin/users", admin, (*api).adminUsers},
	{"POST", "/api/admin/users", admin, (*api).adminCreateUser},
	{"PATCH", "/api/admin/users/{id}", admin, (*api).adminUpdateUser},
	{"DELETE", "/api/admin/users/{id}", admin, (*api).adminDeleteUser},
	{"POST", "/api/admin/users/{id}/password", admin, (*api).adminSetPassword},
	{"GET", "/api/admin/libraries", admin, (*api).adminLibraries},
	{"POST", "/api/admin/libraries", admin, (*api).adminCreateLibrary},
	{"PATCH", "/api/admin/libraries/{id}", admin, (*api).adminUpdateLibrary},
	{"DELETE", "/api/admin/libraries/{id}", admin, (*api).adminRemoveLibrary},
	{"GET", "/api/admin/folders", admin, (*api).adminFolders},
	{"GET", "/api/admin/libraries/{id}/undated", admin, (*api).adminUndated},
	{"POST", "/api/admin/uploads", admin, (*api).adminUpload},
	{"POST", "/api/admin/scan", admin, (*api).adminScan},
	{"GET", "/api/admin/errors", admin, (*api).adminErrors},
	{"GET", "/api/admin/status", admin, (*api).adminStatus},
	{"POST", "/api/admin/backups", admin, (*api).adminBackup},

	{"GET", "/opds", opdsReader, (*api).opdsFeed},
	{"GET", "/opds/{version}", opdsReader, (*api).opdsFeed},
	{"GET", "/opds/{version}/{section...}", opdsReader, (*api).opdsFeed},
	{"GET", "/opds/books/{id}/cover", opdsReader, (*api).cover},
	{"GET", "/opds/books/{id}/file", opdsReader, (*api).file},
	{"GET", "/opds/books/{id}/page/{n}", opdsReader, (*api).opdsPage},
}

// New returns the root handler.
func New(opts Options) http.Handler {
	if opts.Logger == nil {
		opts.Logger = slog.Default()
	}
	if opts.SessionTTL == 0 {
		opts.SessionTTL = 30 * 24 * time.Hour
	}
	if opts.Background == nil {
		opts.Background = context.Background()
	}
	if opts.PageCache == nil {
		opts.PageCache = pagecache.New(filepath.Join(opts.DataDir, "cache", "pages"), 2_000_000_000)
	}
	if opts.StartedAt.IsZero() {
		opts.StartedAt = time.Now()
	}
	a := &api{
		Options:   opts,
		log:       opts.Logger,
		pubs:      rwpm.NewCache(16),
		userLimit: auth.NewLimiter(5, time.Minute),
		ipLimit:   auth.NewLimiter(30, time.Minute),
		opdsAuth:  newOPDSAuth(),
	}
	mux := http.NewServeMux()
	for _, rt := range routes {
		h := rt.handler
		var handler http.Handler = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { h(a, w, r) })
		switch rt.access {
		case user:
			handler = a.requireUser(handler, false)
		case admin:
			handler = a.requireUser(handler, true)
		case opdsReader:
			handler = a.requireOPDS(handler)
		}
		mux.Handle(rt.method+" "+rt.pattern, handler)
	}
	mux.HandleFunc("/api/", func(w http.ResponseWriter, r *http.Request) {
		writeError(w, http.StatusNotFound, "not found")
	})
	if opts.Publications != nil {
		mux.Handle("GET /spike/pubs/", opts.Publications)
	}
	if opts.Web != nil {
		// No method in the pattern: "GET /" would conflict with the "/api/" catch-all.
		mux.Handle("/", spaHandler(opts.Web))
	}
	return securityHeaders(logRequests(opts.Logger, mux))
}

func (a *api) healthz(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	_, _ = w.Write([]byte("ok"))
}

func (a *api) info(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"service":           "monterrey",
		"version":           Version,
		"commit":            Commit,
		"apiVersion":        APIVersion,
		"allowRegistration": a.AllowRegistration,
	})
}

// --- helpers --------------------------------------------------------------------

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

// writeError writes {"error": msg}.
func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}

func (a *api) internal(w http.ResponseWriter, r *http.Request, err error) {
	a.log.Error("request failed", "method", r.Method, "path", r.URL.Path, "err", err)
	writeError(w, http.StatusInternalServerError, "internal error")
}

// readJSON decodes a small JSON body, rejecting unknown fields.
func readJSON(w http.ResponseWriter, r *http.Request, dst any) bool {
	dec := json.NewDecoder(io.LimitReader(r.Body, 1<<20))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON body: "+err.Error())
		return false
	}
	return true
}

func notFound(w http.ResponseWriter, err error) bool {
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not found")
		return true
	}
	return false
}

// spaHandler serves static files and falls back to index.html for client-side routes.
func spaHandler(web fs.FS) http.Handler {
	files := http.FileServerFS(web)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			w.Header().Set("Allow", "GET, HEAD")
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		p := r.URL.Path
		if p != "/" {
			if _, err := fs.Stat(web, p[1:]); err != nil {
				r = r.Clone(r.Context())
				r.URL.Path = "/"
			}
		}
		if r.URL.Path == "/" || r.URL.Path == "/index.html" {
			w.Header().Set("Cache-Control", "no-cache")
		} else {
			w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
		}
		files.ServeHTTP(w, r)
	})
}

func securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "same-origin")
		h.Set("X-Frame-Options", "SAMEORIGIN") // the web reader frames its own EPUB resources
		next.ServeHTTP(w, r)
	})
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (s *statusRecorder) WriteHeader(code int) {
	s.status = code
	s.ResponseWriter.WriteHeader(code)
}

func logRequests(log *slog.Logger, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r)
		if r.URL.Path == "/healthz" {
			return
		}
		log.Info("request", "method", r.Method, "path", r.URL.Path, "status", rec.status, "dur", time.Since(start))
	})
}
