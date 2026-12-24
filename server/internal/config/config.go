// Package config loads server settings from environment variables (plan S1.1.2).
package config

import (
	"fmt"
	"log/slog"
	"net"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Library is a named root folder of books.
type Library struct {
	Name string
	// Path is the library's folder, or the folder that holds all its Folders. Book paths
	// are stored relative to it.
	Path string
	// Folders, when set, are the only folders under Path that are scanned (from
	// "Name=/a/one;/a/two").
	Folders []string
	// ComicsOnly indexes comic archives only (MONTERREY_COMIC_LIBRARIES), so the PDFs,
	// pictures and other extras in a comics folder aren't listed as books.
	ComicsOnly bool
}

// Dirs are the folders to scan and watch.
func (l Library) Dirs() []string {
	if len(l.Folders) > 0 {
		return l.Folders
	}
	return []string{l.Path}
}

// Spec is the library's folders as configured, for display.
func (l Library) Spec() string { return strings.Join(l.Dirs(), "; ") }

const UploadsLibrary = "Uploads"

type Config struct {
	Listen    string    // MONTERREY_LISTEN, default ":8080"
	DataDir   string    // MONTERREY_DATA_DIR, default "/data" (database, covers, cache)
	Libraries []Library // MONTERREY_LIBRARIES, optional: "Name=/path,Other=/path;/other/path"
	// LibraryRoot is the folder admins pick library folders from in the browser
	// (MONTERREY_LIBRARY_ROOT, default "/books"; SRV-2). Libraries set in MONTERREY_LIBRARIES
	// can be anywhere.
	LibraryRoot       string
	UploadsDir        string        // MONTERREY_UPLOADS_DIR, optional writable library
	PublicURL         *url.URL      // MONTERREY_PUBLIC_URL, optional; used for absolute links
	WebDir            string        // MONTERREY_WEB_DIR, optional; built web app
	LogLevel          slog.Level    // MONTERREY_LOG_LEVEL, default info
	ScanInterval      time.Duration // MONTERREY_SCAN_INTERVAL, default 6h; 0 disables periodic scans
	MissingGrace      time.Duration // MONTERREY_MISSING_GRACE, default 720h (30 days) before missing books are purged
	Watch             bool          // MONTERREY_WATCH, default true; fsnotify incremental scans
	AllowRegistration bool          // MONTERREY_ALLOW_REGISTRATION, default false
	SessionTTL        time.Duration // MONTERREY_SESSION_TTL, default 720h; web session lifetime
	Discovery         bool          // MONTERREY_DISCOVERY, default true; advertise _monterrey._tcp over mDNS
	Name              string        // MONTERREY_NAME, default "Monterrey on <hostname>"; shown to apps that discover the server
	AdminUser         string        // MONTERREY_ADMIN_USER, optional; creates the first admin when there are no accounts
	AdminPassword     string        // MONTERREY_ADMIN_PASSWORD, required with MONTERREY_ADMIN_USER
	// MONTERREY_TRUSTED_PROXIES, optional: addresses or CIDR ranges of reverse proxies in
	// front of the server ("127.0.0.1", "10.0.0.0/8, ::1"). Their X-Forwarded-For is used
	// to tell clients apart for sign-in limits. Leave empty when clients connect directly.
	TrustedProxies []netip.Prefix

	// An OpenID Connect provider to sign in with, optional. It needs MONTERREY_PUBLIC_URL,
	// where the provider sends people back to.
	OIDCIssuer        string // MONTERREY_OIDC_ISSUER, e.g. https://auth.example.com/application/o/cafe/
	OIDCClientID      string // MONTERREY_OIDC_CLIENT_ID
	OIDCClientSecret  string // MONTERREY_OIDC_CLIENT_SECRET, unless the provider has it as a public client
	OIDCName          string // MONTERREY_OIDC_NAME, default "single sign-on"; shown on the button
	OIDCCreateReaders bool   // MONTERREY_OIDC_CREATE_READERS, default false; someone new there becomes a reader here

	BackupInterval time.Duration // MONTERREY_BACKUP_INTERVAL, default 24h; 0 turns scheduled backups off
	BackupKeep     int           // MONTERREY_BACKUP_KEEP, default 14 backups in DATA_DIR/backups
	// BackupCommand runs after each backup (MONTERREY_BACKUP_COMMAND, optional), to copy it
	// off the machine: a program and its arguments, where {file} is the backup.
	BackupCommand []string
	UpdateCheck   bool   // MONTERREY_UPDATE_CHECK, default true; false never asks GitHub for a newer release
	PageCache     int64  // MONTERREY_PAGE_CACHE, default 2GB of resized comic pages; 0 keeps none
	MetricsToken  string // MONTERREY_METRICS_TOKEN, optional; opens /metrics to whoever sends it
	MinFree       int64  // MONTERREY_MIN_FREE, default 1GB; below it uploads stop and pages aren't cached
	EbookConvert  string // MONTERREY_EBOOK_CONVERT, Calibre's ebook-convert, for Kindle and FB2 books; default: the one installed
	Tesseract     string // MONTERREY_TESSERACT, the program that reads scans; default: tesseract, if it's in PATH
}

// Error names the offending environment variable.
type Error struct {
	Key, Value, Reason string
}

func (e *Error) Error() string {
	return fmt.Sprintf("config: %s=%q: %s", e.Key, e.Value, e.Reason)
}

// Load reads configuration using getenv (os.Getenv in production).
func Load(getenv func(string) string) (Config, error) {
	get := func(key, def string) string {
		if v := strings.TrimSpace(getenv(key)); v != "" {
			return v
		}
		return def
	}
	c := Config{
		Listen:  get("MONTERREY_LISTEN", ":8080"),
		DataDir: get("MONTERREY_DATA_DIR", "/data"),
		WebDir:  get("MONTERREY_WEB_DIR", ""),
		Name:    get("MONTERREY_NAME", defaultName()),
	}
	c.AdminUser = get("MONTERREY_ADMIN_USER", "")
	c.AdminPassword = getenv("MONTERREY_ADMIN_PASSWORD") // not trimmed: spaces may be part of it
	if (c.AdminUser == "") != (c.AdminPassword == "") {
		return c, &Error{"MONTERREY_ADMIN_USER", c.AdminUser, "set MONTERREY_ADMIN_USER and MONTERREY_ADMIN_PASSWORD together"}
	}
	if len(c.Name) > 63 { // a DNS-SD instance name is one DNS label
		return c, &Error{"MONTERREY_NAME", c.Name, "must be at most 63 bytes"}
	}

	if _, _, err := net.SplitHostPort(c.Listen); err != nil {
		return c, &Error{"MONTERREY_LISTEN", c.Listen, "must be host:port or :port"}
	}

	// Without MONTERREY_LIBRARIES, libraries are set up in the browser (SRV-2).
	var libs []Library
	if spec := get("MONTERREY_LIBRARIES", ""); spec != "" {
		var err error
		if libs, err = parseLibraries(spec); err != nil {
			return c, err
		}
	}
	c.Libraries = libs
	c.LibraryRoot = filepath.Clean(get("MONTERREY_LIBRARY_ROOT", "/books"))
	if !filepath.IsAbs(c.LibraryRoot) {
		return c, &Error{"MONTERREY_LIBRARY_ROOT", c.LibraryRoot, "must be an absolute path"}
	}
	if v := get("MONTERREY_COMIC_LIBRARIES", ""); v != "" {
		for _, name := range strings.Split(v, ",") {
			name = strings.TrimSpace(name)
			i := slices.IndexFunc(c.Libraries, func(l Library) bool { return strings.EqualFold(l.Name, name) })
			if i < 0 {
				return c, &Error{"MONTERREY_COMIC_LIBRARIES", v, fmt.Sprintf("%q isn't in MONTERREY_LIBRARIES", name)}
			}
			c.Libraries[i].ComicsOnly = true
		}
	}
	if dir := get("MONTERREY_UPLOADS_DIR", ""); dir != "" {
		if !filepath.IsAbs(dir) {
			return c, &Error{"MONTERREY_UPLOADS_DIR", dir, "must be an absolute path"}
		}
		dir = filepath.Clean(dir)
		for _, lib := range libs {
			if strings.EqualFold(lib.Name, UploadsLibrary) || containsDir(lib.Path, dir) || containsDir(dir, lib.Path) {
				return c, &Error{"MONTERREY_UPLOADS_DIR", dir, "Uploads needs a separate name and folder from MONTERREY_LIBRARIES"}
			}
		}
		if ContainsDir(c.LibraryRoot, dir) || containsDir(dir, c.LibraryRoot) {
			return c, &Error{"MONTERREY_UPLOADS_DIR", dir, "must be outside MONTERREY_LIBRARY_ROOT, where libraries are picked from"}
		}
		c.UploadsDir = dir
		c.Libraries = append(c.Libraries, Library{Name: UploadsLibrary, Path: dir})
	}

	if v := get("MONTERREY_PUBLIC_URL", ""); v != "" {
		u, err := url.Parse(v)
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
			return c, &Error{"MONTERREY_PUBLIC_URL", v, "must be an absolute http(s) URL"}
		}
		c.PublicURL = u
	}

	c.OIDCIssuer, c.OIDCClientID = get("MONTERREY_OIDC_ISSUER", ""), get("MONTERREY_OIDC_CLIENT_ID", "")
	c.OIDCClientSecret, c.OIDCName = get("MONTERREY_OIDC_CLIENT_SECRET", ""), get("MONTERREY_OIDC_NAME", "single sign-on")
	if (c.OIDCIssuer == "") != (c.OIDCClientID == "") {
		return c, &Error{"MONTERREY_OIDC_ISSUER", c.OIDCIssuer, "set MONTERREY_OIDC_ISSUER and MONTERREY_OIDC_CLIENT_ID together"}
	}
	if c.OIDCIssuer != "" {
		if u, err := url.Parse(c.OIDCIssuer); err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
			return c, &Error{"MONTERREY_OIDC_ISSUER", c.OIDCIssuer, "must be an absolute http(s) URL"}
		}
		if c.PublicURL == nil {
			return c, &Error{"MONTERREY_OIDC_ISSUER", c.OIDCIssuer, "needs MONTERREY_PUBLIC_URL, where the provider sends people back to"}
		}
	}

	c.EbookConvert = get("MONTERREY_EBOOK_CONVERT", "")
	c.Tesseract = get("MONTERREY_TESSERACT", "")
	c.MetricsToken = get("MONTERREY_METRICS_TOKEN", "")
	if c.MetricsToken != "" && len(c.MetricsToken) < 16 {
		return c, &Error{"MONTERREY_METRICS_TOKEN", "…", "must be at least 16 characters"}
	}

	if v := get("MONTERREY_TRUSTED_PROXIES", ""); v != "" {
		proxies, err := parseProxies(v)
		if err != nil {
			return c, err
		}
		c.TrustedProxies = proxies
	}

	if err := c.LogLevel.UnmarshalText([]byte(get("MONTERREY_LOG_LEVEL", "info"))); err != nil {
		return c, &Error{"MONTERREY_LOG_LEVEL", getenv("MONTERREY_LOG_LEVEL"), "must be debug, info, warn or error"}
	}

	durations := []struct {
		key, def string
		dst      *time.Duration
	}{
		{"MONTERREY_SCAN_INTERVAL", "6h", &c.ScanInterval},
		{"MONTERREY_MISSING_GRACE", "720h", &c.MissingGrace},
		{"MONTERREY_SESSION_TTL", "720h", &c.SessionTTL},
		{"MONTERREY_BACKUP_INTERVAL", "24h", &c.BackupInterval},
	}
	for _, d := range durations {
		v := get(d.key, d.def)
		parsed, err := time.ParseDuration(v)
		if err != nil || parsed < 0 {
			return c, &Error{d.key, v, "must be a non-negative duration like 6h or 30m"}
		}
		*d.dst = parsed
	}

	keep := get("MONTERREY_BACKUP_KEEP", "14")
	if n, err := strconv.Atoi(keep); err != nil || n < 1 || n > 1000 {
		return c, &Error{"MONTERREY_BACKUP_KEEP", keep, "must be a whole number from 1 to 1000"}
	} else {
		c.BackupKeep = n
	}

	if v := get("MONTERREY_BACKUP_COMMAND", ""); v != "" {
		words, err := splitWords(v)
		if err != nil || len(words) == 0 || words[0] == "" {
			return c, &Error{"MONTERREY_BACKUP_COMMAND", "…", "must be a program and its arguments, with every quote closed"}
		}
		c.BackupCommand = words
	}

	sizes := []struct {
		key, def string
		dst      *int64
	}{
		{"MONTERREY_PAGE_CACHE", "2GB", &c.PageCache},
		{"MONTERREY_MIN_FREE", "1GB", &c.MinFree},
	}
	for _, sz := range sizes {
		v := get(sz.key, sz.def)
		n, err := ParseSize(v)
		if err != nil {
			return c, &Error{sz.key, v, "must be a size like 500MB or 2GB (or 0)"}
		}
		*sz.dst = n
	}

	bools := []struct {
		key, def string
		dst      *bool
	}{
		{"MONTERREY_WATCH", "true", &c.Watch},
		{"MONTERREY_ALLOW_REGISTRATION", "false", &c.AllowRegistration},
		{"MONTERREY_DISCOVERY", "true", &c.Discovery},
		{"MONTERREY_OIDC_CREATE_READERS", "false", &c.OIDCCreateReaders},
		{"MONTERREY_UPDATE_CHECK", "true", &c.UpdateCheck},
	}
	for _, b := range bools {
		v := get(b.key, b.def)
		parsed, err := strconv.ParseBool(v)
		if err != nil {
			return c, &Error{b.key, v, "must be true or false"}
		}
		*b.dst = parsed
	}
	return c, nil
}

// splitWords splits a command into words as a shell does, with '…', "…" and backslashes, but
// nothing else a shell does: there is none in the server's image.
func splitWords(s string) ([]string, error) {
	var words []string
	var word strings.Builder
	var quote rune
	in, escaped := false, false // in a word; after a backslash
	for _, r := range s {
		switch {
		case escaped:
			if quote == '"' && r != '"' && r != '\\' {
				word.WriteByte('\\')
			}
			word.WriteRune(r)
			escaped = false
		case r == '\\' && quote != '\'':
			in, escaped = true, true
		case quote != 0:
			if r == quote {
				quote = 0
			} else {
				word.WriteRune(r)
			}
		case r == '\'' || r == '"':
			in, quote = true, r
		case r == ' ' || r == '\t' || r == '\n':
			if in {
				words = append(words, word.String())
				word.Reset()
				in = false
			}
		default:
			in = true
			word.WriteRune(r)
		}
	}
	if quote != 0 || escaped {
		return nil, fmt.Errorf("unfinished quote")
	}
	if in {
		words = append(words, word.String())
	}
	return words, nil
}

func defaultName() string {
	host, err := os.Hostname()
	if err != nil || host == "" {
		return "Monterrey"
	}
	host, _, _ = strings.Cut(host, ".")
	return "Monterrey on " + host
}

func containsDir(parent, child string) bool {
	rel, err := filepath.Rel(parent, child)
	return err == nil && filepath.IsLocal(rel)
}

// LibraryFromSpec reads one library's folders as Spec writes them ("/a; /b"), for
// libraries kept in the database.
func LibraryFromSpec(name, spec string) (Library, error) {
	libs, err := parseLibraries("x=" + spec)
	if err != nil {
		return Library{}, err
	}
	lib := libs[0]
	lib.Name = name
	return lib, nil
}

// ContainsDir reports whether child is parent or inside it (both absolute and clean).
func ContainsDir(parent, child string) bool { return parent == child || containsDir(parent, child) }

func parseLibraries(spec string) ([]Library, error) {
	var libs []Library
	seen := map[string]bool{}
	for _, part := range strings.Split(spec, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		name, paths, ok := strings.Cut(part, "=")
		name = strings.TrimSpace(name)
		if !ok || name == "" || strings.TrimSpace(paths) == "" {
			return nil, &Error{"MONTERREY_LIBRARIES", spec, fmt.Sprintf("entry %q must look like Name=/absolute/path", part)}
		}
		var dirs []string
		for _, path := range strings.Split(paths, ";") {
			path = strings.TrimSpace(path)
			if path == "" {
				continue
			}
			if !filepath.IsAbs(path) {
				return nil, &Error{"MONTERREY_LIBRARIES", spec, fmt.Sprintf("path %q must be absolute", path)}
			}
			path = filepath.Clean(path)
			for _, d := range dirs {
				if d == path || containsDir(d, path) || containsDir(path, d) {
					return nil, &Error{"MONTERREY_LIBRARIES", spec, fmt.Sprintf("%q and %q overlap", d, path)}
				}
			}
			dirs = append(dirs, path)
		}
		if seen[strings.ToLower(name)] {
			return nil, &Error{"MONTERREY_LIBRARIES", spec, fmt.Sprintf("library name %q is used twice", name)}
		}
		seen[strings.ToLower(name)] = true
		lib := Library{Name: name, Path: dirs[0]}
		if len(dirs) > 1 {
			lib.Path, lib.Folders = commonParent(dirs), dirs
		}
		libs = append(libs, lib)
	}
	if len(libs) == 0 {
		return nil, &Error{"MONTERREY_LIBRARIES", spec, "no libraries configured"}
	}
	return libs, nil
}

// commonParent is the deepest folder that holds all of dirs (absolute, cleaned, none
// inside another).
func commonParent(dirs []string) string {
	parent := filepath.Dir(dirs[0])
	for _, d := range dirs[1:] {
		for !containsDir(parent, d) {
			parent = filepath.Dir(parent)
		}
	}
	return parent
}

// parseProxies reads a comma-separated list of addresses and CIDR ranges.
func parseProxies(spec string) ([]netip.Prefix, error) {
	var out []netip.Prefix
	for _, part := range strings.Split(spec, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		if p, err := netip.ParsePrefix(part); err == nil {
			out = append(out, p.Masked())
			continue
		}
		addr, err := netip.ParseAddr(part)
		if err != nil || addr.Zone() != "" {
			return nil, &Error{"MONTERREY_TRUSTED_PROXIES", spec, fmt.Sprintf("%q is not an IP address or CIDR range", part)}
		}
		addr = addr.Unmap()
		out = append(out, netip.PrefixFrom(addr, addr.BitLen()))
	}
	return out, nil
}

// ParseSize reads a size such as "2GB", "500 MB", "1.5GiB" or "1048576" (bytes).
// KB, MB, GB and TB are powers of 1000; KiB, MiB, GiB and TiB are powers of 1024.
func ParseSize(v string) (int64, error) {
	s := strings.TrimSpace(v)
	i := len(s)
	for i > 0 && (s[i-1] < '0' || s[i-1] > '9') {
		i--
	}
	num, unit := strings.TrimSpace(s[:i]), strings.ToUpper(strings.TrimSpace(s[i:]))
	mult := map[string]float64{
		"": 1, "B": 1,
		"KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12,
		"KIB": 1 << 10, "MIB": 1 << 20, "GIB": 1 << 30, "TIB": 1 << 40,
	}[unit]
	f, err := strconv.ParseFloat(num, 64)
	if mult == 0 || err != nil || f < 0 || f*mult > 1<<62 {
		return 0, fmt.Errorf("bad size %q", v)
	}
	return int64(f * mult), nil
}

// FromEnv loads configuration from the process environment.
func FromEnv() (Config, error) { return Load(os.Getenv) }
