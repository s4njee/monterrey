package catalogs

import (
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

const shared = "../../../design/opds"

// The desktop runs the same pages (desktop/core/src/opds/tests.rs).
func TestSharedPages(t *testing.T) {
	data, err := os.ReadFile(filepath.Join(shared, "cases.json"))
	if err != nil {
		t.Fatal(err)
	}
	var cases struct {
		Cases []struct {
			Name, File, URL, Type string
			Feed                  any
		}
	}
	if err := json.Unmarshal(data, &cases); err != nil || len(cases.Cases) == 0 {
		t.Fatal(len(cases.Cases), err)
	}
	for _, c := range cases.Cases {
		t.Run(c.Name, func(t *testing.T) {
			page, err := os.ReadFile(filepath.Join(shared, c.File))
			if err != nil {
				t.Fatal(err)
			}
			address, err := url.Parse(c.URL)
			if err != nil {
				t.Fatal(err)
			}
			feed, err := parse(page, c.Type, address)
			if err != nil {
				t.Fatal(err)
			}
			raw, _ := json.Marshal(feed)
			var got any
			_ = json.Unmarshal(raw, &got)
			if !reflect.DeepEqual(got, c.Feed) {
				want, _ := json.MarshalIndent(c.Feed, "", " ")
				have, _ := json.MarshalIndent(got, "", " ")
				_ = os.WriteFile(filepath.Join(os.TempDir(), "opds-want.json"), want, 0o600)
				_ = os.WriteFile(filepath.Join(os.TempDir(), "opds-have.json"), have, 0o600)
				t.Errorf("read differently\n%s", raw)
			}
		})
	}
}
