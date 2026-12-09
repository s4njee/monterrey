package rwpm

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

// The desktop Rust reader compares against these snapshots of the actual HTTP
// payloads. The deployment-specific self href, parser provenance and the
// server-only guided-navigation service aren't part of reader parity.
func TestFixedLayoutDesktopParity(t *testing.T) {
	dir := filepath.Join("..", "..", "..", "desktop", "core", "tests", "fixtures")
	for _, fixture := range []string{"fixed-layout", "fixed-layout-epub2"} {
		t.Run(fixture, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, "http://localhost/manifest.json", nil)
			p, err := Open(req.Context(), filepath.Join(dir, fixture+".epub"))
			if err != nil {
				t.Fatal(err)
			}
			defer p.Close()
			manifest := httptest.NewRecorder()
			ServeManifest(manifest, req, p, req.URL.String())
			positions := httptest.NewRecorder()
			ServeResource(positions, req, p, "~readium/positions.json")

			for suffix, recorder := range map[string]*httptest.ResponseRecorder{
				".rwpm.json": manifest, ".positions.json": positions,
			} {
				if recorder.Code != http.StatusOK {
					t.Fatalf("%s: HTTP %d: %s", suffix, recorder.Code, recorder.Body)
				}
				var value map[string]any
				if err := json.Unmarshal(recorder.Body.Bytes(), &value); err != nil {
					t.Fatal(err)
				}
				if suffix == ".rwpm.json" {
					delete(value["metadata"].(map[string]any), "https://github.com/readium/go-toolkit#version")
					var links []any
					for _, raw := range value["links"].([]any) {
						link := raw.(map[string]any)
						if link["type"] == "application/guided-navigation+json" {
							continue
						}
						if link["href"] == req.URL.String() {
							link["href"] = "manifest.json"
						}
						links = append(links, link)
					}
					value["links"] = links
				}
				data, err := json.MarshalIndent(value, "", "  ")
				if err != nil {
					t.Fatal(err)
				}
				data = append(data, '\n')
				golden := filepath.Join(dir, fixture+suffix)
				if os.Getenv("UPDATE_FIXED_LAYOUT_GOLDEN") == "1" {
					if err := os.WriteFile(golden, data, 0644); err != nil {
						t.Fatal(err)
					}
				} else if want, err := os.ReadFile(golden); err != nil {
					t.Fatal(err)
				} else if !bytes.Equal(want, data) {
					t.Fatalf("%s differs from server output:\n%s", golden, data)
				}
			}
		})
	}
}
