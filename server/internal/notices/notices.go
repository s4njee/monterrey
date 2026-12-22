// Package notices tells a webhook or an ntfy topic when books arrive (backlog B10.14).
package notices

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"
)

// Book is one that arrived.
type Book struct {
	ID      string `json:"id"`
	Title   string `json:"title"`
	Series  string `json:"series,omitempty"`
	Library string `json:"library"`
}

// Target is where notices go; an empty address isn't used.
type Target struct{ Webhook, Ntfy string }

// Sender gathers books that arrive close together into one notice.
type Sender struct {
	// Target says where to send when a notice is ready.
	Target func(context.Context) (Target, error)
	// Failed is told what couldn't be sent.
	Failed func(error)
	Client *http.Client
	Wait   time.Duration

	mu      sync.Mutex
	books   []Book
	waiting bool
}

// Add queues books for the next notice.
func (s *Sender) Add(ctx context.Context, books []Book) {
	if len(books) == 0 {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.books = append(s.books, books...)
	if s.waiting {
		return
	}
	s.waiting = true
	go func() {
		select {
		case <-ctx.Done():
			return
		case <-time.After(s.Wait):
		}
		s.mu.Lock()
		books := s.books
		s.books, s.waiting = nil, false
		s.mu.Unlock()
		target, err := s.Target(ctx)
		if err == nil {
			err = s.Send(ctx, target, books)
		}
		if err != nil {
			s.Failed(err)
		}
	}()
}

// Text says what arrived in a title and a few lines.
func Text(books []Book) (title, body string) {
	title = "1 new book"
	if len(books) != 1 {
		title = fmt.Sprintf("%d new books", len(books))
	}
	if !slices.ContainsFunc(books, func(b Book) bool { return b.Library != books[0].Library }) && len(books) > 0 {
		title += " in " + books[0].Library
	}
	var lines []string
	for _, b := range books[:min(len(books), 10)] {
		lines = append(lines, b.Title)
	}
	if more := len(books) - 10; more > 0 {
		lines = append(lines, fmt.Sprintf("and %d more", more))
	}
	return title, strings.Join(lines, "\n")
}

// Send sends a notice to both addresses now.
func (s *Sender) Send(ctx context.Context, t Target, books []Book) error {
	title, body := Text(books)
	var errs []error
	if t.Webhook != "" {
		payload, err := json.Marshal(map[string]any{"event": "books.added", "title": title, "text": body, "count": len(books), "books": books[:min(len(books), 100)]})
		if err != nil {
			return err
		}
		errs = append(errs, s.post(ctx, "the webhook", t.Webhook, "application/json", payload))
	}
	if t.Ntfy != "" {
		// ntfy's JSON form takes titles in any script; a header doesn't.
		u, err := url.Parse(t.Ntfy)
		if err != nil {
			return errors.New("the ntfy address isn't valid")
		}
		topic := strings.Trim(u.Path, "/")
		prefix := ""
		if i := strings.LastIndex(topic, "/"); i >= 0 {
			prefix, topic = topic[:i], topic[i+1:]
		}
		u.Path = "/" + prefix
		payload, _ := json.Marshal(map[string]any{"topic": topic, "title": title, "message": body, "tags": []string{"books"}})
		errs = append(errs, s.post(ctx, "ntfy", u.String(), "application/json", payload))
	}
	return errors.Join(errs...)
}

func (s *Sender) post(ctx context.Context, name, address, kind string, body []byte) error {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	r, err := http.NewRequestWithContext(ctx, http.MethodPost, address, bytes.NewReader(body))
	if err != nil {
		return fmt.Errorf("%s has an address that isn't valid", name)
	}
	r.Header.Set("Content-Type", kind)
	r.Header.Set("User-Agent", "Cafe (self-hosted reader)")
	client := s.Client
	if client == nil {
		client = http.DefaultClient
	}
	res, err := client.Do(r)
	if err != nil {
		var u *url.Error // its text has the address, which can hold a secret
		if errors.As(err, &u) {
			err = u.Err
		}
		return fmt.Errorf("%s couldn't be reached: %w", name, err)
	}
	defer res.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(res.Body, 1<<20))
	if res.StatusCode/100 != 2 {
		return fmt.Errorf("%s answered %d", name, res.StatusCode)
	}
	return nil
}

// ValidAddress reports whether a notice can go to an address: a full http or https URL,
// with a topic for ntfy.
func ValidAddress(address string, ntfy bool) bool {
	u, err := url.Parse(address)
	return err == nil && len(address) <= 2000 && (u.Scheme == "http" || u.Scheme == "https") && u.Host != "" &&
		(!ntfy || strings.Trim(u.Path, "/") != "")
}
