package httpapi

import (
	"net/netip"
	"testing"
)

func TestClientAddr(t *testing.T) {
	proxies := []netip.Prefix{netip.MustParsePrefix("127.0.0.1/32"), netip.MustParsePrefix("10.0.0.0/8"), netip.MustParsePrefix("::1/128")}
	for _, c := range []struct {
		name, remote string
		forwarded    []string
		trusted      []netip.Prefix
		want         string
	}{
		{"direct", "203.0.113.7:5000", nil, proxies, "203.0.113.7"},
		{"header from an untrusted peer is ignored", "203.0.113.7:5000", []string{"198.51.100.1"}, proxies, "203.0.113.7"},
		{"nothing trusted", "127.0.0.1:5000", []string{"198.51.100.1"}, nil, "127.0.0.1"},
		{"behind the proxy", "127.0.0.1:5000", []string{"198.51.100.1"}, proxies, "198.51.100.1"},
		{"IPv6 proxy", "[::1]:5000", []string{"2001:db8::5"}, proxies, "2001:db8::5"},
		{"forged entries on the left", "127.0.0.1:5000", []string{"192.0.2.1, 198.51.100.1"}, proxies, "198.51.100.1"},
		{"chain of trusted proxies", "127.0.0.1:5000", []string{"198.51.100.1, 10.1.2.3"}, proxies, "198.51.100.1"},
		{"repeated headers", "127.0.0.1:5000", []string{"192.0.2.1", "198.51.100.1"}, proxies, "198.51.100.1"},
		{"mapped IPv4 and a port", "127.0.0.1:5000", []string{"[::ffff:198.51.100.1]:443"}, proxies, "198.51.100.1"},
		{"garbage", "127.0.0.1:5000", []string{"unknown"}, proxies, "127.0.0.1"},
		{"no header", "127.0.0.1:5000", nil, proxies, "127.0.0.1"},
		{"only proxies", "127.0.0.1:5000", []string{"10.0.0.2"}, proxies, "127.0.0.1"},
	} {
		if got := clientAddr(c.remote, c.forwarded, c.trusted); got != c.want {
			t.Errorf("%s: got %s, want %s", c.name, got, c.want)
		}
	}
}
