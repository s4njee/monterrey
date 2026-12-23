// Package auth handles password hashing, token secrets and login rate limiting (plan E1.3).
package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"golang.org/x/crypto/argon2"
)

// argon2id parameters (RFC 9106 §4, second recommendation scaled for a home server).
const (
	argonTime    = 2
	argonMemory  = 64 * 1024 // KiB
	argonThreads = 2
	argonKeyLen  = 32
	saltLen      = 16
)

// MinPasswordLen is the minimum accepted password length (in characters).
const MinPasswordLen = 10

var usernameRE = regexp.MustCompile(`^[A-Za-z0-9._-]{2,32}$`)

// ValidateCredentials checks username and password rules.
func ValidateCredentials(username, password string) error {
	if err := ValidateUsername(username); err != nil {
		return err
	}
	if utf8.RuneCountInString(password) < MinPasswordLen {
		return fmt.Errorf("password must be at least %d characters", MinPasswordLen)
	}
	if len(password) > 1024 {
		return errors.New("password is too long")
	}
	return nil
}

// ValidateUsername checks the username rules on their own.
func ValidateUsername(username string) error {
	if !usernameRE.MatchString(username) {
		return errors.New("username must be 2–32 characters: letters, digits, '.', '_' or '-'")
	}
	return nil
}

// HashPassword returns a PHC-formatted argon2id hash.
func HashPassword(password string) (string, error) {
	salt := make([]byte, saltLen)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}
	key := argon2.IDKey([]byte(password), salt, argonTime, argonMemory, argonThreads, argonKeyLen)
	b64 := base64.RawStdEncoding
	return fmt.Sprintf("$argon2id$v=%d$m=%d,t=%d,p=%d$%s$%s", argon2.Version, argonMemory, argonTime, argonThreads,
		b64.EncodeToString(salt), b64.EncodeToString(key)), nil
}

// VerifyPassword checks a password against a PHC argon2id hash in constant time.
func VerifyPassword(password, encoded string) bool {
	parts := strings.Split(encoded, "$")
	if len(parts) != 6 || parts[1] != "argon2id" {
		return false
	}
	var version int
	var m uint32
	var t uint32
	var p uint8
	if _, err := fmt.Sscanf(parts[2], "v=%d", &version); err != nil || version != argon2.Version {
		return false
	}
	if _, err := fmt.Sscanf(parts[3], "m=%d,t=%d,p=%d", &m, &t, &p); err != nil {
		return false
	}
	b64 := base64.RawStdEncoding
	salt, err1 := b64.DecodeString(parts[4])
	want, err2 := b64.DecodeString(parts[5])
	if err1 != nil || err2 != nil || len(want) == 0 {
		return false
	}
	got := argon2.IDKey([]byte(password), salt, t, m, p, uint32(len(want)))
	return subtle.ConstantTimeCompare(got, want) == 1
}

// dummyHash is verified against when a username doesn't exist, so response
// timing doesn't reveal which usernames are valid.
var dummyHash, _ = HashPassword("monterrey-timing-equaliser")

// VerifyAgainstNothing burns the same time as a real verification.
func VerifyAgainstNothing(password string) { VerifyPassword(password, dummyHash) }

// NewSecret returns a random token secret (43 chars, 256 bits).
func NewSecret() (string, error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

// HashSecret is what's stored for a token: SHA-256 is enough for 256-bit random secrets.
func HashSecret(secret string) string {
	sum := sha256.Sum256([]byte(secret))
	return hex.EncodeToString(sum[:])
}

// Limiter allows a fixed number of failures per key within a window.
type Limiter struct {
	Max    int
	Window time.Duration
	now    func() time.Time

	mu       sync.Mutex
	failures map[string][]time.Time
	swept    time.Time
}

func NewLimiter(max int, window time.Duration) *Limiter {
	return &Limiter{Max: max, Window: window, now: time.Now, failures: map[string][]time.Time{}}
}

// Allowed reports whether another attempt is allowed, and if not, when to retry.
func (l *Limiter) Allowed(key string) (bool, time.Duration) {
	l.mu.Lock()
	defer l.mu.Unlock()
	recent := l.prune(key)
	if len(recent) < l.Max {
		return true, 0
	}
	return false, l.Window - l.now().Sub(recent[0])
}

// Fail records a failed attempt.
func (l *Limiter) Fail(key string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.record(key, l.prune(key))
}

// Take counts an attempt before its outcome is known, so attempts made at the same time
// can't all pass. One that succeeds is given back with Return or Reset.
func (l *Limiter) Take(key string) (bool, time.Duration) {
	l.mu.Lock()
	defer l.mu.Unlock()
	recent := l.prune(key)
	if len(recent) >= l.Max {
		return false, l.Window - l.now().Sub(recent[0])
	}
	l.record(key, recent)
	return true, 0
}

// Return takes back the last attempt counted.
func (l *Limiter) Return(key string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if ts := l.prune(key); len(ts) > 1 {
		l.failures[key] = ts[:len(ts)-1]
	} else {
		delete(l.failures, key)
	}
}

// record adds an attempt. Keys nobody comes back to are dropped once a window.
func (l *Limiter) record(key string, recent []time.Time) {
	now := l.now()
	l.failures[key] = append(recent, now)
	if now.Sub(l.swept) >= l.Window {
		l.swept = now
		for k := range l.failures {
			l.prune(k)
		}
	}
}

// Reset clears a key after a successful attempt.
func (l *Limiter) Reset(key string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.failures, key)
}

func (l *Limiter) prune(key string) []time.Time {
	cutoff := l.now().Add(-l.Window)
	ts := l.failures[key]
	i := 0
	for i < len(ts) && !ts[i].After(cutoff) {
		i++
	}
	ts = ts[i:]
	if len(ts) == 0 {
		delete(l.failures, key)
		return nil
	}
	l.failures[key] = ts
	return ts
}
