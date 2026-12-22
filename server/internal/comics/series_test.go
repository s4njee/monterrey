package comics

import (
	"encoding/json"
	"os"
	"testing"
)

// The cases are in design/series-names.json, which the desktop runs too.
func TestPlaceComic(t *testing.T) {
	data, err := os.ReadFile("../../../design/series-names.json")
	if err != nil {
		t.Fatal(err)
	}
	var spec struct {
		Cases []struct {
			Name, Kind, Path        string
			Info                    Tagged
			Series, Title           string
			Volume, Chapter, Number *float64
			Special                 bool
		}
		Keys []struct {
			Names []string
			Same  bool
		}
	}
	if err := json.Unmarshal(data, &spec); err != nil {
		t.Fatal(err)
	}
	text := func(f *float64) string {
		if f == nil {
			return "-"
		}
		return numberText(*f)
	}
	for _, c := range spec.Cases {
		t.Run(c.Name, func(t *testing.T) {
			p := PlaceComic(c.Kind, c.Path, "", c.Info)
			got := []string{p.Series, text(p.Volume), text(p.Chapter), text(p.Number), p.Title}
			want := []string{c.Series, text(c.Volume), text(c.Chapter), text(c.Number), c.Title}
			for i := range want {
				if got[i] != want[i] || p.Special != c.Special {
					t.Fatalf("%q: got %q special %v, want %q special %v", c.Path, got, p.Special, want, c.Special)
				}
			}
		})
	}
	for _, k := range spec.Keys {
		if same := SeriesKey(k.Names[0]) == SeriesKey(k.Names[1]); same != k.Same {
			t.Errorf("%q: same = %v", k.Names, same)
		}
	}
}
