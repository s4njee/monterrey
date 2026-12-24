// Command monterrey runs the Monterrey library server.
package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"
	"unicode/utf8"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/backup"
	"monterrey/server/internal/config"
	"monterrey/server/internal/convert"
	"monterrey/server/internal/datadir"
	"monterrey/server/internal/discovery"
	"monterrey/server/internal/httpapi"
	"monterrey/server/internal/library"
	"monterrey/server/internal/logbuf"
	"monterrey/server/internal/pagecache"
	"monterrey/server/internal/pdfdoc"
	"monterrey/server/internal/recognize"
	"monterrey/server/internal/release"
	"monterrey/server/internal/rwpm"
	"monterrey/server/internal/store"
	"monterrey/server/internal/tasks"
)

func main() {
	cfg, err := config.FromEnv()

	// `monterrey healthcheck` probes the local server; used by the container
	// HEALTHCHECK because the distroless image has no shell or curl.
	if len(os.Args) > 1 && os.Args[1] == "healthcheck" {
		listen := cfg.Listen
		if listen == "" {
			listen = ":8080"
		}
		os.Exit(healthcheck(listen))
	}

	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	// `monterrey backup` copies the database now (safe while the server runs);
	// `monterrey restore <file>` puts a backup back (with the server stopped).
	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "backup":
			os.Exit(backupCommand(cfg))
		case "restore":
			os.Exit(restoreCommand(cfg, os.Args[2:]))
		}
	}
	// Admin shows the last lines, without what's secret in them.
	logs := logbuf.New(cfg.AdminPassword, cfg.MetricsToken)
	log := slog.New(slog.NewJSONHandler(io.MultiWriter(os.Stdout, logs), &slog.HandlerOptions{Level: cfg.LogLevel}))
	if err := run(cfg, log, logs); err != nil {
		log.Error("fatal", "err", err)
		os.Exit(1)
	}
}

func run(cfg config.Config, log *slog.Logger, logs *logbuf.Buffer) error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	if err := os.MkdirAll(cfg.DataDir, 0o755); err != nil {
		return fmt.Errorf("data dir: %w", err)
	}
	unlock, err := datadir.Lock(cfg.DataDir)
	if errors.Is(err, datadir.ErrLocked) {
		return fmt.Errorf("%s: %w (stop the other server first)", cfg.DataDir, err)
	}
	if err != nil {
		return fmt.Errorf("data dir lock: %w", err)
	}
	defer unlock()
	if cfg.UploadsDir != "" {
		if err := os.MkdirAll(cfg.UploadsDir, 0o755); err != nil {
			return fmt.Errorf("MONTERREY_UPLOADS_DIR: %w", err)
		}
	}
	// PDFium is compiled on the first PDF; keeping the result makes later starts quick.
	pdfdoc.CacheDir = filepath.Join(cfg.DataDir, "cache", "pdfium")
	st, err := openDatabase(ctx, cfg.DataDir, log)
	if err != nil {
		return fmt.Errorf("database: %w", err)
	}
	defer st.Close()

	if cfg.AdminUser != "" {
		if err := bootstrapAdmin(ctx, st, cfg.AdminUser, cfg.AdminPassword, log); err != nil {
			return fmt.Errorf("MONTERREY_ADMIN_USER: %w", err)
		}
	}

	envLibs := make([]store.EnvLibrary, 0, len(cfg.Libraries))
	for _, l := range cfg.Libraries {
		kind := store.KindBooks
		if l.ComicsOnly {
			kind = store.KindComics
		}
		envLibs = append(envLibs, store.EnvLibrary{Name: l.Name, Root: l.Spec(), Kind: kind})
	}
	ids, err := st.SyncLibraries(ctx, envLibs)
	if err != nil {
		return fmt.Errorf("libraries: %w", err)
	}
	// Every library's settings from Admin: formats, exclude patterns and watching.
	active, err := st.ActiveLibraries(ctx)
	if err != nil {
		return fmt.Errorf("libraries: %w", err)
	}
	options := map[int64]store.LibraryOptions{}
	kinds := map[int64]string{}
	for _, l := range active {
		options[l.ID] = l.LibraryOptions
		kinds[l.ID] = l.Kind
	}
	var roots []library.Root
	for _, l := range cfg.Libraries {
		roots = append(roots, library.Root{
			ID: ids[l.Name], Name: l.Name, Path: l.Path, Folders: l.Folders, ComicsOnly: l.ComicsOnly,
			Writable: cfg.UploadsDir != "" && l.Name == config.UploadsLibrary,
		}.WithOptions(options[ids[l.Name]]).WithKind(kinds[ids[l.Name]]))
	}
	// Libraries set up in Admin (SRV-2).
	for _, l := range active {
		if l.Source != store.SourceWeb {
			continue
		}
		lib, err := config.LibraryFromSpec(l.Name, l.Root)
		if err != nil {
			log.Error("library folders can't be read; fix or remove it in Admin", "library", l.Name, "folders", l.Root, "err", err)
			continue
		}
		roots = append(roots, library.Root{ID: l.ID, Name: l.Name, Path: lib.Path, Folders: lib.Folders}.
			WithOptions(l.LibraryOptions).WithKind(l.Kind))
	}
	for _, r := range roots {
		for _, dir := range r.Dirs() {
			if fi, err := os.Stat(dir); err != nil || !fi.IsDir() {
				log.Warn("library folder is not available yet", "library", r.Name, "path", dir)
			}
		}
	}
	if len(roots) == 0 {
		log.Info("no libraries yet: an admin adds them in the browser under Admin, from folders in MONTERREY_LIBRARY_ROOT",
			"root", cfg.LibraryRoot)
	}
	scanner := library.NewScanner(st, cfg.DataDir, roots, log, cfg.MissingGrace)
	scanner.Converter = convert.New(filepath.Join(cfg.DataDir, "converted"), cfg.EbookConvert)
	runner := tasks.New(st, log)
	scanner.Tasks = runner
	go scanner.Run(ctx, cfg.Watch, cfg.ScanInterval)

	backups := &backup.Scheduler{
		DB: st.DB, Dir: filepath.Join(cfg.DataDir, "backups"), Keep: cfg.BackupKeep, Interval: cfg.BackupInterval, Log: log, Tasks: runner,
		Command: cfg.BackupCommand,
	}
	backedUp := make(chan struct{})
	go func() {
		defer close(backedUp)
		backups.Run(ctx, 10*time.Minute)
	}()
	updates := &release.Checker{Store: st, Tasks: runner, Log: log, Off: !cfg.UpdateCheck}
	go updates.Run(ctx, 10*time.Minute)
	pages := pagecache.New(filepath.Join(cfg.DataDir, "cache", "pages"), cfg.PageCache)
	pages.Tasks = runner
	go pages.Run(ctx, 10*time.Minute, log)

	// Text from scanned PDFs, when Tesseract is installed (B6.8).
	recognizer := recognize.New(st, scanner, cfg.Tesseract, log)
	go recognizer.Run(ctx)

	var web fs.FS
	if cfg.WebDir != "" {
		web = os.DirFS(cfg.WebDir)
	}
	var spike http.Handler
	if dir := os.Getenv("MONTERREY_SPIKE_LIBRARY"); dir != "" {
		lib, err := rwpm.NewLibrary(dir)
		if err != nil {
			return fmt.Errorf("spike library: %w", err)
		}
		spike = lib.Handler("/spike/pubs")
		log.Warn("serving dev-only spike library", "dir", dir)
	}

	var sso *httpapi.SingleSignOn
	if cfg.OIDCIssuer != "" {
		sso = &httpapi.SingleSignOn{Issuer: cfg.OIDCIssuer, ClientID: cfg.OIDCClientID, ClientSecret: cfg.OIDCClientSecret,
			Name: cfg.OIDCName, CreateReaders: cfg.OIDCCreateReaders}
	}
	srv := &http.Server{
		Addr: cfg.Listen,
		Handler: httpapi.New(httpapi.Options{
			Logger: log, Store: st, Scanner: scanner, DataDir: cfg.DataDir, Web: web, Publications: spike,
			SingleSignOn: sso, PublicURL: cfg.PublicURL, AllowRegistration: cfg.AllowRegistration, SessionTTL: cfg.SessionTTL, Background: ctx,
			TrustedProxies: cfg.TrustedProxies, PageCache: pages, Backups: backups, Updates: updates, Recognizer: recognizer, MinFree: cfg.MinFree,
			Tasks: runner, Logs: logs, MetricsToken: cfg.MetricsToken,
			LibraryRoot: cfg.LibraryRoot, UploadsDir: cfg.UploadsDir,
		}),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       2 * time.Minute,
	}
	errc := make(chan error, 1)
	go func() {
		log.Info("listening", "addr", cfg.Listen, "version", httpapi.Version, "libraries", len(roots))
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			errc <- err
		}
	}()

	advertised := make(chan struct{})
	if !cfg.Discovery {
		close(advertised)
	} else {
		port, err := discovery.Port(cfg.Listen)
		if err != nil {
			return fmt.Errorf("MONTERREY_LISTEN: %w", err)
		}
		public := ""
		if cfg.PublicURL != nil {
			public = cfg.PublicURL.String()
		}
		go func() {
			defer close(advertised)
			discovery.Run(ctx, discovery.Options{
				Name: cfg.Name, Port: port, Version: httpapi.Version, URL: public,
			}, log, 30*time.Second)
		}()
	}

	select {
	case err := <-errc:
		return err
	case <-ctx.Done():
	}
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	err = srv.Shutdown(shutdownCtx)
	select { // record a backup's copy that just finished, before the database closes
	case <-backedUp:
	case <-time.After(2 * time.Second):
	}
	select { // let the mDNS goodbye go out so apps drop the server at once
	case <-advertised:
	case <-time.After(2 * time.Second):
	}
	return err
}

// bootstrapAdmin creates the first admin from MONTERREY_ADMIN_USER/PASSWORD when the
// server has no accounts yet, so it is usable without the web setup page. It never
// changes an existing account. The operator chose the password explicitly, so the
// minimum length that web setup enforces only warns here.
func bootstrapAdmin(ctx context.Context, st *store.Store, username, password string, log *slog.Logger) error {
	if err := auth.ValidateUsername(username); err != nil {
		return err
	}
	if len(password) > 1024 {
		return errors.New("MONTERREY_ADMIN_PASSWORD is too long")
	}
	hash, err := auth.HashPassword(password)
	if err != nil {
		return err
	}
	u, err := st.CreateFirstAdmin(ctx, username, hash)
	if errors.Is(err, store.ErrConflict) {
		log.Info("admin from MONTERREY_ADMIN_USER not created: accounts already exist", "username", username)
		return nil
	}
	if err != nil {
		return err
	}
	log.Info("first admin created from MONTERREY_ADMIN_USER", "username", u.Username)
	if utf8.RuneCountInString(password) < auth.MinPasswordLen {
		log.Warn("MONTERREY_ADMIN_PASSWORD is shorter than the usual minimum; anyone on the network who guesses it gets admin access",
			"minimum", auth.MinPasswordLen)
	}
	return nil
}

// backupCommand writes a backup of the database to DATA_DIR/backups and prints its path.
// It reads the database without changing it, so it's safe while the server runs.
func backupCommand(cfg config.Config) int {
	dbPath := filepath.Join(cfg.DataDir, "monterrey.db")
	if _, err := os.Stat(dbPath); err != nil {
		fmt.Fprintf(os.Stderr, "monterrey backup: no database at %s\n", dbPath)
		return 1
	}
	db, err := sql.Open("sqlite", "file:"+dbPath+"?mode=ro&_pragma=busy_timeout(10000)")
	if err != nil {
		fmt.Fprintln(os.Stderr, "monterrey backup:", err)
		return 1
	}
	defer db.Close()
	dir := filepath.Join(cfg.DataDir, "backups")
	info, err := backup.Create(context.Background(), db, dir, cfg.BackupKeep, time.Now())
	if err != nil {
		fmt.Fprintln(os.Stderr, "monterrey backup:", err)
		return 1
	}
	fmt.Printf("%s (%d bytes)\n", filepath.Join(dir, info.Name), info.Size)
	return 0
}

// restoreCommand replaces the database with a backup. The server must be stopped; the
// database it replaces is kept beside it.
func restoreCommand(cfg config.Config, args []string) int {
	if len(args) != 1 {
		fmt.Fprintln(os.Stderr, "usage: monterrey restore <backup file>  (the server must be stopped)")
		return 2
	}
	release, err := datadir.Lock(cfg.DataDir)
	if errors.Is(err, datadir.ErrLocked) {
		fmt.Fprintf(os.Stderr, "monterrey restore: the server is running on %s. Stop it first, then run restore again.\n", cfg.DataDir)
		return 1
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "monterrey restore:", err)
		return 1
	}
	defer release()
	dbPath := filepath.Join(cfg.DataDir, "monterrey.db")
	kept, err := backup.Restore(context.Background(), args[0], dbPath, store.LatestSchema(), time.Now())
	if err != nil {
		fmt.Fprintln(os.Stderr, "monterrey restore:", err)
		return 1
	}
	fmt.Printf("Restored %s to %s.\n", args[0], dbPath)
	if kept != "" {
		fmt.Printf("The database it replaced is kept at %s.\n", kept)
	}
	fmt.Println("Start the server again.")
	return 0
}

func healthcheck(addr string) int {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return 1
	}
	if host == "" || host == "0.0.0.0" || host == "::" {
		host = "127.0.0.1"
	}
	client := http.Client{Timeout: 3 * time.Second}
	res, err := client.Get("http://" + net.JoinHostPort(host, port) + "/healthz")
	if err != nil {
		return 1
	}
	res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return 1
	}
	return 0
}
