package release

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"

	"monterrey/server/internal/store"
	"monterrey/server/internal/tasks"
)

func TestVersions(t *testing.T) {
	// Shared with the desktop (core/src/updates.rs).
	data, err := os.ReadFile("../../../design/releases.json")
	if err != nil {
		t.Fatal(err)
	}
	var cases struct {
		Order, NotVersions []string
		Pages              []struct{ Body, Notes string }
	}
	if err := json.Unmarshal(data, &cases); err != nil || len(cases.Order) == 0 || len(cases.Pages) == 0 {
		t.Fatal(cases, err)
	}
	for i, a := range cases.Order {
		for j, b := range cases.Order {
			if got := Newer(a, b); got != (i > j) {
				t.Errorf("Newer(%s, %s) = %v", a, b, got)
			}
		}
		for _, other := range cases.NotVersions {
			if Newer(a, other) || Newer(other, a) {
				t.Errorf("%q isn't a version", other)
			}
		}
	}
	for _, page := range cases.Pages {
		if got := changes(page.Body); got != page.Notes {
			t.Errorf("changes(%q) = %q", page.Body, got)
		}
	}
	if !Newer("v1.1.0", "1.0.0") || Newer("1.0.0", "dev") || Newer("next", "1.0.0") || Newer("1.0", "0.1.0") {
		t.Error("versions that aren't releases")
	}
	for version, old := range map[string]bool{"1.1.9": true, "1.2.0-rc.1": false, "1.2.0": false, "1.1.0-dev": true, "2.0.0": false, "dev": false, "": false} {
		if got := TooOld(version, "1.2.0"); got != old {
			t.Errorf("TooOld(%q) = %v", version, got)
		}
	}
}

func TestCheck(t *testing.T) {
	ctx := context.Background()
	st, err := store.Open(ctx, ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	answer, status := `{"tag_name":"v1.3.0","html_url":"https://github.com/s4njee/cafe/releases/tag/v1.3.0","published_at":"2027-02-01T10:00:00Z",
		"body":"# Cafe 1.3.0\r\n\r\n## Breaking changes\r\n\r\n- One.\r\n\r\n## New\r\n\r\n- Two.\r\n\r\n## Install\r\n\r\nWith Docker."}`, 200
	github := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(status)
		_, _ = w.Write([]byte(answer))
	}))
	defer github.Close()
	log := slog.New(slog.DiscardHandler)
	c := &Checker{Store: st, Tasks: tasks.New(st, log), Log: log, URL: github.URL}

	if on, _ := c.On(ctx); !on {
		t.Fatal("off to begin with")
	}
	if err := c.Check(ctx); err != nil {
		t.Fatal(err)
	}
	r, err := c.Latest(ctx)
	if err != nil || r == nil || r.Version != "1.3.0" || r.Notes != "## Breaking changes\n\n- One.\n\n## New\n\n- Two." ||
		r.Page != "https://github.com/s4njee/cafe/releases/tag/v1.3.0" {
		t.Fatalf("latest = %+v, %v", r, err)
	}
	// A failure keeps what's known; an address elsewhere isn't linked to.
	status = 500
	if err := c.Check(ctx); err == nil {
		t.Fatal("a 500 was taken as an answer")
	}
	if r, _ := c.Latest(ctx); r == nil {
		t.Fatal("a failure forgot the release")
	}
	answer, status = `{"tag_name":"v1.4.0","html_url":"javascript:x"}`, 200
	if err := c.Check(ctx); err != nil {
		t.Fatal(err)
	}
	if r, _ := c.Latest(ctx); r == nil || r.Page != Page {
		t.Fatalf("latest = %+v", r)
	}
	// None published yet.
	status = 404
	if err := c.Check(ctx); err != nil {
		t.Fatal(err)
	}
	if r, _ := c.Latest(ctx); r != nil {
		t.Fatalf("latest = %+v", r)
	}
	// Turned off, by an admin or for good.
	if err := c.Set(ctx, false); err != nil {
		t.Fatal(err)
	}
	if _, ok := c.Next(ctx); ok {
		t.Fatal("still asks once turned off")
	}
	_ = c.Set(ctx, true)
	c.Off = true
	if on, _ := c.On(ctx); on {
		t.Fatal("on with MONTERREY_UPDATE_CHECK=false")
	}
}
