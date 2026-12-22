package comics

import (
	"encoding/json"
	"os"
	"testing"
)

// The cases are in design/comic-names.json.
func TestParseName(t *testing.T) {
	data, err := os.ReadFile("../../../design/comic-names.json")
	if err != nil {
		t.Fatal(err)
	}
	var spec struct {
		Folders []struct {
			Name, Input string
			Year, Month int
		}
		Cases []struct {
			Name, Input, Series, Number, Title string
			Year, Month                        int
			YearTag                            bool
		}
	}
	if err := json.Unmarshal(data, &spec); err != nil {
		t.Fatal(err)
	}
	for _, c := range spec.Cases {
		got := ParseName(c.Input)
		got.Stem = "" // what PlaceComic starts from, covered by its own cases
		want := Name{Year: c.Year, Month: c.Month, Series: c.Series, Number: c.Number, Title: c.Title, YearTag: c.YearTag}
		if got != want {
			t.Errorf("%s: ParseName(%q)\n got %+v\nwant %+v", c.Name, c.Input, got, want)
		}
	}
	for _, c := range spec.Folders {
		if year, month := FolderDate(c.Input); year != c.Year || month != c.Month {
			t.Errorf("%s: FolderDate(%q) = %d, %d, want %d, %d", c.Name, c.Input, year, month, c.Year, c.Month)
		}
	}
}
