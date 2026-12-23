package auth

import (
	"regexp"
	"testing"
	"time"
)

// The codes RFC 6238 gives for SHA-1 (appendix B), cut to six digits.
func TestTOTP(t *testing.T) {
	secret := base32Secret.EncodeToString([]byte("12345678901234567890"))
	for at, code := range map[int64]string{59: "287082", 1111111109: "081804", 1111111111: "050471", 1234567890: "005924", 2000000000: "279037", 20000000000: "353130"} {
		for _, off := range []int64{-30, 0, 30} {
			if step, ok := CheckTOTP(secret, code, time.Unix(at+off, 0)); !ok || step != at/30 {
				t.Errorf("at %d%+d: %d, %v", at, off, step, ok)
			}
		}
		if _, ok := CheckTOTP(secret, code, time.Unix(at+90, 0)); ok {
			t.Errorf("the code for %d works 90 seconds later", at)
		}
	}
	if _, ok := CheckTOTP("", "", time.Now()); ok {
		t.Error("nothing is a code")
	}
	if s := NewTOTPSecret(); !ValidTOTPSecret(s) || ValidTOTPSecret(s[:16]) || s == NewTOTPSecret() {
		t.Errorf("secret %q", s)
	}
	if got, want := TOTPURI("Cafe", "ada", "ABC"), "otpauth://totp/Cafe:ada?issuer=Cafe&secret=ABC"; got != want {
		t.Errorf("got %s, want %s", got, want)
	}
}

func TestRecoveryCodes(t *testing.T) {
	seen := map[string]bool{}
	for _, c := range NewRecoveryCodes() {
		if !regexp.MustCompile(`^[a-z2-9]{5}-[a-z2-9]{5}-[a-z2-9]{5}$`).MatchString(c) || seen[c] {
			t.Errorf("code %q", c)
		}
		seen[c] = true
	}
	if len(seen) != 10 {
		t.Errorf("%d codes", len(seen))
	}
	if got := CleanCode(" K7MQD x2hvn-9TCWA\n"); got != "k7mqdx2hvn9tcwa" {
		t.Errorf("got %q", got)
	}
}
