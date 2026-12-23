package mail

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"errors"
	"io"
	"mime"
	"mime/multipart"
	"net"
	"net/http/httptest"
	netmail "net/mail"
	"strconv"
	"strings"
	"testing"
	"time"

	"monterrey/server/internal/mail/mailtest"
)

func serverFor(t *testing.T, fake *mailtest.Server, security string) Server {
	t.Helper()
	host, port, err := net.SplitHostPort(fake.Addr)
	if err != nil {
		t.Fatal(err)
	}
	n, _ := strconv.Atoi(port)
	return Server{Host: host, Port: n, Security: security, From: "cafe@example.com"}
}

func TestSend(t *testing.T) {
	// httptest's certificate is for 127.0.0.1.
	web := httptest.NewTLSServer(nil)
	defer web.Close()
	trusted := x509.NewCertPool()
	trusted.AddCert(web.Certificate())
	config := &tls.Config{RootCAs: trusted}

	body := bytes.Repeat([]byte("a book. "), 20_000)
	title := "Émile\r\nBcc: someone@example.com"
	for _, c := range []struct{ security, auth string }{{TLS, "PLAIN"}, {StartTLS, "PLAIN LOGIN"}, {StartTLS, "LOGIN XOAUTH2"}, {None, ""}} {
		t.Run(c.security+" "+c.auth, func(t *testing.T) {
			fake := mailtest.New(t, mailtest.Options{
				Certificate: &web.TLS.Certificates[0], Immediately: c.security == TLS, Auth: c.auth,
				Username: "cafe", Password: "tea pot",
			})
			s := serverFor(t, fake, c.security)
			s.config = config
			if c.security != None {
				s.Username, s.Password = "cafe", "tea pot"
			}
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			defer cancel()
			if err := s.Check(ctx); err != nil {
				t.Fatal(err)
			}
			if got := fake.Messages(); len(got) != 0 {
				t.Fatalf("a check sent %d messages", len(got))
			}
			if err := s.Send(ctx, File{To: "me@kindle.com", Subject: title, Text: "Sent from Cafe.", Name: "Émile.epub",
				Type: "application/epub+zip", Size: int64(len(body)), Body: bytes.NewReader(body)}); err != nil {
				t.Fatal(err)
			}
			got := fake.Messages()
			if len(got) != 1 || got[0].From != "cafe@example.com" || got[0].To != "me@kindle.com" {
				t.Fatalf("got %+v", got)
			}
			m, err := netmail.ReadMessage(bytes.NewReader(got[0].Data))
			if err != nil {
				t.Fatal(err)
			}
			if m.Header.Get("Bcc") != "" {
				t.Error("a title added a header")
			}
			_, params, _ := mime.ParseMediaType(m.Header.Get("Content-Type"))
			parts := multipart.NewReader(m.Body, params["boundary"])
			if _, err := parts.NextPart(); err != nil {
				t.Fatal(err)
			}
			file, err := parts.NextPart()
			if err != nil {
				t.Fatal(err)
			}
			if file.FileName() != "Émile.epub" {
				t.Errorf("named %q", file.FileName())
			}
			read, err := io.ReadAll(base64.NewDecoder(base64.StdEncoding, file))
			if err != nil || !bytes.Equal(read, body) {
				t.Errorf("the file arrived changed: %d bytes, %v", len(read), err)
			}

			if s.Username != "" {
				s.Password = "wrong"
				if err := s.Check(ctx); err == nil {
					t.Error("a wrong password was taken")
				}
			}
		})
	}
}

func TestSendRefused(t *testing.T) {
	fake := mailtest.New(t, mailtest.Options{Size: 100_000})
	s := serverFor(t, fake, None)
	err := s.Send(t.Context(), File{To: "me@kindle.com", Name: "a.pdf", Type: "application/pdf", Size: 90_000, Body: strings.NewReader("")})
	if !errors.Is(err, ErrTooLarge) {
		t.Errorf("a large file: %v", err)
	}
	// Without encryption where it was asked for, nothing is sent.
	s.Security = StartTLS
	if err := s.Check(t.Context()); err == nil {
		t.Error("went on without encryption")
	}
	if len(fake.Messages()) != 0 {
		t.Error("something was sent")
	}
}

func TestValidate(t *testing.T) {
	good := Server{Host: "smtp.example.com", Port: 587, Security: StartTLS, Username: "u", Password: "p", From: "cafe@example.com"}
	if err := good.Validate(); err != nil {
		t.Error(err)
	}
	for name, change := range map[string]func(*Server){
		"host": func(s *Server) { s.Host = "smtp.example.com:25" }, "port": func(s *Server) { s.Port = 0 },
		"security": func(s *Server) { s.Security = "" }, "password in the open": func(s *Server) { s.Security = None },
		"from": func(s *Server) { s.From = "Cafe <cafe@example.com>" }, "two lines": func(s *Server) { s.From = "a@b.c\r\nX: y" },
	} {
		s := good
		change(&s)
		if s.Validate() == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}
