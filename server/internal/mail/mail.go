// Package mail sends a file through the admin's own mail server (backlog B12.3).
package mail

import (
	"context"
	"crypto/rand"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"mime"
	"mime/multipart"
	"net"
	netmail "net/mail"
	"net/smtp"
	"net/textproto"
	"slices"
	"strconv"
	"strings"
	"time"
)

// How the connection is encrypted.
const (
	TLS      = "tls"      // from the start, usually port 465
	StartTLS = "starttls" // after a greeting, usually port 587
	None     = "none"     // a relay on the same machine or network, without a password
)

// Server is where mail is handed over, and as whom.
type Server struct {
	Host     string
	Port     int
	Security string
	Username string // "" sends without signing in
	Password string
	From     string // the address books come from

	config *tls.Config // tests trust their own certificate
}

// Validate explains what's missing in words an admin can act on.
func (s Server) Validate() error {
	switch {
	case s.Host == "" || strings.ContainsAny(s.Host, "/: \t\r\n"):
		return errors.New("give the mail server's name, such as smtp.example.com")
	case s.Port < 1 || s.Port > 65535:
		return errors.New("give the mail server's port: usually 465 or 587")
	case !slices.Contains([]string{TLS, StartTLS, None}, s.Security):
		return errors.New("security must be tls, starttls or none")
	case s.Security == None && s.Username != "":
		return errors.New("a password isn't sent without encryption: choose TLS or STARTTLS")
	case !ValidAddress(s.From):
		return errors.New("give the address books are sent from, such as cafe@example.com")
	}
	return nil
}

// ValidAddress reports whether a is one plain address, with no name around it.
func ValidAddress(a string) bool {
	parsed, err := netmail.ParseAddress(a)
	return err == nil && parsed.Address == a && len(a) <= 254 && !strings.ContainsAny(a, " \t\"<>\r\n")
}

// ErrTooLarge is a file the mail server says it won't take.
var ErrTooLarge = errors.New("the mail server doesn't take messages this large")

// File is a message with one file attached.
type File struct {
	To, Subject, Text string
	Name, Type        string
	Size              int64
	Body              io.Reader
}

// Check signs in and names the sender, without sending anything.
func (s Server) Check(ctx context.Context) error {
	return s.with(ctx, func(c *smtp.Client) error {
		if err := c.Mail(s.From); err != nil {
			return err
		}
		return c.Reset()
	})
}

// Send hands the file over. Without an error the mail server has taken it, which doesn't
// say that it arrived.
func (s Server) Send(ctx context.Context, f File) error {
	return s.with(ctx, func(c *smtp.Client) error {
		// In base64 with its line ends, and room for the headers.
		if ok, limit := c.Extension("SIZE"); ok {
			if n, err := strconv.ParseInt(limit, 10, 64); err == nil && n > 0 && f.Size/57*78+4096 > n {
				return ErrTooLarge
			}
		}
		if err := c.Mail(s.From); err != nil {
			return err
		}
		if err := c.Rcpt(f.To); err != nil {
			return err
		}
		w, err := c.Data()
		if err != nil {
			return err
		}
		if err := s.write(w, f); err != nil {
			return err // the connection closes before the message ends, so it isn't sent
		}
		return w.Close()
	})
}

func (s Server) with(ctx context.Context, use func(*smtp.Client) error) error {
	config := s.config.Clone()
	if config == nil {
		config = &tls.Config{MinVersion: tls.VersionTLS12}
	}
	config.ServerName = s.Host
	dialer := &net.Dialer{Timeout: 15 * time.Second}
	conn, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(s.Host, strconv.Itoa(s.Port)))
	if err != nil {
		return err
	}
	defer func() { _ = conn.Close() }()
	if until, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(until)
	}
	defer context.AfterFunc(ctx, func() { _ = conn.Close() })()
	if s.Security == TLS {
		secure := tls.Client(conn, config)
		if err := secure.HandshakeContext(ctx); err != nil {
			return err
		}
		conn = secure
	}
	c, err := smtp.NewClient(conn, s.Host)
	if err != nil {
		return err
	}
	if err := c.Hello(s.From[strings.LastIndexByte(s.From, '@')+1:]); err != nil {
		return err
	}
	if s.Security == StartTLS {
		if err := c.StartTLS(config); err != nil {
			return err
		}
	}
	if s.Username != "" {
		if err := c.Auth(s.auth(c)); err != nil {
			return err
		}
	}
	if err := use(c); err != nil {
		return err
	}
	_ = c.Quit() // it's done, however the server says goodbye
	return nil
}

func (s Server) auth(c *smtp.Client) smtp.Auth {
	_, offered := c.Extension("AUTH")
	ways := strings.Fields(strings.ToUpper(offered))
	if !slices.Contains(ways, "PLAIN") && slices.Contains(ways, "LOGIN") {
		return &login{s.Username, s.Password}
	}
	return smtp.PlainAuth("", s.Username, s.Password, s.Host)
}

// login is the older way that some servers, Microsoft's among them, offer alone.
type login struct{ username, password string }

func (l *login) Start(server *smtp.ServerInfo) (string, []byte, error) {
	if !server.TLS {
		return "", nil, errors.New("a password isn't sent without encryption")
	}
	return "LOGIN", nil, nil
}

func (l *login) Next(asked []byte, more bool) ([]byte, error) {
	if !more {
		return nil, nil
	}
	if strings.HasPrefix(strings.ToLower(string(asked)), "user") {
		return []byte(l.username), nil
	}
	return []byte(l.password), nil
}

func (s Server) write(w io.Writer, f File) error {
	id := make([]byte, 16)
	if _, err := rand.Read(id); err != nil {
		return err
	}
	parts := multipart.NewWriter(w)
	head := [][2]string{
		{"From", (&netmail.Address{Name: "Cafe", Address: s.From}).String()},
		{"To", "<" + f.To + ">"},
		{"Subject", mime.QEncoding.Encode("utf-8", f.Subject)},
		{"Date", time.Now().Format(time.RFC1123Z)},
		{"Message-ID", "<" + hex.EncodeToString(id) + s.From[strings.LastIndexByte(s.From, '@'):] + ">"},
		{"MIME-Version", "1.0"},
		{"Content-Type", `multipart/mixed; boundary="` + parts.Boundary() + `"`},
	}
	for _, h := range head {
		if _, err := fmt.Fprintf(w, "%s: %s\r\n", h[0], h[1]); err != nil {
			return err
		}
	}
	if _, err := io.WriteString(w, "\r\n"); err != nil {
		return err
	}
	text, err := parts.CreatePart(textproto.MIMEHeader{"Content-Type": {"text/plain; charset=utf-8"}, "Content-Transfer-Encoding": {"base64"}})
	if err != nil {
		return err
	}
	if err := encode(text, strings.NewReader(f.Text)); err != nil {
		return err
	}
	file, err := parts.CreatePart(textproto.MIMEHeader{
		"Content-Type":              {f.Type},
		"Content-Transfer-Encoding": {"base64"},
		"Content-Disposition":       {mime.FormatMediaType("attachment", map[string]string{"filename": f.Name})},
	})
	if err != nil {
		return err
	}
	if err := encode(file, f.Body); err != nil {
		return err
	}
	return parts.Close()
}

// encode writes r as base64 in lines of 76 characters.
func encode(w io.Writer, r io.Reader) error {
	raw, line := make([]byte, 57*512), make([]byte, 0, 78*512)
	for {
		n, err := io.ReadFull(r, raw)
		line = line[:0]
		for part := raw[:n]; len(part) > 0; {
			k := min(57, len(part))
			line = append(base64.StdEncoding.AppendEncode(line, part[:k]), '\r', '\n')
			part = part[k:]
		}
		if _, err := w.Write(line); err != nil {
			return err
		}
		if err == io.EOF || err == io.ErrUnexpectedEOF {
			return nil
		}
		if err != nil {
			return err
		}
	}
}
