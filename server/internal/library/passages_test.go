package library

import (
	"encoding/json"
	"math"
	"os"
	"reflect"
	"strings"
	"testing"

	"monterrey/server/internal/rwpm"
)

// TestPassageCases follows the cases shared with Monterrey Desktop
// (desktop/core/src/book_text.rs).
func TestPassageCases(t *testing.T) {
	raw, err := os.ReadFile("../../../design/book-text.json")
	if err != nil {
		t.Fatal(err)
	}
	var spec struct {
		Split []struct {
			Name   string
			Text   string
			Repeat int
			Pieces [][2]int
		}
	}
	if err := json.Unmarshal(raw, &spec); err != nil {
		t.Fatal(err)
	}
	for _, c := range spec.Split {
		text := rwpm.NormalizeText(strings.Repeat(c.Text, c.Repeat))
		b := passageBuilder{}
		b.add("a.xhtml", 1, 1, text)
		got := [][2]int{}
		for _, p := range b.items {
			start := int(math.Round(p.Start * float64(len(text))))
			got = append(got, [2]int{start, start + len(p.Body)})
		}
		if !reflect.DeepEqual(got, c.Pieces) {
			t.Errorf("%s: got %v, want %v", c.Name, got, c.Pieces)
		}
	}
}
