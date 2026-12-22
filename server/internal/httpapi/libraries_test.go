package httpapi

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"monterrey/server/internal/library"
)

// TestLibrariesInTheBrowser adds, renames, re-kinds, removes and re-adds a library from
// the books folder (backlog-server.md SRV-2, SRV-8).
func TestLibrariesInTheBrowser(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	comic, err := os.ReadFile(filepath.Join(sampleDir(t), "Comics/Sample Series/Sample Series 001.cbz"))
	if err != nil {
		t.Fatal(err)
	}
	for _, f := range []string{"Manga/Sample/Sample 001.cbz", "Novels/notes.txt"} {
		_ = os.MkdirAll(filepath.Dir(filepath.Join(root, f)), 0o755)
		if err := os.WriteFile(filepath.Join(root, f), comic, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	_ = os.Symlink("/", filepath.Join(root, "escape"))
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) { o.LibraryRoot = root })
	admin := app.setupAdmin()

	type folders struct {
		Root, Path, Parent string
		Folders            []struct {
			Name, Path, Library string
			Books, Folders      int
		}
	}
	var fs folders
	admin.json("GET", "/api/admin/folders", nil, 200, &fs)
	if fs.Path != root || fs.Parent != "" || len(fs.Folders) != 2 || fs.Folders[0].Name != "Manga" || fs.Folders[0].Folders != 1 {
		t.Fatalf("books folder listing: %+v", fs)
	}
	admin.json("GET", "/api/admin/folders?path="+root+"/Manga/Sample", nil, 200, &fs)
	if fs.Parent != root+"/Manga" {
		t.Fatalf("sub folder listing: %+v", fs)
	}
	admin.json("GET", "/api/admin/folders?path=/etc", nil, 400, nil)
	admin.json("GET", "/api/admin/folders?path="+root+"/escape", nil, 400, nil)
	admin.json("GET", "/api/admin/folders?path="+root+"/../", nil, 400, nil)

	type lib struct {
		ID                 int64
		Name, Source, Kind string
		Books              int
	}
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "Books", "path": root + "/Manga"}, 409, nil) // env library's name
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "X", "path": "/tmp"}, 400, nil)
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "X", "path": root + "/Manga", "kind": "audio"}, 400, nil)
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "a=b", "path": root + "/Manga"}, 400, nil)
	var manga lib
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "Manga", "path": root + "/Manga", "kind": "manga"}, 201, &manga)
	if manga.Source != "web" || manga.Kind != "manga" {
		t.Fatalf("created %+v", manga)
	}
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "Inner", "path": root + "/Manga/Sample"}, 409, nil)
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "Outer", "path": root}, 409, nil)
	admin.json("GET", "/api/admin/folders", nil, 200, &fs)
	if fs.Folders[0].Library != "Manga" || fs.Folders[1].Library != "" {
		t.Fatalf("listing doesn't mark the library's folder: %+v", fs)
	}
	if _, err := app.sc.Scan(ctx, manga.ID); err != nil {
		t.Fatal(err)
	}

	type books struct {
		Items []struct {
			ID, ReadingDirection string
			LibraryID            int64
		}
	}
	direction := func() (string, string) {
		t.Helper()
		var bs books
		admin.json("GET", fmt.Sprintf("/api/books?library=%d", manga.ID), nil, 200, &bs)
		if len(bs.Items) != 1 {
			t.Fatalf("manga library books: %+v", bs)
		}
		return bs.Items[0].ID, bs.Items[0].ReadingDirection
	}
	id, dir := direction()
	if dir != "rtl" {
		t.Fatalf("a comic in a Manga library reads %q", dir)
	}
	var me struct{ User struct{ ID int64 } }
	admin.json("GET", "/api/me", nil, 200, &me)
	reading := "reading"
	if err := app.st.SetUserBook(ctx, me.User.ID, id, &reading, true, true); err != nil {
		t.Fatal(err)
	}

	admin.json("PATCH", fmt.Sprintf("/api/admin/libraries/%d", manga.ID), map[string]any{"name": "Comics", "kind": "comics"}, 200, &manga)
	if manga.Name != "Comics" || manga.Kind != "comics" {
		t.Fatalf("updated %+v", manga)
	}
	if _, dir := direction(); dir != "ltr" {
		t.Fatalf("a comic in a Comics library reads %q", dir)
	}

	var all []lib
	admin.json("GET", "/api/admin/libraries", nil, 200, &all)
	env := all[0]
	if env.Name != "Books" || env.Source != "env" {
		t.Fatalf("libraries: %+v", all)
	}
	path := fmt.Sprintf("/api/admin/libraries/%d", env.ID)
	admin.json("PATCH", path, map[string]any{"name": "Novels"}, 409, nil)
	admin.json("PATCH", path, map[string]any{"name": "Books", "kind": "manga"}, 200, nil)
	admin.json("PATCH", fmt.Sprintf("/api/admin/libraries/%d", manga.ID), map[string]any{"name": "books"}, 409, nil)
	admin.json("DELETE", path, nil, 409, nil)

	// Removing hides the library and its books; adding the folder again brings them back.
	admin.json("DELETE", fmt.Sprintf("/api/admin/libraries/%d", manga.ID), nil, 204, nil)
	admin.json("DELETE", fmt.Sprintf("/api/admin/libraries/%d", manga.ID), nil, 404, nil)
	admin.json("GET", "/api/admin/libraries", nil, 200, &all)
	if len(all) != 1 {
		t.Fatalf("removed library still listed: %+v", all)
	}
	admin.json("GET", "/api/books/"+id, nil, 404, nil)
	var bs books
	admin.json("GET", "/api/books", nil, 200, &bs)
	if len(bs.Items) != 0 {
		t.Fatalf("removed library's books still listed: %+v", bs)
	}

	var back lib
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "Manga", "path": root + "/Manga/", "kind": "manga"}, 201, &back)
	if back.ID != manga.ID {
		t.Fatalf("re-added library has id %d, was %d", back.ID, manga.ID)
	}
	if _, err := app.sc.Scan(ctx, back.ID); err != nil {
		t.Fatal(err)
	}
	var detail struct{ State struct{ Status string } }
	admin.json("GET", "/api/books/"+id, nil, 200, &detail)
	if detail.State.Status != "reading" {
		t.Fatalf("reading state after re-adding: %+v", detail)
	}
	if _, dir := direction(); dir != "rtl" {
		t.Fatal("kind not set when re-added")
	}
}

func TestLibrariesNeedTheBooksFolder(t *testing.T) {
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) { o.LibraryRoot = "/does/not/exist" })
	admin := app.setupAdmin()
	admin.json("GET", "/api/admin/folders", nil, 409, nil)
	app2 := newApp(t, false, nil)
	app2.setupAdmin().json("GET", "/api/admin/folders", nil, 404, nil)
}

// TestLibraryFoldersAndSettings sets up a library of several folders and changes its
// folders and settings, as Kavita's library dialog does: books keep their ids and reading
// history while folders come and go, and the settings change what's listed.
func TestLibraryFoldersAndSettings(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	for dst, src := range map[string]string{
		"Comics/Marvel/Sample Series 001.cbz": "Comics/Sample Series/Sample Series 001.cbz",
		"Comics/DC/Sample Series 002.cbz":     "Comics/Sample Series/Sample Series 002.cbz",
		"Other/Indie/Persuasion.epub":         "Books/jane-austen_persuasion.epub",
	} {
		data, err := os.ReadFile(filepath.Join(sampleDir(t), src))
		if err != nil {
			t.Fatal(err)
		}
		_ = os.MkdirAll(filepath.Dir(filepath.Join(root, dst)), 0o755)
		if err := os.WriteFile(filepath.Join(root, dst), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	app := newAppWithUploadDir(t, false, nil, "", func(o *Options) { o.LibraryRoot = root })
	admin := app.setupAdmin()
	marvel, dc, indie := root+"/Comics/Marvel", root+"/Comics/DC", root+"/Other/Indie"

	type lib struct {
		ID                        int64
		Name, Root                string
		Folders, Formats, Exclude []string
		Watch, OnHome, InSearch   bool
	}
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "X", "folders": []string{root + "/Comics", dc}}, 400, nil)
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "X", "folders": []string{}}, 400, nil)
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "X", "folders": []string{marvel}, "formats": []string{"mobi"}}, 400, nil)
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "X", "folders": []string{marvel}, "exclude": []string{"["}}, 400, nil)
	var comics lib
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "Comics", "folders": []string{marvel, dc, marvel}, "kind": "comics"}, 201, &comics)
	if len(comics.Folders) != 2 || !comics.Watch || !comics.OnHome || !comics.InSearch || len(comics.Formats) != 0 {
		t.Fatalf("created %+v", comics)
	}
	admin.json("POST", "/api/admin/libraries", map[string]any{"name": "Other", "folders": []string{dc}}, 409, nil)

	scan := func() map[string]string { // relative path -> book id
		t.Helper()
		if _, err := app.sc.Scan(ctx, comics.ID); err != nil {
			t.Fatal(err)
		}
		files, _, err := app.st.LibraryFiles(ctx, comics.ID)
		if err != nil {
			t.Fatal(err)
		}
		out := map[string]string{}
		for rel, states := range files {
			for _, s := range states {
				if !s.Missing {
					out[rel] = s.ID
				}
			}
		}
		return out
	}
	listed := func(query string) int {
		t.Helper()
		var bs struct{ Items []struct{ ID string } }
		admin.json("GET", "/api/books?"+query, nil, 200, &bs)
		return len(bs.Items)
	}
	books := scan()
	marvelID, dcID := books["Marvel/Sample Series 001.cbz"], books["DC/Sample Series 002.cbz"]
	if len(books) != 2 || marvelID == "" || dcID == "" {
		t.Fatalf("books = %v", books)
	}
	var me struct{ User struct{ ID int64 } }
	admin.json("GET", "/api/me", nil, 200, &me)
	reading := "reading"
	if err := app.st.SetUserBook(ctx, me.User.ID, marvelID, &reading, true, true); err != nil {
		t.Fatal(err)
	}

	// A folder in another part of the books folder: book paths now start further up.
	path := fmt.Sprintf("/api/admin/libraries/%d", comics.ID)
	admin.json("PATCH", path, map[string]any{"folders": []string{marvel, dc, indie}}, 200, &comics)
	if len(comics.Folders) != 3 {
		t.Fatalf("folders = %v", comics.Folders)
	}
	books = scan()
	if len(books) != 3 || books["Comics/Marvel/Sample Series 001.cbz"] != marvelID || books["Other/Indie/Persuasion.epub"] == "" {
		t.Fatalf("after adding a folder: %v", books)
	}
	var detail struct{ State struct{ Status string } }
	admin.json("GET", "/api/books/"+marvelID, nil, 200, &detail)
	if detail.State.Status != "reading" {
		t.Fatalf("reading state after adding a folder: %+v", detail)
	}

	// Down to one folder, then back: the dropped folder's books come back as they were.
	admin.json("PATCH", path, map[string]any{"folders": []string{marvel}}, 200, nil)
	if books = scan(); len(books) != 1 || books["Sample Series 001.cbz"] != marvelID {
		t.Fatalf("after removing folders: %v", books)
	}
	admin.json("PATCH", path, map[string]any{"folders": []string{marvel, dc}}, 200, nil)
	if books = scan(); len(books) != 2 || books["DC/Sample Series 002.cbz"] != dcID {
		t.Fatalf("after adding a folder back: %v", books)
	}
	admin.json("PATCH", path, map[string]any{"folders": []string{marvel, dc, indie}}, 200, nil)
	scan()

	// Formats and exclude patterns change what the scan lists.
	admin.json("PATCH", path, map[string]any{"formats": []string{"cbz", "CBZ"}}, 200, &comics)
	if !slices.Equal(comics.Formats, []string{"cbz"}) {
		t.Fatalf("formats = %v", comics.Formats)
	}
	if books = scan(); len(books) != 2 {
		t.Fatalf("cbz only: %v", books)
	}
	admin.json("PATCH", path, map[string]any{"formats": library.Formats[:len(library.Formats)-1], "exclude": []string{"*001.CBZ", " "}}, 200, &comics)
	if len(comics.Formats) != 0 || !slices.Equal(comics.Exclude, []string{"*001.CBZ"}) {
		t.Fatalf("settings = %+v", comics)
	}
	if books = scan(); len(books) != 2 || books["Comics/Marvel/Sample Series 001.cbz"] != "" {
		t.Fatalf("issue 1 excluded: %v", books)
	}
	admin.json("PATCH", path, map[string]any{"exclude": []string{}}, 200, nil)
	scan()

	// Left off Home, and out of searches of every library.
	var home struct{ Shelf []struct{ ID string } }
	admin.json("GET", "/api/home", nil, 200, &home)
	if len(home.Shelf) != 3 {
		t.Fatalf("home shelf: %+v", home)
	}
	if listed("q=persuasion") != 1 {
		t.Fatal("search doesn't find the book")
	}
	admin.json("PATCH", path, map[string]any{"onHome": false, "inSearch": false, "watch": false}, 200, &comics)
	if comics.OnHome || comics.InSearch || comics.Watch {
		t.Fatalf("settings = %+v", comics)
	}
	admin.json("GET", "/api/home", nil, 200, &home)
	if len(home.Shelf) != 0 {
		t.Fatalf("home shelf with the library left off: %+v", home)
	}
	if listed("q=persuasion") != 0 || listed(fmt.Sprintf("q=persuasion&library=%d", comics.ID)) != 1 || listed("") != 3 {
		t.Fatal("search of every library looks in a library left out of it")
	}
	if r, _ := app.sc.Root(comics.ID); !r.NoWatch {
		t.Fatal("scanner still watches the library")
	}

	// The settings are kept, and a library from MONTERREY_LIBRARIES keeps its folders.
	var all []lib
	admin.json("GET", "/api/admin/libraries", nil, 200, &all)
	if len(all) != 2 || all[1].Name != "Comics" || all[1].OnHome || len(all[1].Folders) != 3 {
		t.Fatalf("libraries: %+v", all)
	}
	admin.json("PATCH", fmt.Sprintf("/api/admin/libraries/%d", all[0].ID), map[string]any{"folders": []string{root + "/Other"}}, 409, nil)
	admin.json("PATCH", fmt.Sprintf("/api/admin/libraries/%d", all[0].ID), map[string]any{"exclude": []string{"Extras"}}, 200, nil)
}
