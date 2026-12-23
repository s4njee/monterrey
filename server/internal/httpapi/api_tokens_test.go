package httpapi

import (
	"fmt"
	"strings"
	"testing"

	"monterrey/server/internal/store"
)

// A script's token reads, or also writes, as its owner, and never manages accounts (B14.5).
func TestAPITokens(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	type issued struct {
		Token  string
		Device store.Token
	}
	issue := func(name, access string) (issued, *client) {
		t.Helper()
		var out issued
		admin.json("POST", "/api/me/api-tokens", map[string]any{"name": name, "access": access}, 201, &out)
		if !strings.HasPrefix(out.Token, apiTokenPrefix) || out.Device.Scope != access || out.Device.Name != name {
			t.Fatalf("issued %+v", out.Device)
		}
		return out, &client{app: app, token: out.Token}
	}
	admin.json("POST", "/api/me/api-tokens", map[string]any{"name": " ", "access": "read"}, 400, nil)
	admin.json("POST", "/api/me/api-tokens", map[string]any{"name": "x", "access": "opds"}, 400, nil)
	admin.json("POST", "/api/me/api-tokens", map[string]any{"name": "x"}, 400, nil)

	made, read := issue("Report", "read")
	_, write := issue("Backup", "write")
	for _, c := range []*client{read, write} {
		c.json("GET", "/api/books", nil, 200, nil)
		c.json("GET", "/api/me", nil, 200, nil)
		c.json("GET", "/api/admin/status", nil, 200, nil)
	}
	read.json("POST", "/api/lists", map[string]any{"name": "Mine"}, 403, nil)
	read.json("POST", "/api/admin/scan", map[string]any{}, 403, nil)
	write.json("POST", "/api/lists", map[string]any{"name": "Mine"}, 201, nil)

	// Every route that manages an account refuses both, whatever its method.
	refused := 0
	for _, rt := range routes {
		managed := false
		for _, p := range signInOnly {
			managed = managed || strings.HasPrefix(rt.pattern, p)
		}
		if !managed || rt.access == public {
			continue
		}
		refused++
		path := strings.ReplaceAll(rt.pattern, "{id}", "1")
		for _, c := range []*client{read, write} {
			if res, data := c.do(rt.method, path, nil); res.StatusCode != 403 {
				t.Errorf("%s %s: %d %s", rt.method, path, res.StatusCode, data)
			}
		}
	}
	if refused < 15 {
		t.Errorf("only %d routes manage accounts", refused)
	}
	catalogTestClient{app: app, bearer: made.Token}.get("/opds", 401)

	admin.json("DELETE", fmt.Sprintf("/api/me/devices/%d", made.Device.ID), nil, 204, nil)
	read.json("GET", "/api/books", nil, 401, nil)
	write.json("GET", "/api/books", nil, 200, nil)
}

// A reader's token does only what the reader may.
func TestAPITokenOfAReader(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	admin.json("POST", "/api/admin/users", map[string]any{"username": "reader", "password": pw}, 201, nil)
	var out struct{ Token string }
	app.device("reader", pw).json("POST", "/api/me/api-tokens", map[string]any{"name": "Script", "access": "write"}, 201, &out)
	script := &client{app: app, token: out.Token}
	script.json("GET", "/api/books", nil, 200, nil)
	script.json("GET", "/api/admin/status", nil, 403, nil)
	script.json("POST", "/api/admin/scan", map[string]any{}, 403, nil)
}
