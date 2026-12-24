package config

import (
	"errors"
	"fmt"
	"slices"
	"strings"
	"testing"
	"time"
)

func env(m map[string]string) func(string) string { return func(k string) string { return m[k] } }

func TestDefaults(t *testing.T) {
	c, err := Load(env(nil))
	if err != nil {
		t.Fatal(err)
	}
	if c.Listen != ":8080" || c.DataDir != "/data" || c.ScanInterval != 6*time.Hour || !c.Watch || c.AllowRegistration {
		t.Fatalf("unexpected defaults: %+v", c)
	}
	// Libraries are set up in the browser unless MONTERREY_LIBRARIES names them (SRV-2).
	if len(c.Libraries) != 0 || c.LibraryRoot != "/books" {
		t.Fatalf("libraries = %+v, root %q", c.Libraries, c.LibraryRoot)
	}
	if _, err := Load(env(map[string]string{"MONTERREY_LIBRARY_ROOT": "books"})); err == nil {
		t.Fatal("a relative library root was accepted")
	}
	lib, err := LibraryFromSpec("Marvel", "/comics/a; /comics/b")
	if err != nil || lib.Name != "Marvel" || lib.Path != "/comics" || !slices.Equal(lib.Dirs(), []string{"/comics/a", "/comics/b"}) {
		t.Fatalf("LibraryFromSpec = %+v, %v", lib, err)
	}
}

func TestLibraries(t *testing.T) {
	c, err := Load(env(map[string]string{"MONTERREY_LIBRARIES": "Books=/books/Books/, Comics=/books/Comics"}))
	if err != nil {
		t.Fatal(err)
	}
	if len(c.Libraries) != 2 || c.Libraries[0].Path != "/books/Books" || c.Libraries[1].Name != "Comics" {
		t.Fatalf("libraries = %+v", c.Libraries)
	}
}

func TestLibraryFolders(t *testing.T) {
	c, err := Load(env(map[string]string{
		"MONTERREY_LIBRARIES":       "Books=/books, Marvel=/comics/Marvel; /comics/Chronology 01 (1939-1949)/ ;/comics/old/Chronology 02",
		"MONTERREY_COMIC_LIBRARIES": "marvel",
	}))
	if err != nil {
		t.Fatal(err)
	}
	m := c.Libraries[1]
	want := []string{"/comics/Marvel", "/comics/Chronology 01 (1939-1949)", "/comics/old/Chronology 02"}
	if m.Name != "Marvel" || m.Path != "/comics" || !slices.Equal(m.Folders, want) || !slices.Equal(m.Dirs(), want) || !m.ComicsOnly {
		t.Fatalf("Marvel = %+v", m)
	}
	if b := c.Libraries[0]; b.ComicsOnly || !slices.Equal(b.Dirs(), []string{"/books"}) {
		t.Fatalf("Books = %+v", b)
	}
	if one, _ := Load(env(map[string]string{"MONTERREY_LIBRARIES": "A=/x/y;"})); one.Libraries[0].Path != "/x/y" || one.Libraries[0].Folders != nil {
		t.Fatalf("one folder = %+v", one.Libraries[0])
	}
	for key, spec := range map[string][2]string{
		"overlapping":   {"A=/comics;/comics/Marvel", ""},
		"duplicate":     {"A=/comics/x;/comics/x/", ""},
		"relative":      {"A=/comics/x;comics/y", ""},
		"unknown comic": {"A=/a", "B"},
	} {
		_, err := Load(env(map[string]string{"MONTERREY_LIBRARIES": spec[0], "MONTERREY_COMIC_LIBRARIES": spec[1]}))
		var ce *Error
		if !errors.As(err, &ce) {
			t.Errorf("%s: got %v", key, err)
		}
	}
}

func TestUploadsDirectory(t *testing.T) {
	c, err := Load(env(map[string]string{"MONTERREY_UPLOADS_DIR": "/data/uploads/"}))
	if err != nil || len(c.Libraries) != 1 || c.Libraries[0].Name != UploadsLibrary || c.Libraries[0].Path != c.UploadsDir ||
		c.UploadsDir != "/data/uploads" {
		t.Fatalf("upload configuration: %+v, %v", c, err)
	}
	for _, dir := range []string{"relative", "/books", "/books/uploads", "/"} {
		_, err := Load(env(map[string]string{"MONTERREY_UPLOADS_DIR": dir}))
		var ce *Error
		if !errors.As(err, &ce) || ce.Key != "MONTERREY_UPLOADS_DIR" {
			t.Errorf("MONTERREY_UPLOADS_DIR=%q: got %v", dir, err)
		}
	}
}

func TestErrorsNameTheKey(t *testing.T) {
	cases := map[string]string{
		"MONTERREY_LIBRARIES":     "Books=relative/path",
		"MONTERREY_SCAN_INTERVAL": "often",
		"MONTERREY_WATCH":         "maybe",
		"MONTERREY_LISTEN":        "8080",
		"MONTERREY_PUBLIC_URL":    "reader.local",
		"MONTERREY_LOG_LEVEL":     "loud",
	}
	for key, val := range cases {
		_, err := Load(env(map[string]string{key: val}))
		var ce *Error
		if !errors.As(err, &ce) || ce.Key != key {
			t.Errorf("%s=%s: got %v, want an error naming the key", key, val, err)
		}
	}
	_, err := Load(env(map[string]string{"MONTERREY_LIBRARIES": "A=/x,a=/y"}))
	if err == nil {
		t.Error("duplicate library names should fail")
	}
}

func TestDiscoverySettings(t *testing.T) {
	c, err := Load(env(nil))
	if err != nil || !c.Discovery || len(c.Name) < len("Monterrey") || c.Name[:9] != "Monterrey" {
		t.Fatalf("discovery defaults: %q %v %v", c.Name, c.Discovery, err)
	}
	c, err = Load(env(map[string]string{"MONTERREY_DISCOVERY": "false", "MONTERREY_NAME": "Attic books"}))
	if err != nil || c.Discovery || c.Name != "Attic books" {
		t.Fatalf("discovery overrides: %q %v %v", c.Name, c.Discovery, err)
	}
	if _, err := Load(env(map[string]string{"MONTERREY_NAME": strings.Repeat("x", 64)})); err == nil {
		t.Fatal("a 64-byte name was accepted")
	}
}

func TestAdminBootstrapSettings(t *testing.T) {
	c, err := Load(env(map[string]string{"MONTERREY_ADMIN_USER": "root", "MONTERREY_ADMIN_PASSWORD": "root"}))
	if err != nil || c.AdminUser != "root" || c.AdminPassword != "root" {
		t.Fatalf("admin settings: %+v, %v", c, err)
	}
	for _, half := range []map[string]string{{"MONTERREY_ADMIN_USER": "root"}, {"MONTERREY_ADMIN_PASSWORD": "root"}} {
		if _, err := Load(env(half)); err == nil {
			t.Fatalf("accepted only one of the pair: %v", half)
		}
	}
}

func TestTrustedProxies(t *testing.T) {
	c, err := Load(env(map[string]string{"MONTERREY_TRUSTED_PROXIES": "127.0.0.1, 10.0.0.0/8 ,::1,"}))
	if err != nil {
		t.Fatal(err)
	}
	got := fmt.Sprint(c.TrustedProxies)
	if got != "[127.0.0.1/32 10.0.0.0/8 ::1/128]" {
		t.Fatalf("proxies = %s", got)
	}
	for _, bad := range []string{"localhost", "10.0.0.0/33", "fe80::1%eth0"} {
		var cerr *Error
		if _, err := Load(env(map[string]string{"MONTERREY_TRUSTED_PROXIES": bad})); !errors.As(err, &cerr) || cerr.Key != "MONTERREY_TRUSTED_PROXIES" {
			t.Errorf("%q: err = %v", bad, err)
		}
	}
	if c, _ := Load(env(nil)); c.TrustedProxies != nil {
		t.Fatalf("default proxies = %v", c.TrustedProxies)
	}
}

func TestBackupAndDiskSettings(t *testing.T) {
	c, err := Load(env(nil))
	if err != nil {
		t.Fatal(err)
	}
	if c.BackupInterval != 24*time.Hour || c.BackupKeep != 14 || c.PageCache != 2_000_000_000 || c.MinFree != 1_000_000_000 {
		t.Fatalf("defaults: interval %v, keep %d, page cache %d, min free %d", c.BackupInterval, c.BackupKeep, c.PageCache, c.MinFree)
	}
	c, err = Load(env(map[string]string{
		"MONTERREY_BACKUP_INTERVAL": "0", "MONTERREY_BACKUP_KEEP": "3",
		"MONTERREY_PAGE_CACHE": "500MiB", "MONTERREY_MIN_FREE": "0",
	}))
	if err != nil || c.BackupInterval != 0 || c.BackupKeep != 3 || c.PageCache != 500<<20 || c.MinFree != 0 {
		t.Fatalf("custom: %+v, %v", c, err)
	}
	for key, bad := range map[string]string{
		"MONTERREY_BACKUP_KEEP": "0", "MONTERREY_PAGE_CACHE": "lots", "MONTERREY_MIN_FREE": "-1GB",
	} {
		var cfgErr *Error
		if _, err := Load(env(map[string]string{key: bad})); !errors.As(err, &cfgErr) || cfgErr.Key != key {
			t.Errorf("%s=%s: %v", key, bad, err)
		}
	}
}

func TestParseSize(t *testing.T) {
	for in, want := range map[string]int64{
		"0": 0, "1048576": 1 << 20, "2GB": 2e9, "500 MB": 5e8, "1.5GiB": 3 << 29, "10kb": 1e4, "1TB": 1e12,
	} {
		if got, err := ParseSize(in); err != nil || got != want {
			t.Errorf("ParseSize(%q) = %d, %v; want %d", in, got, err, want)
		}
	}
	for _, bad := range []string{"", "GB", "2XB", "-5", "1e30GB"} {
		if _, err := ParseSize(bad); err == nil {
			t.Errorf("ParseSize(%q) succeeded", bad)
		}
	}
}

func TestBackupCommand(t *testing.T) {
	for spec, want := range map[string][]string{
		"":                                 nil,
		"rclone copy {file} b2:cafe":       {"rclone", "copy", "{file}", "b2:cafe"},
		`"/opt/my scripts/copy" 'a  b' ""`: {"/opt/my scripts/copy", "a  b", ""},
		`cp {file} /mnt/back\ ups  "\"\d"`: {"cp", "{file}", "/mnt/back ups", `"\d`},
	} {
		c, err := Load(env(map[string]string{"MONTERREY_BACKUP_COMMAND": spec}))
		if err != nil || !slices.Equal(c.BackupCommand, want) {
			t.Errorf("%s: %q, %v", spec, c.BackupCommand, err)
		}
	}
	for _, spec := range []string{`cp "{file}`, `cp \`, `"" x`} {
		_, err := Load(env(map[string]string{"MONTERREY_BACKUP_COMMAND": spec}))
		var ce *Error
		if !errors.As(err, &ce) || ce.Key != "MONTERREY_BACKUP_COMMAND" {
			t.Errorf("%s: %v", spec, err)
		}
	}
}
