package kavita

import (
	"slices"
	"testing"
)

func TestDifferences(t *testing.T) {
	d := &Data{Series: map[int]*Series{1: {Name: "Thor"}, 2: {Name: "Emma"}, 3: {Name: "Bleach"}, 4: {Name: "Bleach Extras"}}, Chapters: map[int]*Chapter{}}
	matches := map[string][]Book{}
	add := func(series int, path string, books ...Book) {
		d.Chapters[len(d.Chapters)] = &Chapter{Series: series, Files: []File{{Path: path}}}
		if len(books) > 0 {
			matches[path] = books
		}
	}
	in := func(id, series string) Book { return Book{ID: id, SeriesID: series, Series: series} }
	// One series there is two here: the smaller part differs.
	add(1, "Thor 1", in("a", "Thor (1966)"))
	add(1, "Thor 2", in("b", "Thor (1966)"))
	add(1, "Thor 2014 1", in("c", "Thor (2014)"))
	// A book is a series of its own in Kavita, and just a book here.
	add(2, "Emma", in("d", ""))
	// Two there are one here; the one with the same name is the same.
	add(3, "Bleach 1", in("e", "Bleach"))
	add(4, "Bleach extra", in("f", "Bleach"))
	// An archive split into issues of one series is no difference. Neither is one that isn't here.
	add(1, "Thor 3-4", in("g", "Thor (1966)"), in("h", "Thor (1966)"))
	add(1, "Thor 9")
	want := []Difference{{"Bleach extra", "Bleach Extras", "Bleach"}, {"Thor 2014 1", "Thor", "Thor (2014)"}}
	for range 5 { // maps come in any order
		if got := d.Differences(matches); !slices.Equal(got, want) {
			t.Fatalf("got %+v", got)
		}
	}
}

func TestNothingMissingIsAnEmptyList(t *testing.T) {
	d := &Data{Chapters: map[int]*Chapter{1: {Files: []File{{Path: "/books/a/Emma.epub"}}}}}
	matches, missing := d.Match([]Book{{ID: "a", Path: "/library/a/Emma.epub"}})
	if len(matches) != 1 || missing == nil || len(missing) != 0 {
		t.Fatalf("matches %v, missing %#v", matches, missing)
	}
}
