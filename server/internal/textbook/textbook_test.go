package textbook

import (
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"os"
	"testing"
)

// The cases the desktop answers the same (desktop/core/src/textbook).
const casesFile = "../../../design/text-books.json"

var update = flag.Bool("update", false, "write the answers to design/text-books.json; read them before keeping them")

type chapterCase struct {
	Title string `json:"title"`
	HTML  string `json:"html"`
}

type textCase struct {
	Name     string        `json:"name"`
	File     string        `json:"file"`
	Input    string        `json:"input"`
	Title    string        `json:"title"`
	Author   string        `json:"author"`
	Language string        `json:"language"`
	Images   []string      `json:"images"`
	Chapters []chapterCase `json:"chapters"`
}

var png = []byte("\x89PNG\r\n\x1a\nnot really")

func loadPicture(name string) ([]byte, error) {
	if name == "pic.png" {
		return png, nil
	}
	return nil, errors.New("no such file")
}

func TestSharedCases(t *testing.T) {
	data, err := os.ReadFile(casesFile)
	if err != nil {
		t.Fatal(err)
	}
	var cases []textCase
	if err := json.Unmarshal(data, &cases); err != nil {
		t.Fatal(err)
	}
	for i, c := range cases {
		b, err := Read(c.File, []byte(c.Input), loadPicture)
		if err != nil {
			t.Errorf("%s: %v", c.Name, err)
			continue
		}
		got := textCase{Name: c.Name, File: c.File, Input: c.Input, Title: b.Title, Author: b.Author, Language: b.Language, Images: []string{}}
		for _, img := range b.Images {
			got.Images = append(got.Images, img.Name)
		}
		for _, ch := range b.Chapters {
			got.Chapters = append(got.Chapters, chapterCase(ch))
		}
		want, _ := json.Marshal(c)
		have, _ := json.Marshal(got)
		if !*update && !bytes.Equal(want, have) {
			t.Errorf("%s:\n got %s\nwant %s", c.Name, have, want)
		}
		cases[i] = got
	}
	if *update {
		var out bytes.Buffer
		enc := json.NewEncoder(&out)
		enc.SetEscapeHTML(false)
		enc.SetIndent("", "  ")
		if err := enc.Encode(cases); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(casesFile, out.Bytes(), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}
