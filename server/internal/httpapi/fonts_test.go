package httpapi

import (
	"bytes"
	"encoding/json"
	"net/url"
	"testing"

	"golang.org/x/image/font/gofont/goregular"
)

// Fonts an admin uploads for everyone (B3.9): listed for every reader, served
// as the file, and chosen in the reading settings as server:<id>.
func TestUploadedFonts(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	admin.json("POST", "/api/admin/users", map[string]any{"username": "bea", "password": pw}, 201, nil)
	reader := app.device("bea", pw)

	upload := func(c *client, query url.Values, data []byte) (int, []byte) {
		res, body := c.request("POST", "/api/admin/fonts?"+query.Encode(), bytes.NewReader(data), "application/octet-stream")
		return res.StatusCode, body
	}
	if code, _ := upload(reader, url.Values{"filename": {"Go.ttf"}}, goregular.TTF); code != 403 {
		t.Fatalf("a reader uploaded a font: %d", code)
	}
	var font struct{ ID, Family, Format string }
	code, body := upload(admin, url.Values{"filename": {"Go-Regular.ttf"}}, goregular.TTF)
	if code != 201 {
		t.Fatalf("upload: %d %s", code, body)
	}
	decode(t, body, &font)
	// The family comes from the file's own names.
	if font.Family != "Go" || font.Format != "ttf" || len(font.ID) != 16 {
		t.Fatalf("font = %+v", font)
	}
	if code, _ := upload(admin, url.Values{}, goregular.TTF); code != 409 {
		t.Fatalf("the same file again: %d", code)
	}
	if code, _ := upload(admin, url.Values{"filename": {"notes.txt"}}, []byte("not a font")); code != 422 {
		t.Fatalf("a text file: %d", code)
	}
	// WOFF2 is compressed: the family comes from ?family=, or the file's name.
	woff2 := append([]byte("wOF2"), make([]byte, 60)...)
	var named struct{ Family string }
	code, body = upload(admin, url.Values{"filename": {"C:\\fonts\\Brand Serif.woff2"}}, woff2)
	if code != 201 {
		t.Fatalf("woff2: %d %s", code, body)
	}
	decode(t, body, &named)
	if named.Family != "Brand Serif" {
		t.Fatalf("woff2 family = %q", named.Family)
	}

	var list struct {
		Fonts []struct{ ID, Family, Format string }
	}
	reader.json("GET", "/api/fonts", nil, 200, &list)
	if len(list.Fonts) != 2 || list.Fonts[0].Family != "Brand Serif" || list.Fonts[1].ID != font.ID {
		t.Fatalf("list = %+v", list)
	}
	res, file := reader.request("GET", "/api/fonts/"+font.ID, nil, "")
	if res.StatusCode != 200 || res.Header.Get("Content-Type") != "font/ttf" || !bytes.Equal(file, goregular.TTF) ||
		res.Header.Get("Cache-Control") != "private, max-age=31536000, immutable" {
		t.Fatalf("file: %d %v", res.StatusCode, res.Header)
	}
	if res, _ := app.web().request("GET", "/api/fonts/"+font.ID, nil, ""); res.StatusCode != 401 {
		t.Fatalf("signed out: %d", res.StatusCode)
	}

	// Chosen like any font; a font id must look like one.
	reader.json("PUT", "/api/me/settings", map[string]any{"settings": map[string]any{"font": "server:" + font.ID}, "version": 2, "updatedAt": 1}, 200, nil)
	reader.json("PUT", "/api/me/settings", map[string]any{"settings": map[string]any{"font": "server:../x"}, "version": 2, "updatedAt": 2}, 400, nil)

	res, _ = admin.request("DELETE", "/api/admin/fonts/"+font.ID, nil, "")
	if res.StatusCode != 204 {
		t.Fatalf("delete: %d", res.StatusCode)
	}
	if res, _ := reader.request("GET", "/api/fonts/"+font.ID, nil, ""); res.StatusCode != 404 {
		t.Fatalf("deleted font: %d", res.StatusCode)
	}
}

func decode(t *testing.T, body []byte, out any) {
	t.Helper()
	if err := json.Unmarshal(body, out); err != nil {
		t.Fatalf("%v: %s", err, body)
	}
}
