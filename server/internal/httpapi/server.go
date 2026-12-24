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
	"os"
	"path/filepath"
	"runtime"
	"sync/atomic"
	"time"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/backup"
	"monterrey/server/internal/catalogs"
	"monterrey/server/internal/comics"
	"monterrey/server/internal/dictionary"
	"monterrey/server/internal/freecomics"
	"monterrey/server/internal/library"
	"monterrey/server/internal/logbuf"
	"monterrey/server/internal/notices"
	"monterrey/server/internal/pagecache"
	"monterrey/server/internal/recognize"
	"monterrey/server/internal/release"
	"monterrey/server/internal/rwpm"
	"monterrey/server/internal/sources"
	"monterrey/server/internal/store"
	"monterrey/server/internal/tasks"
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
	// SingleSignOn is an OpenID Connect provider to sign in with; it needs PublicURL.
	SingleSignOn *SingleSignOn
	SessionTTL   time.Duration
	// TrustedProxies are reverse proxies whose X-Forwarded-For is believed when they
	// connect, so sign-in limits count each client behind them separately.
	TrustedProxies []netip.Prefix
	// Background is the server lifetime context, for work that outlives a request (scans).
	Background context.Context
	// PageCache holds resized comic pages; New makes one in DataDir/cache/pages (2 GB) if nil.
	PageCache *pagecache.Cache
	// Archives keeps recently read comics open between page requests; New makes
	// one that keeps 8 for 2 minutes if nil.
	Archives *comics.Archives
	// Recognizer reads the text of scanned PDFs; nil means it's off.
	Recognizer *recognize.Recognizer
	// Backups backs up the database; nil means "Back up now" and backup status are off.
	Backups *backup.Scheduler
	// Updates asks whether there's a newer release; nil never does.
	Updates *release.Checker
	// Tasks remembers when the server's housekeeping ran; New makes one if nil.
	Tasks *tasks.Runner
	// Logs holds the last log lines, for Admin; nil means none are kept.
	Logs *logbuf.Buffer
	// MetricsToken opens /metrics; "" turns it off.
	MetricsToken string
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

	// FreeComics fetches what the Manga page offers; nil uses http.DefaultTransport.
	FreeComics *http.Client
	// Online asks sources of books' details and sends notices; nil uses the defaults.
	Online *http.Client
	// Catalogs reaches other servers' catalogs; nil uses the network.
	Catalogs http.RoundTripper

	// warmer reads pages ahead; tests pass their own to wait for it.
	warmer *pageWarmer
}

type api struct {
	Options
	log       *slog.Logger
	pubs      *rwpm.Cache
	userLimit *auth.Limiter // per IP + username
	ipLimit   *auth.Limiter // per IP
	opdsAuth  *opdsAuthState
	signups   *auth.Limiter // new accounts per IP
	codes     *auth.Limiter // second factors per user
	pins      *auth.Limiter // private shelves' PINs per user
	unlocked  unlockedShelves
	passwords *passwordQueue
	sso       *ssoState
	ssoClient *http.Client
	searches  chan struct{} // EPUBs being searched
	warm      *pageWarmer

	dictionaries     *dictionary.Library
	free             *freecomics.Library
	fetches          *comicFetches
	finishes         uploadFinishes
	catalogs         *catalogs.Client
	catalogBooks     *catalogDownloads
	catalogCovers    *pagecache.Cache
	catalogCoversPut atomic.Int64
	catalogPages     *pagecache.Cache
	catalogPagesPut  atomic.Int64
	sources          *sources.Client
	notices          *notices.Sender
	ready            readiness
	tracking         *tracking
	mails            chan struct{} // books being sent by email
}

// access levels for routes
const (
	public = iota
	user
	uploader // may add books
	editor   // may edit books' details
	admin
	opdsReader
	koreaderReader
)

type route struct {
	method, pattern string
	access          int
	handler         func(*api, http.ResponseWriter, *http.Request)
}

// routes is the API surface. TestOpenAPICoversRoutes checks it against api/openapi.yaml.
var routes = []route{
	{"GET", "/healthz", public, (*api).healthz},
	{"GET", "/readyz", public, (*api).readyz},
	{"GET", "/metrics", public, (*api).metrics},
	{"GET", "/api/info", public, (*api).info},
	{"GET", "/api/setup", public, (*api).setupStatus},
	{"POST", "/api/setup", public, (*api).setup},
	{"POST", "/api/auth/login", public, (*api).login},
	{"POST", "/api/auth/join", public, (*api).join},
	{"POST", "/api/auth/register", public, (*api).register},
	{"POST", "/api/auth/logout", user, (*api).logout},
	{"GET", "/api/auth/oidc", public, (*api).ssoStart},
	{"GET", "/api/auth/oidc/callback", public, (*api).ssoCallback},
	{"POST", "/api/auth/oidc/finish", public, (*api).ssoFinish},

	{"GET", "/api/me", user, (*api).me},
	{"POST", "/api/me/password", user, (*api).changePassword},
	{"GET", "/api/me/sign-in", user, (*api).signInOptions},
	{"POST", "/api/me/two-factor", user, (*api).setUpTwoFactor},
	{"POST", "/api/me/two-factor/recovery-codes", user, (*api).newRecoveryCodes},
	{"POST", "/api/me/two-factor/off", user, (*api).turnOffTwoFactor},
	{"POST", "/api/me/identities", user, (*api).ssoLink},
	{"DELETE", "/api/me/identities/{id}", user, (*api).removeIdentity},
	{"GET", "/api/me/devices", user, (*api).devices},
	{"POST", "/api/me/opds-tokens", user, (*api).createOPDSToken},
	{"GET", "/api/me/koreader", user, (*api).koreaderAccount},
	{"POST", "/api/me/koreader", user, (*api).createKoreaderKey},
	{"DELETE", "/api/me/koreader", user, (*api).removeKoreaderKey},
	{"GET", "/api/me/kindle", user, (*api).myKindle},
	{"PUT", "/api/me/kindle", user, (*api).setMyKindle},
	{"GET", "/api/me/tracker", user, (*api).myTracker},
	{"PUT", "/api/me/tracker", user, (*api).connectTracker},
	{"DELETE", "/api/me/tracker", user, (*api).disconnectTracker},
	{"GET", "/api/me/tracker/search", user, (*api).searchTracker},
	{"POST", "/api/me/api-tokens", user, (*api).createAPIToken},
	{"PATCH", "/api/me/devices/{id}", user, (*api).renameDevice},
	{"DELETE", "/api/me/devices/{id}", user, (*api).revokeDevice},
	{"GET", "/api/me/private", user, (*api).privateShelves},
	{"PUT", "/api/me/private", user, (*api).setPrivatePIN},
	{"PATCH", "/api/me/private", user, (*api).markPrivate},
	{"POST", "/api/me/private/unlock", user, (*api).unlockPrivate},
	{"POST", "/api/me/private/lock", user, (*api).lockPrivate},
	{"POST", "/api/me/private/off", user, (*api).turnOffPrivate},
	{"GET", "/api/me/settings", user, (*api).getSettings},
	{"PUT", "/api/me/settings", user, (*api).putSettings},
	{"POST", "/api/me/reading-speed", user, (*api).postReadingSpeed},

	{"GET", "/api/fonts", user, (*api).listFonts},
	{"GET", "/api/fonts/{id}", user, (*api).fontFile},
	{"GET", "/api/dictionaries", user, (*api).listDictionaries},
	{"GET", "/api/dictionaries/lookup", user, (*api).lookUpWord},
	{"GET", "/api/dictionaries/{id}", user, (*api).dictionaryFile},
	{"GET", "/api/words", user, (*api).listWords},
	{"GET", "/api/notes", user, (*api).allNotes},
	{"GET", "/api/manga", user, (*api).mangaPage},
	{"GET", "/api/manga/cover/{id}", user, (*api).mangaCover},
	{"POST", "/api/manga/country", user, (*api).setMangaCountry},
	{"POST", "/api/manga/follow", user, (*api).followManga},
	{"GET", "/api/comics", user, (*api).freeComics},
	{"GET", "/api/comics/cover/{id}", user, (*api).comicCover},
	{"POST", "/api/comics/follow", user, (*api).followComics},
	{"POST", "/api/comics/download", admin, (*api).adminDownloadComic},
	{"GET", "/api/catalogs", user, (*api).listCatalogs},
	{"POST", "/api/catalogs", admin, (*api).addCatalog},
	{"PATCH", "/api/catalogs/{id}", admin, (*api).updateCatalog},
	{"DELETE", "/api/catalogs/{id}", admin, (*api).removeCatalog},
	{"POST", "/api/catalogs/{id}/sign-in", admin, (*api).signInCatalog},
	{"POST", "/api/catalogs/{id}/address", admin, (*api).moveCatalog},
	{"GET", "/api/catalogs/{id}/page", user, (*api).catalogPage},
	{"GET", "/api/catalogs/{id}/search", user, (*api).searchCatalog},
	{"GET", "/api/catalogs/{id}/cover", user, (*api).catalogCover},
	{"GET", "/api/catalogs/{id}/pages/{n}", user, (*api).catalogComicPage},
	{"GET", "/api/catalogs/{id}/file", user, (*api).catalogFile},
	{"POST", "/api/catalogs/{id}/read", uploader, (*api).keepCatalogBook},
	{"GET", "/api/catalog-downloads/{id}", uploader, (*api).catalogDownload},
	{"GET", "/api/libraries", user, (*api).libraries},
	{"GET", "/api/libraries/{id}/cover", user, (*api).libraryCover},
	{"GET", "/api/collections", user, (*api).collections},
	{"PATCH", "/api/collections/{name}", user, (*api).renameCollection},
	{"DELETE", "/api/collections/{name}", user, (*api).deleteCollection},
	{"GET", "/api/home", user, (*api).home},
	{"GET", "/api/home/shelves", user, (*api).homeShelves},
	{"GET", "/api/browse/{role}", user, (*api).browse},
	{"GET", "/api/me/items", user, (*api).userItems},
	{"GET", "/api/me/sessions", user, (*api).sessions},
	{"PUT", "/api/me/items/{kind}/{id}", user, (*api).putUserItem},
	{"GET", "/api/me/history", user, (*api).history},
	{"GET", "/api/me/stats", user, (*api).stats},
	{"GET", "/api/me/stats/export", user, (*api).exportStats},
	{"GET", "/api/lists", user, (*api).readingLists},
	{"POST", "/api/lists", user, (*api).createReadingList},
	{"POST", "/api/lists/import", user, (*api).importReadingList},
	{"GET", "/api/lists/{id}", user, (*api).readingList},
	{"PATCH", "/api/lists/{id}", user, (*api).updateReadingList},
	{"DELETE", "/api/lists/{id}", user, (*api).deleteReadingList},
	{"GET", "/api/sync", user, (*api).syncChanges},
	{"GET", "/api/books", user, (*api).listBooks},
	{"GET", "/api/books/decades", user, (*api).decades},
	{"GET", "/api/books/zip", user, (*api).booksFile},
	{"GET", "/api/series", user, (*api).listSeries},
	{"PUT", "/api/series/{id}/tracker", user, (*api).trackSeries},
	{"DELETE", "/api/series/{id}/tracker", user, (*api).untrackSeries},
	{"GET", "/api/series/{id}", user, (*api).seriesDetail},
	{"GET", "/api/series/{id}/file", user, (*api).seriesFile},
	{"PUT", "/api/series/{id}/state", user, (*api).setSeriesState},
	{"GET", "/api/books/{id}", user, (*api).bookDetail},
	{"GET", "/api/books/{id}/next", user, (*api).nextBook},
	{"PUT", "/api/books/{id}/state", user, (*api).setBookState},
	{"GET", "/api/books/{id}/progress", user, (*api).getProgress},
	{"PUT", "/api/books/{id}/progress", user, (*api).setProgress},
	{"GET", "/api/books/{id}/koreader", user, (*api).bookKoreader},
	{"POST", "/api/books/{id}/kindle", user, (*api).sendToKindle},
	{"GET", "/api/books/{id}/highlights", user, (*api).highlights},
	{"PUT", "/api/books/{id}/highlights/{highlightId}", user, (*api).putHighlight},
	{"PUT", "/api/books/{id}/collection", user, (*api).setCollection},
	{"GET", "/api/books/{id}/marks", user, (*api).marks},
	{"PUT", "/api/books/{id}/marks/{markId}", user, (*api).putMark},
	{"PUT", "/api/books/{id}/words/{wordId}", user, (*api).putWord},
	{"GET", "/api/books/{id}/diary", user, (*api).diary},
	{"PUT", "/api/books/{id}/review", user, (*api).putReview},
	{"PUT", "/api/books/{id}/readings/{readingId}", user, (*api).putReadingDates},
	{"PUT", "/api/books/{id}/sessions/{sessionId}", user, (*api).putSession},
	{"GET", "/api/books/{id}/cover", user, (*api).cover},
	{"GET", "/api/books/{id}/file", user, (*api).file},
	{"GET", "/api/books/{id}/pages", user, (*api).pages},
	{"GET", "/api/books/{id}/pages/{n}", user, (*api).page},
	{"GET", "/api/books/{id}/search", user, (*api).search},
	{"GET", "/api/books/{id}/text/{page}", user, (*api).pageText},
	{"GET", "/api/books/{id}/recognition", user, (*api).recognition},
	{"GET", "/api/books/{id}/pub/manifest.json", user, (*api).manifest},
	{"GET", "/api/books/{id}/pub/{path...}", user, (*api).resource},

	{"GET", "/api/admin/users", admin, (*api).adminUsers},
	{"POST", "/api/admin/users", admin, (*api).adminCreateUser},
	{"POST", "/api/admin/users/{id}/invite", admin, (*api).adminInvite},
	{"GET", "/api/admin/invites", admin, (*api).adminInvites},
	{"POST", "/api/admin/invites", admin, (*api).adminAddInvite},
	{"DELETE", "/api/admin/invites/{id}", admin, (*api).adminRemoveInvite},
	{"POST", "/api/admin/kavita", admin, (*api).adminKavita},
	{"PATCH", "/api/admin/users/{id}", admin, (*api).adminUpdateUser},
	{"DELETE", "/api/admin/users/{id}", admin, (*api).adminDeleteUser},
	{"POST", "/api/admin/users/{id}/password", admin, (*api).adminSetPassword},
	{"GET", "/api/admin/libraries", admin, (*api).adminLibraries},
	{"POST", "/api/admin/libraries", admin, (*api).adminCreateLibrary},
	{"PATCH", "/api/admin/libraries/{id}", admin, (*api).adminUpdateLibrary},
	{"DELETE", "/api/admin/libraries/{id}", admin, (*api).adminRemoveLibrary},
	{"PUT", "/api/admin/libraries/{id}/cover", admin, (*api).adminSetLibraryCover},
	{"DELETE", "/api/admin/libraries/{id}/cover", admin, (*api).adminRemoveLibraryCover},
	{"GET", "/api/admin/folders", admin, (*api).adminFolders},
	{"GET", "/api/admin/libraries/{id}/undated", admin, (*api).adminUndated},
	{"POST", "/api/admin/books/{id}/recognition", admin, (*api).adminRecognise},
	{"POST", "/api/admin/books/{id}/recognition/stop", admin, (*api).adminStopRecognition},
	{"DELETE", "/api/admin/books/{id}/recognition", admin, (*api).adminRemoveRecognition},
	{"PATCH", "/api/admin/books", editor, (*api).adminEditBooks},
	{"POST", "/api/admin/books/hide", admin, (*api).adminHideBooks},
	{"GET", "/api/admin/books/hidden", admin, (*api).adminHiddenBooks},
	{"GET", "/api/admin/books/duplicates", admin, (*api).adminDuplicates},
	{"POST", "/api/admin/books/duplicates", admin, (*api).adminChooseCopy},
	{"GET", "/api/admin/books/{id}", editor, (*api).adminBookDetails},
	{"DELETE", "/api/admin/books/{id}", admin, (*api).adminDeleteBook},
	{"PUT", "/api/admin/books/{id}/file", admin, (*api).adminReplaceFile},
	{"PUT", "/api/admin/books/{id}/cover", editor, (*api).adminSetCover},
	{"DELETE", "/api/admin/books/{id}/cover", editor, (*api).adminResetCover},
	{"PATCH", "/api/admin/series/{id}", editor, (*api).adminEditSeries},
	{"GET", "/api/admin/stats", admin, (*api).adminStats},
	{"GET", "/api/admin/sources", editor, (*api).adminSources},
	{"PUT", "/api/admin/sources/{name}", admin, (*api).adminSetSource},
	{"GET", "/api/admin/sources/{name}/search", editor, (*api).adminSearchSource},
	{"GET", "/api/admin/sources/{name}/matches/{id}", editor, (*api).adminSourceMatch},
	{"GET", "/api/admin/sources/{name}/matches/{id}/cover", editor, (*api).adminSourceCover},
	{"GET", "/api/admin/tracker", admin, (*api).adminTracker},
	{"PUT", "/api/admin/tracker", admin, (*api).adminSetTracker},
	{"GET", "/api/admin/mail", admin, (*api).adminMail},
	{"PUT", "/api/admin/mail", admin, (*api).adminSetMail},
	{"GET", "/api/admin/notices", admin, (*api).adminNotices},
	{"PUT", "/api/admin/notices", admin, (*api).adminSetNotices},
	{"POST", "/api/admin/notices/test", admin, (*api).adminTestNotices},
	{"POST", "/api/admin/uploads", uploader, (*api).adminUpload},
	{"GET", "/api/admin/uploads", uploader, (*api).adminUploads},
	{"POST", "/api/admin/uploads/parts", uploader, (*api).adminStartUpload},
	{"GET", "/api/admin/uploads/{id}", uploader, (*api).adminUploadStatus},
	{"PATCH", "/api/admin/uploads/{id}", uploader, (*api).adminUploadPart},
	{"DELETE", "/api/admin/uploads/{id}", uploader, (*api).adminCancelUpload},
	{"POST", "/api/admin/uploads/{id}/finish", uploader, (*api).adminFinishUpload},
	{"POST", "/api/admin/fonts", admin, (*api).adminUploadFont},
	{"DELETE", "/api/admin/fonts/{id}", admin, (*api).adminRemoveFont},
	{"POST", "/api/admin/dictionaries", admin, (*api).adminAddDictionary},
	{"DELETE", "/api/admin/dictionaries/{id}", admin, (*api).adminRemoveDictionary},
	{"POST", "/api/admin/scan", admin, (*api).adminScan},
	{"GET", "/api/admin/errors", admin, (*api).adminErrors},
	{"POST", "/api/admin/errors/retry", admin, (*api).adminRetryErrors},
	{"GET", "/api/admin/tasks", admin, (*api).adminTasks},
	{"POST", "/api/admin/tasks/{id}/start", admin, (*api).adminStartTask},
	{"GET", "/api/admin/logs", admin, (*api).adminLogs},
	{"GET", "/api/admin/status", admin, (*api).adminStatus},
	{"POST", "/api/admin/backups", admin, (*api).adminBackup},
	{"PUT", "/api/admin/updates", admin, (*api).adminSetUpdates},

	{"GET", "/opds/auth", public, (*api).opdsAuthentication},
	{"GET", "/opds", opdsReader, (*api).opdsFeed},
	{"GET", "/opds/{version}", opdsReader, (*api).opdsFeed},
	{"GET", "/opds/{version}/{section...}", opdsReader, (*api).opdsFeed},
	{"GET", "/opds/books/{id}/cover", opdsReader, (*api).cover},
	{"GET", "/opds/books/{id}/file", opdsReader, (*api).file},
	{"GET", "/opds/books/{id}/page/{n}", opdsReader, (*api).opdsPage},

	{"GET", "/kosync/healthcheck", public, (*api).koreaderHealth},
	{"POST", "/kosync/users/create", public, (*api).koreaderRegister},
	{"GET", "/kosync/users/auth", koreaderReader, (*api).koreaderAuth},
	{"PUT", "/kosync/syncs/progress", koreaderReader, (*api).koreaderPutPlace},
	{"GET", "/kosync/syncs/progress/{document}", koreaderReader, (*api).koreaderGetPlace},
}

// New returns the root handler.
func New(opts Options) http.Handler {
	if opts.Logger == nil {
		opts.Logger = slog.Default()
	}
	if opts.SessionTTL == 0 {
		opts.SessionTTL = 30 * 24 * time.Hour
	}
	if opts.PublicURL == nil {
		opts.SingleSignOn = nil // the provider has nowhere to send people back to
	}
	works := opts.Background != nil
	if opts.Background == nil {
		opts.Background = context.Background()
	}
	if opts.Tasks == nil {
		opts.Tasks = tasks.New(opts.Store, opts.Logger)
	}
	if opts.PageCache == nil {
		opts.PageCache = pagecache.New(filepath.Join(opts.DataDir, "cache", "pages"), 2_000_000_000)
		opts.PageCache.Tasks = opts.Tasks
	}
	if opts.Archives == nil {
		opts.Archives = comics.NewArchives(8, 2*time.Minute)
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
		signups:   auth.NewLimiter(5, time.Hour),
		codes:     auth.NewLimiter(10, 15*time.Minute),
		pins:      auth.NewLimiter(10, 15*time.Minute),
		passwords: newPasswordQueue(),
		sso:       newSSOState(),
		ssoClient: &http.Client{Timeout: 15 * time.Second},
		searches:  make(chan struct{}, max(2, runtime.NumCPU())),
		warm:      opts.warmer,

		dictionaries:  dictionary.NewLibrary(filepath.Join(opts.DataDir, "dictionaries")),
		free:          freecomics.New(filepath.Join(opts.DataDir, "cache", "free-covers"), opts.FreeComics),
		fetches:       &comicFetches{},
		sources:       sources.New(opts.Online),
		catalogs:      catalogs.New(opts.Catalogs),
		catalogBooks:  &catalogDownloads{},
		catalogCovers: pagecache.New(filepath.Join(opts.DataDir, "cache", "catalog-covers"), 200_000_000),
		catalogPages:  pagecache.New(filepath.Join(opts.DataDir, "cache", "catalog-pages"), 500_000_000),
	}
	a.notices = newNotices(a, opts.Online)
	a.mails = make(chan struct{}, 3)
	a.tracking = newTracking(opts.Store, opts.Online, opts.Logger)
	if works {
		go a.tracking.run(opts.Background)
	}
	a.catalogs.SaveGrant = func(ctx context.Context, id, old, secret string) {
		if err := a.Store.SetCatalogSecret(context.WithoutCancel(ctx), id, old, secret); err != nil {
			a.log.Error("catalog token not saved", "err", err)
		}
	}
	if opts.Scanner != nil {
		opts.Scanner.OnAdded(a.booksArrived)
	}
	if opts.DataDir != "" {
		_ = os.RemoveAll(comicStaging(opts.DataDir)) // left by a download the server was stopped in
		_ = os.RemoveAll(catalogStaging(opts.DataDir))
	}
	if a.warm == nil {
		a.warm = newPageWarmer()
	}
	mux := http.NewServeMux()
	for _, rt := range routes {
		h := rt.handler
		var handler http.Handler = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { h(a, w, r) })
		switch rt.access {
		case public:
			handler = a.sameSite(handler)
		case user, uploader, editor, admin:
			handler = a.requireUser(handler, rt.access)
		case opdsReader:
			handler = a.requireOPDS(handler)
		case koreaderReader:
			handler = a.requireKoreader(handler)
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
	return securityHeaders(logRequests(opts.Logger, compress(refuseOldClients(mux))))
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
		"singleSignOn":      a.SingleSignOn.name(),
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
	// A sender that stalls is let go.
	rc := http.NewResponseController(w)
	if rc.SetReadDeadline(time.Now().Add(30*time.Second)) == nil {
		defer func() { _ = rc.SetReadDeadline(time.Time{}) }()
	}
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
			if fi, err := fs.Stat(web, p[1:]); err != nil || fi.IsDir() { // a folder isn't listed
				r = r.Clone(r.Context())
				r.URL.Path = "/"
			}
		}
		switch r.URL.Path {
		case "/manifest.webmanifest":
			w.Header().Set("Content-Type", "application/manifest+json")
			fallthrough
		case "/", "/index.html", "/sw.js": // the same name for every version
			w.Header().Set("Cache-Control", "no-cache")
		default:
			w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
		}
		files.ServeHTTP(w, r)
	})
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

// Unwrap lets http.ResponseController reach the connection.
func (s *statusRecorder) Unwrap() http.ResponseWriter { return s.ResponseWriter }

func (s *statusRecorder) WriteHeader(code int) {
	s.status = code
	s.ResponseWriter.WriteHeader(code)
}

func logRequests(log *slog.Logger, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r)
		if p := r.URL.Path; p == "/healthz" || p == "/readyz" || p == "/metrics" ||
			p == "/api/admin/tasks" && rec.status == http.StatusOK { // the Tasks page asks every few seconds
			return
		}
		log.Info("request", "method", r.Method, "path", r.URL.Path, "status", rec.status, "dur", time.Since(start))
	})
}
