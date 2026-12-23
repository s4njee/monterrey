// Package logbuf keeps the server's last log lines in memory, with secrets removed, for
// Admin to show and download (backlog B14.1).
package logbuf

import (
	"bytes"
	"regexp"
	"slices"
	"strings"
	"sync"
)

// Lines is how many lines are kept.
const Lines = 1000

// maxLine cuts a line, so a thousand long ones can't fill a small machine's memory.
const maxLine = 4 << 10

// Buffer is an io.Writer for a slog JSON handler, which writes one line at a time.
type Buffer struct {
	mu      sync.Mutex
	lines   []string // a ring once it's full
	next    int
	secrets []string
}

// New returns a buffer that also removes the secrets given, wherever they appear.
func New(secrets ...string) *Buffer {
	b := &Buffer{}
	for _, s := range secrets {
		if s != "" {
			b.secrets = append(b.secrets, s)
			// As it reads inside a JSON string.
			if q := strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(s); q != s {
				b.secrets = append(b.secrets, q)
			}
		}
	}
	// The longest first, so one that holds another goes whole.
	slices.SortFunc(b.secrets, func(x, y string) int { return len(y) - len(x) })
	return b
}

func (b *Buffer) Write(p []byte) (int, error) {
	line := string(bytes.TrimRight(p, "\n"))
	for _, s := range b.secrets {
		line = strings.ReplaceAll(line, s, removed)
	}
	line = Redact(line)
	if len(line) > maxLine {
		line = strings.ToValidUTF8(line[:maxLine], "") + "…"
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(b.lines) < Lines {
		b.lines = append(b.lines, line)
	} else {
		b.lines[b.next] = line
		b.next = (b.next + 1) % Lines
	}
	return len(p), nil
}

// Tail returns the lines kept, oldest first.
func (b *Buffer) Tail() []string {
	if b == nil {
		return []string{}
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	return append(slices.Clone(b.lines[b.next:]), b.lines[:b.next]...)
}

const removed = "[removed]"

var (
	// A web address keeps only its host: a webhook's path, an ntfy topic, a key in a query
	// and a name and password before the host are all secrets.
	webAddress = regexp.MustCompile(`(?i)\b(https?://)(?:[^\s"\\/?#@]*@)?([^\s"\\/?#]*)([/?#][^\s"\\]*)?`)
	// A field or parameter named for a secret, in JSON (also inside a string) or as key=value.
	named = regexp.MustCompile(`(?i)((?:pass(?:word|wd|phrase)?|secret|token|api[-_]?key|apikey|cookie|session|invite|credential)s?(?:\\?"\s*:\s*\\?"|=))[^\s"\\&,;]+`)
	// The same in JSON, whose values can have spaces.
	quoted = regexp.MustCompile(`(?i)("[a-z_-]*(?:password|passphrase|secret|token|api[-_]?key|apikey|cookie|invite|credential)s?"\s*:\s*")(?:[^"\\]|\\.)*"`)
	// An Authorization header's value.
	bearer = regexp.MustCompile(`(?i)\b(bearer|basic)\s+[A-Za-z0-9+/_=.~-]{8,}`)
	// Digests and the server's own tokens are long runs of letters and digits.
	long = regexp.MustCompile(`\b[A-Za-z0-9_-]{40,}\b`)
)

// Redact removes what looks like a secret from a log line.
func Redact(line string) string {
	line = webAddress.ReplaceAllStringFunc(line, func(m string) string {
		p := webAddress.FindStringSubmatch(m)
		if len(p[3]) > 1 {
			return p[1] + p[2] + "/" + removed
		}
		return p[1] + p[2] + p[3]
	})
	line = bearer.ReplaceAllString(line, "$1 "+removed)
	line = quoted.ReplaceAllString(line, `${1}`+removed+`"`)
	line = named.ReplaceAllString(line, "${1}"+removed)
	return long.ReplaceAllStringFunc(line, func(m string) string {
		// A long file name isn't a secret: its words are joined by dashes or underscores.
		digits := 0
		for _, c := range m {
			if c >= '0' && c <= '9' {
				digits++
			}
		}
		if digits == 0 || strings.Count(m, "-")+strings.Count(m, "_") > len(m)/8 {
			return m
		}
		return removed
	})
}
