package dictionary

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/ulikunitz/xz"
)

// The cases are in design/lookup.json, shared with the app and the desktop.
func TestForms(t *testing.T) {
	data, err := os.ReadFile("../../../design/lookup.json")
	if err != nil {
		t.Fatal(err)
	}
	var rules struct {
		DictionaryForms []struct {
			Name, Term string
			Forms      []string
		}
	}
	if err := json.Unmarshal(data, &rules); err != nil || len(rules.DictionaryForms) == 0 {
		t.Fatal(err, len(rules.DictionaryForms))
	}
	for _, c := range rules.DictionaryForms {
		if got := Forms(c.Term); !slices.Equal(got, c.Forms) {
			t.Errorf("%s: %q, want %q", c.Name, got, c.Forms)
		}
	}
}

type word struct{ word, data string }

// starDict builds a dictionary's files, in the format's own layout.
func starDict(name, types string, words []word, synonyms map[string]uint32) map[string][]byte {
	var idx, dict, syn bytes.Buffer
	for _, w := range words {
		idx.WriteString(w.word + "\x00")
		_ = binary.Write(&idx, binary.BigEndian, uint32(dict.Len()))
		_ = binary.Write(&idx, binary.BigEndian, uint32(len(w.data)))
		dict.WriteString(w.data)
	}
	for s, at := range synonyms {
		syn.WriteString(s + "\x00")
		_ = binary.Write(&syn, binary.BigEndian, at)
	}
	ifo := fmt.Sprintf("StarDict's dict ifo file\nversion=2.4.2\nbookname=%s\nwordcount=%d\nidxfilesize=%d\n", name, len(words), idx.Len())
	if types != "" {
		ifo += "sametypesequence=" + types + "\n"
	}
	files := map[string][]byte{"d/x.ifo": []byte(ifo), "d/x.idx": idx.Bytes(), "d/x.dict": dict.Bytes()}
	if syn.Len() > 0 {
		files["d/x.syn"] = syn.Bytes()
	}
	return files
}

func gz(t *testing.T, data []byte) []byte {
	t.Helper()
	var out bytes.Buffer
	w := gzip.NewWriter(&out)
	_, _ = w.Write(data)
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func tarOf(t *testing.T, files map[string][]byte) []byte {
	t.Helper()
	var out bytes.Buffer
	w := tar.NewWriter(&out)
	for name, data := range files {
		if err := w.WriteHeader(&tar.Header{Name: name, Mode: 0o644, Size: int64(len(data)), Typeflag: tar.TypeReg}); err != nil {
			t.Fatal(err)
		}
		_, _ = w.Write(data)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func zipOf(t *testing.T, files map[string][]byte) []byte {
	t.Helper()
	var out bytes.Buffer
	w := zip.NewWriter(&out)
	for name, data := range files {
		f, err := w.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		_, _ = f.Write(data)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

var keeper = []word{{"Lamp", "a light"}, {"log", "a record"}, {"log", "a piece of wood"}, {"Relief", "a change of keeper"}}

func TestEveryArchiveAndLookup(t *testing.T) {
	ctx := context.Background()
	files := starDict("Keeper &amp; Co", "m", keeper, map[string]uint32{"beacon": 0, "nowhere": 99})
	packed := map[string][]byte{"d/x.ifo": files["d/x.ifo"], "d/x.idx.gz": gz(t, files["d/x.idx"]),
		"d/x.dict.dz": gz(t, files["d/x.dict"]), "d/x.syn": files["d/x.syn"], "d/res/pic.png": []byte("skip"), "d/._x.ifo": []byte("mac")}
	var xzed bytes.Buffer
	x, err := xz.NewWriter(&xzed)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = x.Write(tarOf(t, packed))
	_ = x.Close()
	for name, archive := range map[string][]byte{"zip": zipOf(t, files), "tar": tarOf(t, packed), "tar.gz": gz(t, tarOf(t, packed)), "tar.xz": xzed.Bytes()} {
		t.Run(name, func(t *testing.T) {
			lib := NewLibrary(t.TempDir() + "/not made yet")
			defer lib.Close()
			if list, err := lib.List(); err != nil || len(list) != 0 {
				t.Fatalf("empty list: %v %v", list, err)
			}
			info, err := lib.Add(ctx, bytes.NewReader(archive), "file")
			if err != nil {
				t.Fatal(err)
			}
			if info.Name != "Keeper & Co" || info.Entries != 4 || info.Size == 0 {
				t.Fatalf("info = %+v", info)
			}
			if _, err := lib.Add(ctx, bytes.NewReader(archive), ""); !errors.Is(err, ErrInstalled) {
				t.Fatalf("again: %v", err)
			}
			look := func(term string, want ...Entry) {
				t.Helper()
				got, err := lib.Lookup(ctx, term)
				if err != nil {
					t.Fatal(err)
				}
				if len(want) == 0 {
					if len(got) != 0 {
						t.Errorf("%s: %+v, want nothing", term, got)
					}
				} else if len(got) != 1 || got[0].Dictionary != "Keeper & Co" || !reflect.DeepEqual(got[0].Entries, want) {
					t.Errorf("%s: %+v, want %+v", term, got, want)
				}
			}
			look("LAMP", Entry{"Lamp", "a light"})
			look("logs", Entry{"log", "a record"}, Entry{"log", "a piece of wood"})
			look("Beacon", Entry{"Lamp", "a light"})
			look("nowhere")
			look("wick")
			// Nothing is left behind but the two files.
			left, _ := os.ReadDir(lib.dir)
			if len(left) != 2 {
				t.Errorf("left in the folder: %v", left)
			}
			if found, err := lib.Remove(info.ID); !found || err != nil {
				t.Fatalf("remove: %v %v", found, err)
			}
			look("lamp")
			if found, _ := lib.Remove("../" + info.ID); found {
				t.Error("removed outside the folder")
			}
		})
	}
}

func TestTextOfEachType(t *testing.T) {
	for _, c := range []struct{ name, types, data, want string }{
		{"plain", "m", "a light\r\n  for   ships \n\n\n\nsee log", "a light\nfor ships\n\nsee log"},
		{"sound then text", "tm", "[lamp]\x00a light", "/lamp/\na light"},
		{"html", "h", "<b>lamp</b><style>b{}</style><ol><li>a&nbsp;light</li><li>1 &lt; 2</li></ol><script>alert(1)</script>", "lamp\n• a light\n• 1 < 2"},
		{"xdxf", "x", "<k>lamp</k>\n<def>a <i>light</i></def>", "a light"},
		{"pango", "g", "<span color=\"red\">a light</span>", "a light"},
		{"a picture, then text", "Pm", "\x00\x00\x00\x03abca light", "a light"},
		{"each piece says its type", "", "ma light\x00tlamp\x00", "a light\n/lamp/"},
		{"a cut-off picture", "Pm", "\x00", ""},
		{"files only", "r", "img:x.png", ""},
	} {
		if got := entryText([]byte(c.data), c.types); got != c.want {
			t.Errorf("%s: %q, want %q", c.name, got, c.want)
		}
	}
	if got := entryText([]byte(strings.Repeat("é", maxEntryRunes+5)), "m"); len([]rune(got)) != maxEntryRunes+1 {
		t.Errorf("a long entry: %d", len([]rune(got)))
	}
}

func TestBadArchives(t *testing.T) {
	good := starDict("Keeper", "m", keeper, nil)
	with := func(name string, data []byte) map[string][]byte {
		files := map[string][]byte{}
		for k, v := range good {
			files[k] = v
		}
		if data == nil {
			delete(files, name)
		} else {
			files[name] = data
		}
		return files
	}
	lib := NewLibrary(t.TempDir())
	defer lib.Close()
	for name, archive := range map[string][]byte{
		"text":           []byte("not a dictionary"),
		"nothing":        {},
		"no .dict":       zipOf(t, with("d/x.dict", nil)),
		"a cut-off .idx": zipOf(t, with("d/x.idx", good["d/x.idx"][:12])),
		"past the end":   zipOf(t, with("d/x.dict", []byte("a"))),
		"not an .ifo":    zipOf(t, with("d/x.ifo", []byte("bookname=x"))),
		"a cut-off zip":  zipOf(t, good)[:200],
		"a cut-off gzip": gz(t, tarOf(t, good))[:60],
		"no words":       zipOf(t, starDict("Empty", "m", nil, nil)),
	} {
		if _, err := lib.Add(context.Background(), bytes.NewReader(archive), ""); !errors.Is(err, ErrFormat) {
			t.Errorf("%s: %v", name, err)
		}
	}
	defer func(n int64) { maxUnpacked = n }(maxUnpacked)
	maxUnpacked = 50
	for name, archive := range map[string][]byte{"zip": zipOf(t, good), "tar.gz": gz(t, tarOf(t, good))} {
		if _, err := lib.Add(context.Background(), bytes.NewReader(archive), ""); !errors.Is(err, ErrTooLarge) {
			t.Errorf("too large %s: %v", name, err)
		}
	}
	if left, _ := os.ReadDir(lib.dir); len(left) != 0 {
		t.Errorf("left in the folder: %v", left)
	}
}
