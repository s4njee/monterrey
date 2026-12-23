// Package discovery advertises the server on the local network over mDNS/DNS-SD
// (zeroconf), as service type _monterrey._tcp, so apps can list it without the user
// typing an address (plan S2.1.1).
//
// The SRV target is a host name of our own (monterrey-<hostname>.local) carrying only
// LAN addresses. Reusing <hostname>.local would compete with the host's own mDNS
// responder (Avahi, Bonjour), which may answer for that name with other addresses
// (Docker bridges) and could rename the host on conflict.
package discovery

import (
	"context"
	"fmt"
	"log/slog"
	"net"
	"os"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/libp2p/zeroconf/v2"
)

// Service is the DNS-SD service type.
const Service = "_monterrey._tcp"

// ttl (seconds) bounds how long apps keep showing a server that vanished without a
// goodbye (crash, power cut). The library default is 3200 s.
const ttl = 120

// Options describes what to advertise.
type Options struct {
	Name    string // instance name shown in apps, e.g. "Monterrey on attic"
	Port    int
	Version string
	URL     string // optional public URL (MONTERREY_PUBLIC_URL); apps prefer it over the LAN address
}

// TXT returns the TXT record: txtvers first, as RFC 6763 recommends.
func (o Options) TXT() []string {
	txt := []string{"txtvers=1", "version=" + o.Version, "path=/"}
	if o.URL != "" {
		txt = append(txt, "url="+o.URL)
	}
	return txt
}

// HostLabel is the mDNS host name the SRV record points to.
func HostLabel(hostname string) string {
	hostname, _, _ = strings.Cut(hostname, ".")
	var b strings.Builder
	for _, r := range strings.ToLower(hostname) {
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-' {
			b.WriteRune(r)
		}
	}
	if b.Len() == 0 {
		return "monterrey"
	}
	return "monterrey-" + b.String()
}

// virtual lists interface name prefixes that are never the LAN: container and VM
// bridges, veth pairs and overlay tunnels.
var virtual = []string{"docker", "br-", "veth", "virbr", "vnet", "cni", "flannel", "cali", "lxc", "lxd", "podman", "zt", "tailscale", "wg", "tun", "tap", "utun"}

// LAN reports whether an interface should carry the advertisement.
func LAN(iface net.Interface) bool {
	if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagMulticast == 0 || iface.Flags&net.FlagLoopback != 0 {
		return false
	}
	return !slices.ContainsFunc(virtual, func(p string) bool { return strings.HasPrefix(iface.Name, p) })
}

// Addresses returns the advertisable addresses of an interface: IPv4, plus global
// and unique-local IPv6 (link-local IPv6 needs a zone that URLs can't carry well).
func Addresses(addrs []net.Addr) []string {
	var out []string
	for _, a := range addrs {
		n, ok := a.(*net.IPNet)
		if !ok || n.IP.IsLoopback() || n.IP.IsLinkLocalUnicast() || n.IP.IsMulticast() {
			continue
		}
		out = append(out, n.IP.String())
	}
	return out
}

// lan finds the LAN interfaces and their addresses.
func lan() ([]net.Interface, []string, error) {
	all, err := net.Interfaces()
	if err != nil {
		return nil, nil, err
	}
	var ifaces []net.Interface
	var ips []string
	for _, iface := range all {
		if !LAN(iface) {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		if a := Addresses(addrs); len(a) > 0 {
			ifaces = append(ifaces, iface)
			ips = append(ips, a...)
		}
	}
	slices.Sort(ips)
	return ifaces, ips, nil
}

// Run advertises the server until ctx ends. Addresses are re-read every interval, and
// the advertisement is renewed when they change (DHCP, Wi-Fi coming up after boot).
func Run(ctx context.Context, opts Options, log *slog.Logger, interval time.Duration) {
	hostname, _ := os.Hostname()
	host := HostLabel(hostname)
	var server *zeroconf.Server
	var current []string
	stop := func() {
		if server != nil {
			server.Shutdown() // sends goodbye packets so apps drop the entry at once
			server = nil
		}
	}
	defer stop()

	refresh := func() {
		ifaces, ips, err := lan()
		if err != nil {
			log.Warn("discovery: listing interfaces", "err", err)
			return
		}
		if server != nil && slices.Equal(ips, current) {
			return
		}
		stop()
		current = ips
		if len(ips) == 0 {
			log.Warn("discovery: no LAN interface found; apps can still connect by address")
			return
		}
		s, err := zeroconf.RegisterProxy(opts.Name, Service, "local.", opts.Port, host, ips, opts.TXT(), ifaces,
			zeroconf.TTL(ttl))
		if err != nil {
			log.Warn("discovery: advertising failed; apps can still connect by address", "err", err)
			current = nil // retry on the next tick
			return
		}
		server = s
		names := make([]string, len(ifaces))
		for i, iface := range ifaces {
			names[i] = iface.Name
		}
		log.Info("discovery: advertising", "name", opts.Name, "service", Service,
			"host", host+".local", "port", opts.Port, "addresses", ips, "interfaces", names)
	}

	refresh()
	tick := time.NewTicker(interval)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
			refresh()
		}
	}
}

// Port extracts the TCP port from a listen address such as ":8080".
func Port(listen string) (int, error) {
	_, p, err := net.SplitHostPort(listen)
	if err != nil {
		return 0, err
	}
	port, err := strconv.Atoi(p)
	if err != nil || port < 1 || port > 65535 {
		return 0, fmt.Errorf("invalid port %q", p)
	}
	return port, nil
}
