package comics

import (
	"reflect"
	"testing"
)

func TestIssues(t *testing.T) {
	a := &Archive{Pages: []Page{
		{Name: "X-Factor v1/198602 X-Factor v1 001/01.jpg"},
		{Name: "X-Factor v1/198602 X-Factor v1 001/02.jpg"},
		{Name: `X-Factor v1\198603 X-Factor v1 002\scans\01.jpg`}, // Windows separators
		{Name: "X-Factor v1/198603 X-Factor v1 002/198603 inner 1/01.jpg"},
		{Name: "credits.jpg"},
	}}
	want := []Issue{
		{Dir: "X-Factor v1/198602 X-Factor v1 001", Pages: []int{0, 1}},
		{Dir: `X-Factor v1\198603 X-Factor v1 002`, Pages: []int{2}},
		{Dir: "X-Factor v1/198603 X-Factor v1 002/198603 inner 1", Pages: []int{3}}, // the deepest folder
		{Dir: "", Pages: []int{4}},
	}
	if got := a.Issues(); !reflect.DeepEqual(got, want) {
		t.Fatalf("Issues() = %+v", got)
	}
	if got := want[1].Name(); got != "198603 X-Factor v1 002" {
		t.Fatalf("Name() = %q", got)
	}
	// A year folder isn't an issue folder: it needs a month and a space.
	if got := issueOf("2014/1999 Comic/01.jpg"); got != "" {
		t.Fatalf("issueOf = %q", got)
	}
}
