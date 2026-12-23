package auth

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"crypto/subtle"
	"encoding/base32"
	"encoding/binary"
	"fmt"
	"net/url"
	"strings"
	"time"
)

// Codes from an authenticator app (backlog B14.3): RFC 6238 with what every app assumes,
// SHA-1, six digits and 30 seconds.

const totpPeriod = 30

var base32Secret = base32.StdEncoding.WithPadding(base32.NoPadding)

// NewTOTPSecret returns a random secret, as people type it into an app.
func NewTOTPSecret() string {
	b := make([]byte, 20)
	_, _ = rand.Read(b)
	return base32Secret.EncodeToString(b)
}

// ValidTOTPSecret reports whether a secret is like those NewTOTPSecret makes.
func ValidTOTPSecret(secret string) bool {
	key, err := base32Secret.DecodeString(secret)
	return err == nil && len(key) == 20
}

// TOTPURI is what the QR code for an authenticator app holds.
func TOTPURI(issuer, account, secret string) string {
	q := url.Values{"secret": {secret}, "issuer": {issuer}}
	return "otpauth://totp/" + url.PathEscape(issuer+":"+account) + "?" + q.Encode()
}

func totpCode(key []byte, step int64) string {
	mac := hmac.New(sha1.New, key)
	_ = binary.Write(mac, binary.BigEndian, step)
	sum := mac.Sum(nil)
	at := sum[len(sum)-1] & 15
	return fmt.Sprintf("%06d", (binary.BigEndian.Uint32(sum[at:])&0x7fffffff)%1_000_000)
}

// CheckTOTP finds which 30 seconds a code is for: now's, or one either side for a clock
// that is a little off.
func CheckTOTP(secret, code string, now time.Time) (step int64, ok bool) {
	key, err := base32Secret.DecodeString(secret)
	if err != nil {
		return 0, false
	}
	current := now.Unix() / totpPeriod
	for s := current - 1; s <= current+1; s++ {
		if subtle.ConstantTimeCompare([]byte(totpCode(key, s)), []byte(code)) == 1 {
			step, ok = s, true
		}
	}
	return step, ok
}

// recoveryLetters are easy to tell apart on paper.
const recoveryLetters = "abcdefghjkmnpqrstuvwxyz23456789-"

// NewRecoveryCodes returns ten codes such as "k7mqd-x2hvn-9tcwa".
func NewRecoveryCodes() []string {
	out := make([]string, 10)
	for i := range out {
		var b strings.Builder
		for n := 0; n < 15; {
			var r [1]byte
			_, _ = rand.Read(r[:])
			c := recoveryLetters[r[0]&31]
			if c == '-' {
				continue // 31 letters: throw the last again
			}
			if n > 0 && n%5 == 0 {
				b.WriteByte('-')
			}
			b.WriteByte(c)
			n++
		}
		out[i] = b.String()
	}
	return out
}

// CleanCode is a code as it's checked, however it was typed: "123 456" or "K7MQD X2HVN 9TCWA".
func CleanCode(code string) string {
	return strings.ToLower(strings.Map(func(r rune) rune {
		if r == '-' || r == ' ' || r == '\u00a0' {
			return -1
		}
		return r
	}, strings.TrimSpace(code)))
}
