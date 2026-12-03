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
	"strconv"
	"strings"
	"time"
)

// Library is a named root folder of books.
type Library struct {
	Name string
	Path string
}

const UploadsLibrary = "Uploads"

type Config struct {
	Listen            string        // MONTERREY_LISTEN, default ":8080"
	DataDir           string        // MONTERREY_DATA_DIR, default "/data" (database, covers, cache)
	Libraries         []Library     // MONTERREY_LIBRARIES, "Name=/path,Other=/path"; default "Library=/books"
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

	libs, err := parseLibraries(get("MONTERREY_LIBRARIES", "Library=/books"))
	if err != nil {
		return c, err
	}
	c.Libraries = libs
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
	}
	for _, d := range durations {
		v := get(d.key, d.def)
		parsed, err := time.ParseDuration(v)
		if err != nil || parsed < 0 {
			return c, &Error{d.key, v, "must be a non-negative duration like 6h or 30m"}
		}
		*d.dst = parsed
	}

	bools := []struct {
		key, def string
		dst      *bool
	}{
		{"MONTERREY_WATCH", "true", &c.Watch},
		{"MONTERREY_ALLOW_REGISTRATION", "false", &c.AllowRegistration},
		{"MONTERREY_DISCOVERY", "true", &c.Discovery},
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

func parseLibraries(spec string) ([]Library, error) {
	var libs []Library
	seen := map[string]bool{}
	for _, part := range strings.Split(spec, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		name, path, ok := strings.Cut(part, "=")
		name, path = strings.TrimSpace(name), strings.TrimSpace(path)
		if !ok || name == "" || path == "" {
			return nil, &Error{"MONTERREY_LIBRARIES", spec, fmt.Sprintf("entry %q must look like Name=/absolute/path", part)}
		}
		if !filepath.IsAbs(path) {
			return nil, &Error{"MONTERREY_LIBRARIES", spec, fmt.Sprintf("path %q must be absolute", path)}
		}
		if seen[strings.ToLower(name)] {
			return nil, &Error{"MONTERREY_LIBRARIES", spec, fmt.Sprintf("library name %q is used twice", name)}
		}
		seen[strings.ToLower(name)] = true
		libs = append(libs, Library{Name: name, Path: filepath.Clean(path)})
	}
	if len(libs) == 0 {
		return nil, &Error{"MONTERREY_LIBRARIES", spec, "no libraries configured"}
	}
	return libs, nil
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

// FromEnv loads configuration from the process environment.
func FromEnv() (Config, error) { return Load(os.Getenv) }
