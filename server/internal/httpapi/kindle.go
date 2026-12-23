package httpapi

import (
	"context"
	"errors"
	"net/http"
	"net/textproto"
	"os"
	"strconv"
	"strings"
	"time"

	"monterrey/server/internal/mail"
)

// Books by email to a Kindle, through the admin's own mail server (backlog B12.3). Amazon
// takes them from addresses their owner approved, and turns them into Kindle books.

// maxKindle is the largest file Amazon takes by email.
const maxKindle = 50 << 20

// mailTime is how long the mail server gets to take a book.
const mailTime = 10 * time.Minute

// mailWait is how long a request waits to say how it went.
const mailWait = 20 * time.Second

func (a *api) mailServer(ctx context.Context) (s mail.Server, err error) {
	for key, to := range map[string]*string{
		"host": &s.Host, "security": &s.Security, "username": &s.Username, "password": &s.Password, "from": &s.From,
	} {
		if *to, err = a.Store.Setting(ctx, "mail."+key); err != nil {
			return s, err
		}
	}
	port, err := a.Store.Setting(ctx, "mail.port")
	s.Port, _ = strconv.Atoi(port)
	return s, err
}

type mailSettings struct {
	Host     string `json:"host"` // "" when mail is off
	Port     int    `json:"port"`
	Security string `json:"security"`
	Username string `json:"username"`
	From     string `json:"from"`
	// Password is only ever sent to the server; HasPassword says whether one is kept.
	Password    *string `json:"password,omitempty"`
	HasPassword bool    `json:"hasPassword"`
}

func (a *api) adminMail(w http.ResponseWriter, r *http.Request) {
	s, err := a.mailServer(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, mailSettings{
		Host: s.Host, Port: s.Port, Security: s.Security, Username: s.Username, From: s.From, HasPassword: s.Password != "",
	})
}

// adminSetMail keeps the mail server once it has let Cafe in. An empty host turns mail off.
func (a *api) adminSetMail(w http.ResponseWriter, r *http.Request) {
	var req mailSettings
	if !readJSON(w, r, &req) {
		return
	}
	set := map[string]string{"mail.host": "", "mail.port": "", "mail.security": "", "mail.username": "", "mail.password": "", "mail.from": ""}
	if host := strings.TrimSpace(req.Host); host != "" {
		s, err := a.mailServer(r.Context())
		if err != nil {
			a.internal(w, r, err)
			return
		}
		// The password kept isn't sent to another server, or as someone else.
		same := s.Host == host && s.Username == strings.TrimSpace(req.Username)
		s.Host, s.Port, s.Security = host, req.Port, req.Security
		s.Username, s.From = strings.TrimSpace(req.Username), strings.TrimSpace(req.From)
		if req.Password != nil {
			s.Password = *req.Password
		} else if !same {
			s.Password = ""
		}
		if s.Username == "" {
			s.Password = ""
		} else if s.Password == "" {
			writeError(w, http.StatusBadRequest, "give the password for "+s.Username)
			return
		}
		if err := s.Validate(); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		if err := s.Check(ctx); err != nil {
			a.log.WarnContext(r.Context(), "the mail server refused Cafe", "host", s.Host, "err", err)
			writeError(w, http.StatusBadGateway, "Not saved: "+mailError(err))
			return
		}
		set = map[string]string{
			"mail.host": s.Host, "mail.port": strconv.Itoa(s.Port), "mail.security": s.Security,
			"mail.username": s.Username, "mail.password": s.Password, "mail.from": s.From,
		}
	}
	if err := a.Store.SetSettings(r.Context(), set); err != nil {
		a.internal(w, r, err)
		return
	}
	a.adminMail(w, r)
}

// mailError is what went wrong, for people: the mail server's own words when it had any.
func mailError(err error) string {
	var said *textproto.Error
	switch {
	case errors.Is(err, mail.ErrTooLarge):
		return "this book is larger than the mail server takes."
	case errors.As(err, &said):
		return "the mail server answered “" + strconv.Itoa(said.Code) + " " + strings.TrimSpace(said.Msg) + "”."
	case errors.Is(err, context.DeadlineExceeded) || errors.Is(err, os.ErrDeadlineExceeded):
		return "the mail server took too long to answer."
	}
	return "the mail server could not be used: " + err.Error()
}

type kindleStatus struct {
	// From is the address books come from, to approve at Amazon; "" when mail is off, or
	// this account may not download.
	From    string `json:"from"`
	Address string `json:"address"`
}

func (a *api) myKindle(w http.ResponseWriter, r *http.Request) {
	s, err := a.mailServer(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	address, err := a.Store.Kindle(r.Context(), currentUser(r).ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if !currentUser(r).CanDownload {
		s.From = ""
	}
	writeJSON(w, http.StatusOK, kindleStatus{From: s.From, Address: address})
}

// setMyKindle takes only Kindle addresses, so a reader can't use the admin's mail server to
// write to anyone else.
func (a *api) setMyKindle(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Address string `json:"address"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	address := strings.ToLower(strings.TrimSpace(req.Address))
	if address != "" && (!mail.ValidAddress(address) || !strings.HasSuffix(address, "@kindle.com")) {
		writeError(w, http.StatusBadRequest, "give your Kindle's address, which ends in @kindle.com")
		return
	}
	if err := a.Store.SetKindle(r.Context(), currentUser(r).ID, address); err != nil {
		a.internal(w, r, err)
		return
	}
	a.myKindle(w, r)
}

func (a *api) sendToKindle(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok || !a.mayDownload(w, r) {
		return
	}
	types := map[string]string{"epub": "application/epub+zip", "pdf": "application/pdf"}
	kind, ok := types[b.Format]
	if !ok {
		writeError(w, http.StatusBadRequest, "Kindles take EPUB and PDF books, not comics")
		return
	}
	s, err := a.mailServer(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if s.Host == "" {
		writeError(w, http.StatusConflict, "sending isn't set up on this server: an admin adds a mail server under Admin")
		return
	}
	to, err := a.Store.Kindle(r.Context(), currentUser(r).ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if to == "" {
		writeError(w, http.StatusConflict, "give your Kindle's address first")
		return
	}
	full, _, err := a.bookPath(r, b)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	f, err := os.Open(full)
	if err != nil {
		writeError(w, http.StatusNotFound, "the book's file is missing")
		return
	}
	st, err := f.Stat()
	if err != nil {
		_ = f.Close()
		a.internal(w, r, err)
		return
	}
	if st.Size() > maxKindle {
		_ = f.Close()
		writeError(w, http.StatusRequestEntityTooLarge, "Amazon takes books of up to 50 MB by email, and this one is larger")
		return
	}
	// A few at once: each holds a connection to the mail server.
	select {
	case a.mails <- struct{}{}:
	default:
		_ = f.Close()
		writeError(w, http.StatusTooManyRequests, "other books are being sent: try again in a minute")
		return
	}
	// A large book over a slow line takes longer than a request may, so it's sent apart from it.
	sent := make(chan error, 1)
	go func() {
		defer func() { <-a.mails }()
		defer func() { _ = f.Close() }()
		ctx, cancel := context.WithTimeout(a.Background, mailTime)
		defer cancel()
		err := s.Send(ctx, mail.File{
			To: to, Subject: b.Title, Text: "Sent from Cafe.\r\n", Name: fileName(b.Book), Type: kind, Size: st.Size(), Body: f,
		})
		if err != nil {
			a.log.Warn("a book wasn't sent to a Kindle", "book", b.ID, "err", err)
		}
		sent <- err
	}()
	select {
	case err := <-sent:
		if err != nil {
			writeError(w, http.StatusBadGateway, "Not sent: "+mailError(err))
			return
		}
		w.WriteHeader(http.StatusNoContent)
	case <-time.After(mailWait):
		writeJSON(w, http.StatusAccepted, map[string]bool{"sending": true})
	}
}
