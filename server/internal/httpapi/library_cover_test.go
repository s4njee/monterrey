package httpapi

import (
	"bytes"
	"fmt"
	"image"
	"image/jpeg"
	"testing"
)

// An admin gives a library its own cover, and only readers of that library see it (B14.11).
func TestLibraryCover(t *testing.T) {
	app := newAppWithUploadDir(t, false, nil, t.TempDir())
	admin := app.setupAdmin()
	books, uploads := app.root("Books").ID, app.root("Uploads").ID
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bob", "password": "reader-password", "libraryIds": []int64{uploads}}, 201, nil)
	bob := app.web()
	bob.json("POST", "/api/auth/login", map[string]string{"username": "bob", "password": "reader-password"}, 200, nil)

	var picture bytes.Buffer
	_ = jpeg.Encode(&picture, image.NewRGBA(image.Rect(0, 0, 600, 900)), nil)
	path := fmt.Sprintf("/api/admin/libraries/%d/cover", books)
	put := func(c *client, path string, body []byte, want int) {
		t.Helper()
		if res, data := c.request("PUT", path, bytes.NewReader(body), "image/jpeg"); res.StatusCode != want {
			t.Fatalf("PUT %s: %d, want %d: %s", path, res.StatusCode, want, data)
		}
	}
	type lib struct {
		ID    int64
		Cover *coverURL
	}
	cover := func(c *client, id int64) *coverURL {
		t.Helper()
		var libs []lib
		c.json("GET", "/api/libraries", nil, 200, &libs)
		for _, l := range libs {
			if l.ID == id {
				return l.Cover
			}
		}
		t.Fatalf("no library %d in %+v", id, libs)
		return nil
	}

	put(bob, path, picture.Bytes(), 403)
	put(admin, path, []byte("not a picture"), 422)
	put(admin, "/api/admin/libraries/9999/cover", picture.Bytes(), 404)
	if cover(admin, books) != nil {
		t.Fatal("a cover before one was set")
	}
	put(admin, path, picture.Bytes(), 200)
	first := cover(admin, books)
	if first == nil {
		t.Fatal("no cover after one was set")
	}
	res, data := admin.do("GET", first.Small, nil)
	img, err := jpeg.Decode(bytes.NewReader(data))
	if res.StatusCode != 200 || err != nil || img.Bounds().Dx() != 260 {
		t.Fatalf("cover: %d, %v", res.StatusCode, err)
	}
	if res, _ := bob.do("GET", first.Small, nil); res.StatusCode != 404 {
		t.Errorf("someone without the library got %d for its cover", res.StatusCode)
	}
	if cover(bob, uploads) != nil {
		t.Error("the other library has a cover")
	}
	admin.json("DELETE", path, nil, 200, nil)
	if cover(admin, books) != nil {
		t.Error("the cover is still listed after it was removed")
	}
	if res, _ := admin.do("GET", first.Small, nil); res.StatusCode != 404 {
		t.Errorf("a removed cover answers %d", res.StatusCode)
	}
}
