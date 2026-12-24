package release

import (
	"context"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"testing"

	"monterrey/server/internal/store"
	"monterrey/server/internal/tasks"
)

func TestVersions(t *testing.T) {
	order := []string{"0.9.12", "1.0.0-rc.2", "1.0.0-rc.10", "1.0.0", "1.0.1-rc.1", "1.0.1", "1.2.0", "1.10.0", "2.0.0"}
	for i, a := range order {
		for j, b := range order {
			if got := Newer(a, b); got != (i > j) {
				t.Errorf("Newer(%s, %s) = %v", a, b, got)
			}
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
