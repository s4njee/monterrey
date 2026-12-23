package httpapi

import (
	"compress/gzip"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

func TestCompress(t *testing.T) {
	long := strings.Repeat("a tolerable prospect ", 200)
	handler := compress(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		w.Header().Set("Content-Type", q.Get("type"))
		w.Header().Set("Content-Length", fmt.Sprint(len(q.Get("body"))))
		if etag := q.Get("etag"); etag != "" {
			w.Header().Set("ETag", etag)
		}
		if q.Get("status") != "" {
			w.WriteHeader(http.StatusNotFound)
		}
		// In two parts, as an encoder may write it.
		half := len(q.Get("body")) / 2
		_, _ = io.WriteString(w, q.Get("body")[:half])
		_, _ = io.WriteString(w, q.Get("body")[half:])
	}))
	for _, c := range []struct {
		name, kind, body, accept, method string
		more                             string
		header                           http.Header
		want                             bool
	}{
		{name: "a list", kind: "application/json", body: long, accept: "gzip, deflate, br", want: true},
		{name: "a script", kind: "text/javascript; charset=utf-8", body: long, accept: "gzip", want: true},
		{name: "a short answer", kind: "application/json", body: "{}", accept: "gzip"},
		{name: "a cover", kind: "image/jpeg", body: long, accept: "gzip"},
		{name: "a client that doesn't take it", kind: "application/json", body: long, accept: "br"},
		{name: "a client that refuses it", kind: "application/json", body: long, accept: "gzip;q=0, br"},
		{name: "a part of a file", kind: "application/json", body: long, accept: "gzip", header: http.Header{"Range": {"bytes=0-10"}}},
		{name: "a file with a tag", kind: "application/json", body: long, accept: "gzip", more: "&etag=x"},
		{name: "an error", kind: "application/json", body: long, accept: "gzip", more: "&status=404"},
		{name: "a change", kind: "application/json", body: long, accept: "gzip", method: http.MethodPost},
	} {
		t.Run(c.name, func(t *testing.T) {
			r := httptest.NewRequest(max(c.method, "GET"), "/?"+url.Values{"type": {c.kind}, "body": {c.body}}.Encode()+c.more, nil)
			for k, v := range c.header {
				r.Header[k] = v
			}
			r.Header.Set("Accept-Encoding", c.accept)
			w := httptest.NewRecorder()
			handler.ServeHTTP(w, r)
			res := w.Result()
			var body io.Reader = res.Body
			if got := res.Header.Get("Content-Encoding") == "gzip"; got != c.want {
				t.Fatalf("gzipped: %v, want %v", got, c.want)
			}
			if c.want {
				if w.Body.Len() > len(c.body)/3 || res.Header.Get("Content-Length") != "" || res.Header.Get("Vary") != "Accept-Encoding" {
					t.Errorf("%d bytes, %v", w.Body.Len(), res.Header)
				}
				gz, err := gzip.NewReader(res.Body)
				if err != nil {
					t.Fatal(err)
				}
				body = gz
			}
			if got, err := io.ReadAll(body); err != nil || string(got) != c.body {
				t.Errorf("body: %d bytes, %v", len(got), err)
			}
		})
	}
}
