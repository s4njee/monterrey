package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"slices"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/tracker"
)

// fakeAniList is one reader's list there, with Naruto in it.
type fakeAniList struct {
	status            string
	volumes, chapters int
	refuse            bool
	down              int // the status to answer with, when not 0
	saved             []string
}

func (f *fakeAniList) answer(_ *http.Request, body string) (int, string) {
	var q struct {
		Query     string
		Variables map[string]any
	}
	_ = json.Unmarshal([]byte(body), &q)
	naruto := `"id":20,"siteUrl":"https://anilist.co/manga/20","format":"MANGA","title":{"userPreferred":"NARUTO"},"startDate":{"year":1999}`
	switch {
	case f.down != 0:
		return f.down, `{"errors":[{"message":"no"}]}`
	case f.refuse:
		return 400, `{"data":null,"errors":[{"message":"Invalid token","status":400}]}`
	case strings.Contains(q.Query, "Viewer"):
		return 200, `{"data":{"Viewer":{"name":"reader-there"}}}`
	case strings.Contains(q.Query, "search:"):
		return 200, `{"data":{"Page":{"media":[{` + naruto + `}]}}}`
	case q.Variables["id"] != 20.0:
		return 404, `{"data":{"Media":null},"errors":[{"message":"Not Found.","status":404}]}`
	case strings.Contains(q.Query, "SaveMediaListEntry"):
		f.status = fmt.Sprint(q.Variables["status"])
		if v, ok := q.Variables["volumes"].(float64); ok {
			f.volumes = int(v)
		}
		if v, ok := q.Variables["chapters"].(float64); ok {
			f.chapters = int(v)
		}
		f.saved = append(f.saved, fmt.Sprint(f.status, " ", f.volumes, " ", f.chapters))
		return 200, `{"data":{"SaveMediaListEntry":{"id":1}}}`
	case strings.Contains(q.Query, "mediaListEntry"):
		entry := "null"
		if f.status != "" {
			entry = fmt.Sprintf(`{"status":%q,"progress":%d,"progressVolumes":%d}`, f.status, f.chapters, f.volumes)
		}
		return 200, `{"data":{"Media":{"id":20,"volumes":3,"chapters":null,"mediaListEntry":` + entry + `}}}`
	}
	return 200, `{"data":{"Media":{` + naruto + `}}}`
}

func TestTracker(t *testing.T) {
	list := &fakeAniList{}
	net := &roundTrip{answer: list.answer}
	online := &http.Client{Transport: net}
	app, admin, ids := comicApp(t, "", func(o *Options) { o.Online = online })
	now := time.Now()
	app.st.SetClock(func() time.Time { return now })
	sending := newTracking(app.st, online, slog.New(slog.DiscardHandler))
	sending.pace = 0
	// send passes the time a finished book waits, and sends.
	send := func() time.Duration {
		now = now.Add(2 * time.Minute)
		return sending.send(context.Background())
	}
	finish := func(title, status string) {
		t.Helper()
		admin.json("PUT", "/api/books/"+ids[title]+"/state", map[string]any{"status": status}, 200, nil)
	}
	var books struct {
		Items []struct {
			ID   string
			Name string
		}
	}
	admin.json("GET", "/api/series", nil, 200, &books)
	series := map[string]string{}
	for _, s := range books.Items {
		series[s.Name] = "/api/series/" + s.ID + "/tracker"
	}

	// Off until the admin sets it up, a reader connects and chooses a series.
	var mine trackerStatus
	admin.json("GET", "/api/me/tracker", nil, 200, &mine)
	if mine.ConnectPage != "" || mine.Name != "" {
		t.Fatalf("%+v", mine)
	}
	admin.json("PUT", "/api/me/tracker", map[string]string{"token": "tok"}, 409, nil)
	admin.json("PUT", "/api/admin/tracker", map[string]string{"clientId": "secret!"}, 400, nil)
	var client trackerSettings
	admin.json("PUT", "/api/admin/tracker", map[string]string{"clientId": " 4321 "}, 200, &client)
	if client != (trackerSettings{ClientID: "4321", Redirect: tracker.PinPage}) {
		t.Fatalf("%+v", client)
	}
	finish("Naruto Vol. 1", "finished")
	admin.json("PUT", series["Naruto"], map[string]int{"mediaId": 20}, 409, nil)
	admin.json("GET", "/api/me/tracker/search?q=naruto", nil, 409, nil)
	send()
	if len(net.seen) != 0 {
		t.Fatalf("asked %s before anyone connected", net.bodies[0])
	}

	list.refuse = true
	admin.json("PUT", "/api/me/tracker", map[string]string{"token": "bad"}, 400, nil)
	list.refuse = false
	// {"exp":2000000000}
	admin.json("PUT", "/api/me/tracker", map[string]string{"token": "e30.eyJleHAiOjIwMDAwMDAwMDB9\n.c2ln"}, 200, &mine)
	if mine.Name != "reader-there" || mine.ExpiresAt != 2000000000 || mine.ConnectPage != "https://anilist.co/api/v2/oauth/authorize?client_id=4321&response_type=token" {
		t.Fatalf("%+v", mine)
	}
	if _, body := admin.do("GET", "/api/me/tracker", nil); strings.Contains(string(body), "c2ln") {
		t.Fatalf("the token came back: %s", body)
	}
	var found []tracker.Media
	admin.json("GET", "/api/me/tracker/search?q=naruto", nil, 200, &found)
	if len(found) != 1 || found[0] != (tracker.Media{ID: 20, Title: "NARUTO", Year: 1999, Kind: "MANGA", Page: "https://anilist.co/manga/20"}) {
		t.Fatalf("%+v", found)
	}
	finish("Bleach Vol. 1", "finished")
	asked := len(net.seen)
	if send(); len(net.seen) != asked {
		t.Fatal("sent a series nobody chose")
	}

	// Choosing it sends what's finished already.
	admin.json("PUT", series["Naruto"], map[string]int{"mediaId": 21}, 404, nil)
	admin.json("PUT", series["Naruto"], map[string]int{"mediaId": 20}, 200, &mine)
	if len(mine.Series) != 1 || mine.Series[0].Title != "NARUTO" || mine.Series[0].Series != "Naruto" || mine.Series[0].Due == 0 {
		t.Fatalf("%+v", mine.Series)
	}
	send()
	admin.json("GET", "/api/me/tracker", nil, 200, &mine)
	if s := mine.Series[0]; s.Volumes != 1 || s.Due != 0 || s.SentAt == 0 || s.Error != "" {
		t.Fatalf("%+v", s)
	}
	// A slip that's taken back sends nothing, and neither does starting a book.
	finish("Naruto Vol. 2", "finished")
	sending.send(context.Background())
	finish("Naruto Vol. 2", "reading")
	send()
	// Nothing on the list is lowered.
	list.volumes = 2
	admin.json("PUT", series["Naruto"], map[string]int{"mediaId": 20}, 200, nil)
	send()
	if want := []string{"CURRENT 1 0"}; !slices.Equal(list.saved, want) {
		t.Fatalf("saved %q, want %q", list.saved, want)
	}

	// AniList down: tried again later. Busy: left alone. The last volume completes it.
	list.down = 403
	finish("Naruto Vol. 3", "finished")
	send()
	admin.json("GET", "/api/me/tracker", nil, 200, &mine)
	if s := mine.Series[0]; s.Error == "" || s.Due <= now.Unix() {
		t.Fatalf("%+v", s)
	}
	now = now.Add(time.Hour)
	list.down = 429
	if wait := send(); wait != time.Minute {
		t.Fatalf("waits %s", wait)
	}
	list.down = 0
	send()
	if last := list.saved[len(list.saved)-1]; last != "COMPLETED 3 0" {
		t.Fatalf("saved %q", list.saved)
	}

	// Once AniList refuses the token nothing is sent until they connect again.
	list.status, list.refuse = "CURRENT", true
	finish("Naruto Vol. 2", "finished")
	send()
	admin.json("GET", "/api/me/tracker", nil, 200, &mine)
	asked = len(net.seen)
	if send(); !mine.Refused || len(net.seen) != asked {
		t.Fatalf("%+v", mine)
	}
	list.refuse, list.volumes = false, 0
	admin.json("PUT", "/api/me/tracker", map[string]string{"token": "new"}, 200, &mine)
	if mine.Refused || len(mine.Series) != 1 {
		t.Fatalf("%+v", mine)
	}
	send()
	if last := list.saved[len(list.saved)-1]; len(list.saved) != 3 || last != "COMPLETED 3 0" {
		t.Fatalf("saved %q", list.saved)
	}

	// What's private isn't sent, unlocked or not, and isn't listed while locked.
	admin.json("PUT", "/api/me/private", map[string]any{"new": "2468"}, 200, nil)
	admin.json("POST", "/api/me/private/unlock", map[string]any{"pin": "2468"}, 200, nil)
	private := []string{ids["Naruto Vol. 3"]}
	admin.json("PATCH", "/api/me/private", map[string]any{"private": true, "books": private}, 200, nil)
	list.status, list.volumes, list.saved = "", 0, nil
	admin.json("PUT", series["Naruto"], map[string]int{"mediaId": 20}, 200, nil)
	send()
	if want := []string{"CURRENT 2 0"}; !slices.Equal(list.saved, want) {
		t.Fatalf("saved %q, want %q", list.saved, want)
	}
	private = append(private, ids["Naruto Vol. 1"], ids["Naruto Vol. 2"])
	admin.json("PATCH", "/api/me/private", map[string]any{"private": true, "books": private}, 200, nil)
	if admin.json("GET", "/api/me/tracker", nil, 200, &mine); len(mine.Series) != 1 {
		t.Fatalf("unlocked: %+v", mine.Series)
	}
	admin.json("POST", "/api/me/private/lock", nil, 200, nil)
	if admin.json("GET", "/api/me/tracker", nil, 200, &mine); len(mine.Series) != 0 {
		t.Fatalf("locked: %+v", mine.Series)
	}
	admin.json("POST", "/api/me/private/unlock", map[string]any{"pin": "2468"}, 200, nil)

	// Off for the series, the reader or everyone is off.
	admin.json("DELETE", series["Naruto"], nil, 200, &mine)
	if len(mine.Series) != 0 {
		t.Fatalf("%+v", mine)
	}
	admin.json("PUT", series["Naruto"], map[string]int{"mediaId": 20}, 200, nil)
	admin.json("PUT", "/api/admin/tracker", map[string]string{"clientId": ""}, 200, nil)
	asked = len(net.seen)
	send()
	admin.json("DELETE", "/api/me/tracker", nil, 204, nil)
	admin.json("PUT", "/api/admin/tracker", map[string]string{"clientId": "4321"}, 200, nil)
	send()
	if len(net.seen) != asked {
		t.Fatal("sent something while off")
	}
	// Only AniList was asked, and told nothing about this server.
	for i, r := range net.seen {
		if r.URL.String() != "https://graphql.anilist.co" || strings.Contains(net.bodies[i]+fmt.Sprint(r.Header), "ada") {
			t.Errorf("sent %s %v %s", r.URL, r.Header, net.bodies[i])
		}
	}
}
