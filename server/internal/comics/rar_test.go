package comics

import (
	"bytes"
	"encoding/binary"
	"hash/crc32"
	"image"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"testing"
)

// writeRAR4 writes a RAR 4 archive with stored (uncompressed) entries. Solid marks
// every entry after the first as depending on the ones before it, as rar -s does.
func writeRAR4(t *testing.T, file string, solid bool, entries [][2]string) {
	t.Helper()
	var out bytes.Buffer
	out.Write([]byte("Rar!\x1a\x07\x00"))
	block := func(typ byte, flags uint16, body []byte, data []byte) {
		h := []byte{typ, byte(flags), byte(flags >> 8), 0, 0}
		binary.LittleEndian.PutUint16(h[3:], uint16(2+len(h)+len(body)))
		h = append(h, body...)
		var crc [2]byte
		binary.LittleEndian.PutUint16(crc[:], uint16(crc32.ChecksumIEEE(h)))
		out.Write(crc[:])
		out.Write(h)
		out.Write(data)
	}
	var mainFlags uint16
	if solid {
		mainFlags = 0x0008
	}
	block(0x73, mainFlags, make([]byte, 6), nil)
	for i, e := range entries {
		name, data := e[0], []byte(e[1])
		body := make([]byte, 25)
		binary.LittleEndian.PutUint32(body[0:], uint32(len(data))) // packed
		binary.LittleEndian.PutUint32(body[4:], uint32(len(data))) // unpacked
		body[8] = 3                                                // Unix
		binary.LittleEndian.PutUint32(body[9:], crc32.ChecksumIEEE(data))
		binary.LittleEndian.PutUint32(body[13:], 0x5a210000) // DOS time
		body[17], body[18] = 20, 0x30                        // version 2.0, stored
		binary.LittleEndian.PutUint16(body[19:], uint16(len(name)))
		binary.LittleEndian.PutUint32(body[21:], 0o100644<<0)
		body = append(body, name...)
		flags := uint16(0x8000)
		if solid && i > 0 {
			flags |= 0x0010
		}
		block(0x74, flags, body, data)
	}
	out.Write([]byte{0xc4, 0x3d, 0x7b, 0x00, 0x40, 0x07, 0x00})
	if err := os.WriteFile(file, out.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

func pngOf(t *testing.T, w, h int) string {
	t.Helper()
	var b bytes.Buffer
	if err := png.Encode(&b, image.NewGray(image.Rect(0, 0, w, h))); err != nil {
		t.Fatal(err)
	}
	return b.String()
}

// The RAR 5 archives in testdata were made with rar 7 from the same entries as
// below (rar a [-s] -m5); rar 7 can't write RAR 4, so those are written here.
func TestRARArchives(t *testing.T) {
	info := `<ComicInfo><Series>Tales to Astonish</Series><Number>8</Number><Year>1980</Year></ComicInfo>`
	entries := [][2]string{
		{"Issue/10.png", pngOf(t, 40, 30)},
		{"Issue/2.png", pngOf(t, 20, 30)},
		{"Issue/Thumbs.db", "junk"},
		{"ComicInfo.xml", info},
		{"Issue/notes.txt", "not a page"},
	}
	files := []string{"testdata/rar5.cbr", "testdata/rar5-solid.cbr"}
	for _, solid := range []bool{false, true} {
		file := filepath.Join(t.TempDir(), "rar4.cbr")
		writeRAR4(t, file, solid, entries)
		files = append(files, file)
	}
	for _, file := range files {
		name := filepath.Base(file)
		if k, err := Sniff(file); k != RAR || err != nil {
			t.Fatalf("%s: sniff = %q, %v", name, k, err)
		}
		a, err := Open(file)
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if a.Kind != RAR || len(a.Pages) != 2 || a.Pages[0].Name != "Issue/2.png" || a.Pages[0].Width != 20 ||
			a.Pages[1].Width != 40 || !a.Pages[1].Spread() || a.Info == nil || a.Info.Year != 1980 {
			t.Fatalf("%s: archive = %+v, info %+v", name, a.Pages, a.Info)
		}
		// Every page opens, whichever order the archive stores them in.
		for n, want := range []int{20, 40} {
			rc, _, err := a.OpenPage(n)
			if err != nil {
				t.Fatalf("%s: page %d: %v", name, n, err)
			}
			if w, _ := pageSize(rc); w != want {
				t.Fatalf("%s: page %d is %d wide", name, n, w)
			}
			rc.Close()
		}
		a.Close()

		var walked []string
		if err := Walk(file, func(name string, r io.Reader) error {
			walked = append(walked, name)
			_, err := io.Copy(io.Discard, r)
			return err
		}); err != nil || len(walked) != 2 {
			t.Fatalf("%s: walk = %v, %v", name, walked, err)
		}

		for _, e := range []string{"Issue/10.png", "Issue/2.png"} {
			rc, size, err := ReadEntry(file, e)
			if err != nil {
				t.Fatalf("%s: ReadEntry(%s): %v", name, e, err)
			}
			got, _ := io.ReadAll(rc)
			rc.Close()
			if size != int64(len(got)) || !bytes.HasPrefix(got, []byte("\x89PNG")) {
				t.Fatalf("%s: ReadEntry(%s) = %d bytes, size %d", name, e, len(got), size)
			}
		}
	}
}

// Many .cbr files are ZIPs; the contents decide.
func TestKindFromContents(t *testing.T) {
	dir := t.TempDir()
	zipNamedCBR := filepath.Join(dir, "zip.cbr")
	copyTo(t, sample(t, "Comics/Sample Series/Sample Series 001.cbz"), zipNamedCBR)
	if a, err := Open(zipNamedCBR); err != nil || a.Kind != ZIP {
		t.Fatalf("zip named .cbr: %v", err)
	} else {
		a.Close()
	}
	notComic := filepath.Join(dir, "x.cbz")
	if err := os.WriteFile(notComic, []byte("<html>"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := Open(notComic); err != ErrNotComic {
		t.Fatalf("not a comic: %v", err)
	}
}

func copyTo(t *testing.T, src, dst string) {
	t.Helper()
	b, err := os.ReadFile(src)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dst, b, 0o644); err != nil {
		t.Fatal(err)
	}
}
