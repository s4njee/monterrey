package logbuf

import (
	"encoding/json"
	"fmt"
	"log/slog"
	"strings"
	"testing"
)

func TestKeepsTheLastLines(t *testing.T) {
	b := New()
	for i := range Lines + 5 {
		fmt.Fprintf(b, "line %d\n", i)
	}
	got := b.Tail()
	if len(got) != Lines || got[0] != "line 5" || got[Lines-1] != fmt.Sprintf("line %d", Lines+4) {
		t.Errorf("%d lines, from %q to %q", len(got), got[0], got[len(got)-1])
	}
	_, _ = b.Write([]byte(strings.Repeat("é", maxLine) + "\n"))
	if last := b.Tail()[Lines-1]; len(last) > maxLine+4 {
		t.Errorf("a long line is %d bytes", len(last))
	}
	if (*Buffer)(nil).Tail() == nil {
		t.Error("no buffer has no lines, not null")
	}
}

func TestRemovesSecrets(t *testing.T) {
	b := New(`my "admin" pass`, "metrics-token-1234")
	log := slog.New(slog.NewJSONHandler(b, nil))
	const token = "q3JrYtq0Zk1bW0a7n2Lx9VdP5sTfGhKmUeRiOoAc4Ey"
	log.Warn("notice not sent",
		"err", fmt.Errorf(`Post "https://ada:hunter2@ntfy.sh/my-private-topic?auth=abc": refused`),
		"password", "two words", "apiKey", "k-123", "plain", "token="+token+"&x=1",
		"header", "Authorization: Bearer "+token, "bare", token,
		"admin", `my "admin" pass`, "metrics", "metrics-token-1234", "hash", strings.Repeat("ab12", 16))
	line := b.Tail()[0]
	for _, secret := range []string{"hunter2", "my-private-topic", "abc\"", "two words", "k-123", token, "admin\\\" pass", "metrics-token-1234", "ab12"} {
		if strings.Contains(line, secret) {
			t.Errorf("%q is still in %s", secret, line)
		}
	}
	if !strings.Contains(line, "https://ntfy.sh/") || !json.Valid([]byte(line)) {
		t.Errorf("the line lost more than its secrets: %s", line)
	}

	// What helps an admin stays.
	log.Info("request", "path", "/api/books/4fd3c1a09b7e/cover", "library", "Token Books",
		"file", "The_Long_Title_Of_A_Book_That_Was_Printed_In_1987_And_Again_In_1999.epub", "addr", "http://192.168.1.4:8080")
	if line := b.Tail()[1]; strings.Contains(line, removed) {
		t.Errorf("removed too much: %s", line)
	}
}
