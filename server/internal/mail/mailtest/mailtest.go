// Package mailtest is a mail server for tests: it keeps what it's given.
package mailtest

import (
	"bufio"
	"crypto/tls"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"net/textproto"
	"strings"
	"sync"
	"testing"
)

type Options struct {
	Certificate *tls.Certificate // nil: no encryption
	Immediately bool             // encrypted from the start, not with STARTTLS
	Auth        string           // the ways to sign in that it offers, "" for none
	Username    string
	Password    string
	Size        int    // the largest message it says it takes
	Refuse      string // the answer to every recipient, such as "550 No such mailbox"
}

type Message struct {
	From, To string
	Data     []byte
}

type Server struct {
	Addr string
	o    Options

	mu   sync.Mutex
	sent []Message
}

func New(t testing.TB, o Options) *Server {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	s := &Server{Addr: l.Addr().String(), o: o}
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			go s.serve(conn)
		}
	}()
	return s
}

// Messages are those taken so far.
func (s *Server) Messages() []Message {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]Message(nil), s.sent...)
}

func (s *Server) serve(conn net.Conn) {
	defer func() { _ = conn.Close() }()
	secure := false
	start := func() {
		conn = tls.Server(conn, &tls.Config{Certificates: []tls.Certificate{*s.o.Certificate}})
		secure = true
	}
	if s.o.Immediately {
		start()
	}
	lines := bufio.NewReader(conn)
	say := func(text string) { _, _ = fmt.Fprintf(conn, "%s\r\n", text) }
	read := func() (string, bool) {
		line, err := lines.ReadString('\n')
		return strings.TrimRight(line, "\r\n"), err == nil
	}
	ask := func(text string) string {
		say("334 " + base64.StdEncoding.EncodeToString([]byte(text)))
		line, _ := read()
		answer, _ := base64.StdEncoding.DecodeString(line)
		return string(answer)
	}
	say("220 ready")
	signedIn := s.o.Auth == ""
	var m Message
	for {
		line, ok := read()
		if !ok {
			return
		}
		verb, rest, _ := strings.Cut(line, " ")
		switch strings.ToUpper(verb) {
		case "EHLO":
			say("250-hello")
			if s.o.Certificate != nil && !secure {
				say("250-STARTTLS")
			}
			if s.o.Auth != "" && secure {
				say("250-AUTH " + s.o.Auth)
			}
			say(fmt.Sprintf("250 SIZE %d", s.o.Size))
		case "STARTTLS":
			if s.o.Certificate == nil {
				say("502 no")
				continue
			}
			say("220 go on")
			start()
			lines = bufio.NewReader(conn)
		case "AUTH":
			way, first, _ := strings.Cut(rest, " ")
			var name, password string
			if way == "PLAIN" {
				plain, _ := base64.StdEncoding.DecodeString(first)
				if parts := strings.Split(string(plain), "\x00"); len(parts) == 3 {
					name, password = parts[1], parts[2]
				}
			} else {
				name, password = ask("Username:"), ask("Password:")
			}
			if signedIn = name == s.o.Username && password == s.o.Password; signedIn {
				say("235 welcome")
			} else {
				say("535 Wrong username or password")
			}
		case "MAIL":
			if !signedIn {
				say("530 sign in first")
				continue
			}
			m = Message{From: between(rest)}
			say("250 ok")
		case "RCPT":
			if s.o.Refuse != "" {
				say(s.o.Refuse)
				continue
			}
			m.To = between(rest)
			say("250 ok")
		case "DATA":
			say("354 go on")
			data, err := io.ReadAll(textproto.NewReader(lines).DotReader())
			if err != nil {
				return
			}
			m.Data = data
			s.mu.Lock()
			s.sent = append(s.sent, m)
			s.mu.Unlock()
			say("250 taken")
		case "RSET":
			say("250 ok")
		case "QUIT":
			say("221 bye")
			return
		default:
			say("500 what?")
		}
	}
}

func between(s string) string {
	_, s, _ = strings.Cut(s, "<")
	s, _, _ = strings.Cut(s, ">")
	return s
}
