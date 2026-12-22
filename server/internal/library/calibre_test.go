package library

import (
	"encoding/json"
	"os"
	"reflect"
	"testing"
)

func TestCalibreMetadata(t *testing.T) {
	raw, err := os.ReadFile("../../../design/calibre-metadata.json")
	if err != nil {
		t.Fatal(err)
	}
	var shared struct {
		Cases []struct {
			Name, OPF string
			Want      *calibreBook
		}
	}
	if err := json.Unmarshal(raw, &shared); err != nil {
		t.Fatal(err)
	}
	for _, c := range shared.Cases {
		if got := parseCalibre([]byte(c.OPF)); !reflect.DeepEqual(got, c.Want) {
			t.Errorf("%s:\n got %+v\nwant %+v", c.Name, got, c.Want)
		}
	}
}
