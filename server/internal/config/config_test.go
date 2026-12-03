package config

import (
	"errors"
	"fmt"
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
	if len(c.Libraries) != 1 || c.Libraries[0] != (Library{"Library", "/books"}) {
		t.Fatalf("libraries = %+v", c.Libraries)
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

func TestUploadsDirectory(t *testing.T) {
	c, err := Load(env(map[string]string{"MONTERREY_UPLOADS_DIR": "/data/uploads/"}))
	if err != nil || len(c.Libraries) != 2 || c.Libraries[1] != (Library{UploadsLibrary, c.UploadsDir}) ||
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
