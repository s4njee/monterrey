package store

import (
	"encoding/json"
	"math"
	"os"
	"reflect"
	"testing"
)

// TestBookTextCases follows the cases shared with Monterrey Desktop
// (desktop/core/src/book_text.rs).
func TestBookTextCases(t *testing.T) {
	raw, err := os.ReadFile("../../../design/book-text.json")
	if err != nil {
		t.Fatal(err)
	}
	var spec struct {
		Queries []struct{ Typed, Asked string }
		Matches []struct {
			Name    string
			Format  string
			Pages   int
			Passage Passage
			Marked  string
			Hit     any
		}
	}
	if err := json.Unmarshal(raw, &spec); err != nil {
		t.Fatal(err)
	}
	for _, c := range spec.Queries {
		if got := ftsQuery(c.Typed); got != c.Asked {
			t.Errorf("%q: got %q, want %q", c.Typed, got, c.Asked)
		}
	}
	for _, c := range spec.Matches {
		hit, ok := passageHit(&Book{Format: c.Format, PageCount: c.Pages}, c.Passage, c.Marked)
		var got any
		if ok {
			encoded, err := json.Marshal(hit)
			if err != nil {
				t.Fatal(err)
			}
			if err := json.Unmarshal(encoded, &got); err != nil {
				t.Fatal(err)
			}
		}
		if !reflect.DeepEqual(rounded(got), rounded(c.Hit)) {
			t.Errorf("%s: got %v, want %v", c.Name, got, c.Hit)
		}
	}
}

// rounded makes fractions in decoded JSON comparable.
func rounded(v any) any {
	switch v := v.(type) {
	case float64:
		return math.Round(v * 1e6)
	case map[string]any:
		for key := range v {
			v[key] = rounded(v[key])
		}
	case []any:
		for i := range v {
			v[i] = rounded(v[i])
		}
	}
	return v
}
