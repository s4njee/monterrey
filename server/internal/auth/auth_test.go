package auth

import (
	"testing"
	"time"
)

func TestPasswordRoundTrip(t *testing.T) {
	h, err := HashPassword("correct horse battery")
	if err != nil {
		t.Fatal(err)
	}
	if !VerifyPassword("correct horse battery", h) {
		t.Fatal("valid password rejected")
	}
	if VerifyPassword("correct horse batterY", h) || VerifyPassword("x", "not-a-hash") {
		t.Fatal("invalid password accepted")
	}
	h2, _ := HashPassword("correct horse battery")
	if h == h2 {
		t.Fatal("hashes should be salted")
	}
}

func TestValidateCredentials(t *testing.T) {
	if err := ValidateCredentials("ada", "longenough1"); err != nil {
		t.Fatal(err)
	}
	for _, c := range [][2]string{{"a", "longenough1"}, {"ada lovelace", "longenough1"}, {"ada", "short"}} {
		if ValidateCredentials(c[0], c[1]) == nil {
			t.Errorf("%q/%q should be rejected", c[0], c[1])
		}
	}
}

func TestSecrets(t *testing.T) {
	a, _ := NewSecret()
	b, _ := NewSecret()
	if a == b || len(a) < 40 || HashSecret(a) == HashSecret(b) || len(HashSecret(a)) != 64 {
		t.Fatal("bad secrets")
	}
}

func TestLimiter(t *testing.T) {
	now := time.Unix(0, 0)
	l := NewLimiter(5, time.Minute)
	l.now = func() time.Time { return now }
	for i := 0; i < 5; i++ {
		if ok, _ := l.Allowed("k"); !ok {
			t.Fatalf("attempt %d blocked", i)
		}
		l.Fail("k")
	}
	if ok, wait := l.Allowed("k"); ok || wait <= 0 {
		t.Fatal("6th attempt should be blocked")
	}
	if ok, _ := l.Allowed("other"); !ok {
		t.Fatal("other keys unaffected")
	}
	now = now.Add(61 * time.Second)
	if ok, _ := l.Allowed("k"); !ok {
		t.Fatal("should unblock after the window")
	}
}

func TestLimiterCountsBeforeTheOutcome(t *testing.T) {
	now := time.Unix(0, 0)
	l := NewLimiter(2, time.Minute)
	l.now = func() time.Time { return now }
	take := func(want bool) {
		t.Helper()
		if ok, _ := l.Take("k"); ok != want {
			t.Fatalf("Take = %v, want %v", ok, want)
		}
	}
	take(true)
	take(true)
	take(false)
	l.Return("k") // one succeeded
	take(true)
	take(false)
	// Keys nobody comes back to are forgotten.
	now = now.Add(2 * time.Minute)
	l.Fail("other")
	if len(l.failures) != 1 {
		t.Fatalf("%d keys kept, want 1", len(l.failures))
	}
}
