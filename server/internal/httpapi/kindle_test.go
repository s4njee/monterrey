package httpapi

import (
	"bytes"
	"context"
	"net"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"monterrey/server/internal/mail/mailtest"
)

func TestSendToKindle(t *testing.T) {
	app := newApp(t, false, nil)
	admin := app.setupAdmin()
	root := app.sc.Roots()[0]
	koreaderEPUB(t, filepath.Join(root.Path, "book.epub"))
	catalogComic(t, filepath.Join(root.Path, "Naruto v1.cbz"), "", "", "")
	if _, err := app.sc.Scan(context.Background(), root.ID); err != nil {
		t.Fatal(err)
	}
	ids := map[string]string{}
	var list struct{ Items []bookSummary }
	admin.json("GET", "/api/books", nil, 200, &list)
	for _, b := range list.Items {
		ids[b.Format] = b.ID
	}
	send := "/api/books/" + ids["epub"] + "/kindle"

	var mine kindleStatus
	admin.json("GET", "/api/me/kindle", nil, 200, &mine)
	if mine != (kindleStatus{}) {
		t.Fatalf("before it's set up: %+v", mine)
	}
	admin.json("POST", send, nil, 409, nil)

	fake := mailtest.New(t, mailtest.Options{})
	host, port, _ := net.SplitHostPort(fake.Addr)
	n, _ := strconv.Atoi(port)
	settings := map[string]any{"host": host, "port": n, "security": "none", "from": "cafe@example.com"}
	with := func(changes map[string]any) map[string]any {
		out := map[string]any{}
		for _, from := range []map[string]any{settings, changes} {
			for k, v := range from {
				out[k] = v
			}
		}
		return out
	}
	// What can't work isn't kept.
	admin.json("PUT", "/api/admin/mail", with(map[string]any{"username": "cafe", "password": "x"}), 400, nil)
	admin.json("PUT", "/api/admin/mail", with(map[string]any{"security": "starttls"}), 502, nil)
	var kept mailSettings
	admin.json("GET", "/api/admin/mail", nil, 200, &kept)
	if kept.Host != "" {
		t.Fatalf("a server that doesn't work was kept: %+v", kept)
	}
	admin.json("PUT", "/api/admin/mail", settings, 200, &kept)
	if kept.Host != host || kept.Port != n || kept.From != "cafe@example.com" || kept.HasPassword {
		t.Fatalf("%+v", kept)
	}

	admin.json("POST", send, nil, 409, nil) // no address yet
	for _, bad := range []string{"someone@example.com", "x@kindle.com, someone@example.com", "@kindle.com", "a@b@kindle.com"} {
		admin.json("PUT", "/api/me/kindle", map[string]string{"address": bad}, 400, nil)
	}
	admin.json("PUT", "/api/me/kindle", map[string]string{"address": " Reader_1@Kindle.com "}, 200, &mine)
	if mine.Address != "reader_1@kindle.com" || mine.From != "cafe@example.com" {
		t.Fatalf("%+v", mine)
	}
	admin.json("POST", send, nil, 204, nil)
	sent := fake.Messages()
	if len(sent) != 1 || sent[0].To != "reader_1@kindle.com" || !bytes.Contains(sent[0].Data, []byte("Subject: E-reader book")) ||
		!bytes.Contains(sent[0].Data, []byte("filename=book.epub")) {
		t.Fatalf("%+v", sent)
	}
	admin.json("POST", "/api/books/"+ids["cbz"]+"/kindle", nil, 400, nil)

	// A reader who may only read online sends nothing, and has their own address.
	var second struct{ User struct{ ID int64 } }
	admin.json("POST", "/api/admin/users", map[string]any{"username": "second", "password": "a long password", "canDownload": false}, 201, &second)
	reader := app.device("second", "a long password")
	reader.json("GET", "/api/me/kindle", nil, 200, &mine)
	if mine != (kindleStatus{}) {
		t.Fatalf("%+v", mine)
	}
	reader.json("PUT", "/api/me/kindle", map[string]string{"address": "second@kindle.com"}, 200, nil)
	reader.json("POST", send, nil, 403, nil)
	reader.json("GET", "/api/admin/mail", nil, 403, nil)

	// The mail server's own words reach the reader.
	strict := mailtest.New(t, mailtest.Options{Refuse: "550 No such mailbox"})
	_, port, _ = net.SplitHostPort(strict.Addr)
	n, _ = strconv.Atoi(port)
	admin.json("PUT", "/api/admin/mail", with(map[string]any{"port": n}), 200, nil)
	var refused struct{ Error string }
	admin.json("POST", send, nil, 502, &refused)
	if !strings.Contains(refused.Error, "550 No such mailbox") {
		t.Fatalf("%+v", refused)
	}
	if len(fake.Messages()) != 1 || len(strict.Messages()) != 0 {
		t.Fatal("more was sent")
	}

	admin.json("PUT", "/api/admin/mail", map[string]string{"host": ""}, 200, &kept)
	if kept != (mailSettings{}) {
		t.Fatalf("still on: %+v", kept)
	}
	admin.json("POST", send, nil, 409, nil)
}
