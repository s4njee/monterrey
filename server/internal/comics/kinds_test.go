package comics

import (
	"archive/tar"
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"
)

// The 7-Zip, password and split fixtures in testdata were made with 7z 17 and
// rar 7 from three PNG pages (30×40, 32×40 and 80×40, named 1, 2 and 10) and a
// ComicInfo.xml:
//
//	7z a -t7z -ms=on -mx=5 pages.cb7 1.png 2.png 10.png ComicInfo.xml
//	7z a -t7z -psecret -mhe=on password.cb7 1.png 2.png
//	7z a -t7z -psecret password-files.cb7 1.png 2.png   (the file list readable)
//	7z a -tzip -psecret password.cbz 1.png 2.png
//	rar a -psecret password.cbr 1.png 2.png
//	rar a -v12k -m0 split.rar 1.png 2.png 10.png   (then renamed .part1.cbr, .part2.cbr)

func pageNames(a *Archive) []string {
	var out []string
	for _, p := range a.Pages {
		out = append(out, p.Name)
	}
	return out
}

func checkPages(t *testing.T, file string, kind Kind) {
	t.Helper()
	a, err := Open(file)
	if err != nil {
		t.Fatalf("%s: %v", file, err)
	}
	defer a.Close()
	if a.Kind != kind {
		t.Errorf("%s is %s, want %s", file, a.Kind, kind)
	}
	if got := pageNames(a); !reflect.DeepEqual(got, []string{"1.png", "2.png", "10.png"}) {
		t.Errorf("%s pages %v", file, got)
	}
	if a.Pages[2].Width != 80 || a.Pages[2].Height != 40 || !a.Pages[2].Spread() || a.Pages[0].Size == 0 {
		t.Errorf("%s page sizes %+v", file, a.Pages)
	}
	if a.Info == nil || a.Info.Title != "Seven" {
		t.Errorf("%s ComicInfo %+v", file, a.Info)
	}
	// Every page reads the same by each way in.
	c := NewArchives(2, time.Minute)
	defer c.Close()
	var walked []string
	err = Walk(file, func(name string, r io.Reader) error {
		walked = append(walked, name)
		want, _ := io.ReadAll(r)
		rc, _, err := ReadEntry(file, name)
		if err != nil {
			return err
		}
		direct, _ := io.ReadAll(rc)
		rc.Close()
		cached, err := c.Read(file, name)
		if err != nil {
			return err
		}
		pr, _, err := a.OpenPage(slicesIndex(pageNames(a), name))
		if err != nil {
			return err
		}
		opened, _ := io.ReadAll(pr)
		pr.Close()
		if len(want) == 0 || !bytes.Equal(want, direct) || !bytes.Equal(want, cached) || !bytes.Equal(want, opened) {
			t.Errorf("%s %s: walk %d, entry %d, cache %d, page %d bytes", file, name, len(want), len(direct), len(cached), len(opened))
		}
		return nil
	})
	if err != nil || len(walked) != 3 {
		t.Errorf("%s walk: %v %v", file, walked, err)
	}
}

func slicesIndex(names []string, name string) int {
	for i, n := range names {
		if n == name {
			return i
		}
	}
	return -1
}

func TestSevenZipTARAndFolders(t *testing.T) {
	checkPages(t, "testdata/pages.cb7", SevenZip)

	// The same pages as a TAR, and as a folder, made here from the 7-Zip.
	dir := t.TempDir()
	folder := filepath.Join(dir, "Issue 1")
	os.Mkdir(folder, 0o755)
	var tarred bytes.Buffer
	tw := tar.NewWriter(&tarred)
	tw.WriteHeader(&tar.Header{Name: "Issue 1/", Typeflag: tar.TypeDir, Mode: 0o755})
	err := Walk("testdata/pages.cb7", func(name string, r io.Reader) error {
		data, _ := io.ReadAll(r)
		tw.WriteHeader(&tar.Header{Name: "Issue 1/" + name, Size: int64(len(data)), Mode: 0o644, Typeflag: tar.TypeReg})
		tw.Write(data)
		return os.WriteFile(filepath.Join(folder, name), data, 0o644)
	})
	if err != nil {
		t.Fatal(err)
	}
	info := []byte(`<ComicInfo><Title>Seven</Title></ComicInfo>`)
	tw.WriteHeader(&tar.Header{Name: "Issue 1/ComicInfo.xml", Size: int64(len(info)), Mode: 0o644, Typeflag: tar.TypeReg})
	tw.Write(info)
	tw.Close()
	cbt := filepath.Join(dir, "pages.cbt")
	os.WriteFile(cbt, tarred.Bytes(), 0o644)
	os.WriteFile(filepath.Join(folder, "ComicInfo.xml"), info, 0o644)
	os.WriteFile(filepath.Join(folder, ".hidden.png"), []byte("x"), 0o644)
	os.Mkdir(filepath.Join(folder, "extras"), 0o755)
	os.WriteFile(filepath.Join(folder, "extras", "0.png"), []byte("x"), 0o644)

	// TAR entries keep their folder.
	a, err := Open(cbt)
	if err != nil {
		t.Fatal(err)
	}
	if got := pageNames(a); !reflect.DeepEqual(got, []string{"Issue 1/1.png", "Issue 1/2.png", "Issue 1/10.png"}) || a.Info == nil {
		t.Errorf("tar pages %v, info %v", got, a.Info)
	}
	a.Close()
	checkPages(t, folder, Folder) // images directly in the folder only
	if _, err := NewArchives(1, time.Minute).Read(folder, "../pages.cbt"); err == nil {
		t.Error("a folder read outside itself")
	}
}

func TestPasswordsAndSplitArchives(t *testing.T) {
	for _, file := range []string{"testdata/password.cb7", "testdata/password-files.cb7", "testdata/password.cbz", "testdata/password.cbr"} {
		if _, err := Open(file); !errors.Is(err, ErrPassword) {
			t.Errorf("%s: %v, want ErrPassword", file, err)
		}
	}

	// All the parts: read from the first.
	a, err := Open("testdata/split.part1.cbr")
	if err != nil {
		t.Fatalf("split archive: %v", err)
	}
	if got := pageNames(a); len(got) != 3 {
		t.Errorf("split archive pages %v", got)
	}
	a.Close()
	if !LaterPart("split.part2.cbr") || !LaterPart("x.PART10.rar") || !LaterPart("y.7z.002") ||
		LaterPart("split.part1.cbr") || LaterPart("Part 2.cbz") || LaterPart("y.7z.001") {
		t.Error("LaterPart")
	}

	// A part missing.
	dir := t.TempDir()
	data, _ := os.ReadFile("testdata/split.part1.cbr")
	alone := filepath.Join(dir, "split.part1.cbr")
	os.WriteFile(alone, data, 0o644)
	if _, err := Open(alone); !errors.Is(err, ErrMultiPart) {
		t.Errorf("a part missing: %v, want ErrMultiPart", err)
	}
	// A ZIP split in parts beside it.
	zipped := filepath.Join(dir, "big.cbz")
	writeZIP(t, zipped, entries(2))
	os.WriteFile(filepath.Join(dir, "big.z01"), []byte("PK"), 0o644)
	if _, err := Open(zipped); !errors.Is(err, ErrMultiPart) {
		t.Errorf("a split ZIP: %v, want ErrMultiPart", err)
	}
}
