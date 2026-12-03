package httpapi

import (
	"net"
	"net/http"
	"net/netip"
	"strings"
)

// clientIP is the address the sign-in limits count against: the connection's peer, or,
// when that peer is a trusted reverse proxy (Options.TrustedProxies), the client the proxy
// reports in X-Forwarded-For. Without it, everyone behind one proxy shares one limit.
func (a *api) clientIP(r *http.Request) string {
	return clientAddr(r.RemoteAddr, r.Header.Values("X-Forwarded-For"), a.TrustedProxies)
}

// clientAddr walks X-Forwarded-For from the right. Each proxy appends the address it was
// connected from, so entries are believed only while the hop that wrote them is trusted.
// The first untrusted address is the client; anything left of it could be made up.
func clientAddr(remote string, forwarded []string, trusted []netip.Prefix) string {
	host := remote
	if h, _, err := net.SplitHostPort(remote); err == nil {
		host = h
	}
	peer, err := netip.ParseAddr(host)
	if err != nil || !isTrusted(peer, trusted) {
		return host
	}
	var hops []string
	for _, header := range forwarded {
		for _, hop := range strings.Split(header, ",") {
			hops = append(hops, strings.TrimSpace(hop))
		}
	}
	for i := len(hops) - 1; i >= 0; i-- {
		addr, ok := parseHop(hops[i])
		if !ok {
			// Not written by a proxy we know; don't guess past it.
			return host
		}
		if !isTrusted(addr, trusted) {
			return addr.String()
		}
	}
	// Only proxies on the way (or no header): count against the nearest one.
	return host
}

func parseHop(s string) (netip.Addr, bool) {
	if addr, err := netip.ParseAddr(s); err == nil {
		return addr.Unmap().WithZone(""), true
	}
	if ap, err := netip.ParseAddrPort(s); err == nil {
		return ap.Addr().Unmap().WithZone(""), true
	}
	return netip.Addr{}, false
}

func isTrusted(addr netip.Addr, trusted []netip.Prefix) bool {
	addr = addr.Unmap().WithZone("")
	for _, p := range trusted {
		if p.Contains(addr) {
			return true
		}
	}
	return false
}
