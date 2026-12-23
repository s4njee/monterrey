package discovery

import (
	"context"
	"fmt"
	"io"
	"log/slog"
	"net"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/libp2p/zeroconf/v2"
)

func TestHostLabel(t *testing.T) {
	for in, want := range map[string]string{
		"attic": "monterrey-attic", "Attic.lan": "monterrey-attic", "my_box 2": "monterrey-mybox2", "": "monterrey",
	} {
		if got := HostLabel(in); got != want {
			t.Errorf("HostLabel(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestLAN(t *testing.T) {
	up := net.FlagUp | net.FlagMulticast
	cases := []struct {
		iface net.Interface
		want  bool
	}{
		{net.Interface{Name: "wlan0", Flags: up}, true},
		{net.Interface{Name: "enp5s0", Flags: up}, true},
		{net.Interface{Name: "eth0", Flags: net.FlagMulticast}, false}, // down
		{net.Interface{Name: "eth1", Flags: net.FlagUp}, false},        // no multicast
		{net.Interface{Name: "lo", Flags: up | net.FlagLoopback}, false},
		{net.Interface{Name: "docker0", Flags: up}, false},
		{net.Interface{Name: "br-0ee568f8ce29", Flags: up}, false},
		{net.Interface{Name: "veth1a2b", Flags: up}, false},
		{net.Interface{Name: "tailscale0", Flags: up}, false},
	}
	for _, c := range cases {
		if got := LAN(c.iface); got != c.want {
			t.Errorf("LAN(%s, %v) = %v, want %v", c.iface.Name, c.iface.Flags, got, c.want)
		}
	}
}

func TestAddresses(t *testing.T) {
	var addrs []net.Addr
	for _, cidr := range []string{"192.168.1.10/24", "127.0.0.1/8", "fe80::1/64", "fd00::4/64", "2001:db8::4/64"} {
		ip, n, _ := net.ParseCIDR(cidr)
		addrs = append(addrs, &net.IPNet{IP: ip, Mask: n.Mask})
	}
	got := Addresses(addrs)
	want := []string{"192.168.1.10", "fd00::4", "2001:db8::4"}
	if !slices.Equal(got, want) {
		t.Fatalf("Addresses = %v, want %v", got, want)
	}
}

func TestTXT(t *testing.T) {
	got := Options{Version: "1.2.3"}.TXT()
	if !slices.Equal(got, []string{"txtvers=1", "version=1.2.3", "path=/"}) {
		t.Fatalf("TXT = %v", got)
	}
	got = Options{Version: "1", URL: "https://books.example.ts.net"}.TXT()
	if got[len(got)-1] != "url=https://books.example.ts.net" {
		t.Fatalf("TXT with public URL = %v", got)
	}
}

func TestPort(t *testing.T) {
	for in, want := range map[string]int{":8080": 8080, "0.0.0.0:18090": 18090, "[::]:80": 80} {
		if got, err := Port(in); err != nil || got != want {
			t.Errorf("Port(%q) = %d, %v", in, got, err)
		}
	}
	for _, bad := range []string{"8080", ":0", ":70000", ":http", ":8080x"} {
		if _, err := Port(bad); err == nil {
			t.Errorf("Port(%q) accepted", bad)
		}
	}
}

// TestAdvertiseAndBrowse advertises on the real LAN interfaces and finds the service
// with an mDNS browser in the same process (multicast loopback).
func TestAdvertiseAndBrowse(t *testing.T) {
	ifaces, ips, err := lan()
	if err != nil || len(ifaces) == 0 {
		t.Skip("no LAN interface with multicast here")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	name := fmt.Sprintf("Monterrey test %d", time.Now().UnixNano()%1e6)
	done := make(chan struct{})
	go func() {
		defer close(done)
		Run(ctx, Options{Name: name, Port: 18099, Version: "test"}, slog.New(slog.NewTextHandler(io.Discard, nil)), time.Hour)
	}()
	defer func() { cancel(); <-done }() // send the goodbye so other browsers drop the test entry

	entries := make(chan *zeroconf.ServiceEntry, 8)
	go func() { _ = zeroconf.Browse(ctx, Service, "local.", entries, zeroconf.SelectIfaces(ifaces)) }()
	for {
		select {
		case <-ctx.Done():
			t.Fatalf("did not discover %q on %v", name, ips)
		case e := <-entries:
			// The client returns the instance DNS-escaped ("Monterrey\\ test 1").
			if e == nil || strings.ReplaceAll(e.Instance, `\ `, " ") != name {
				continue
			}
			if e.Port != 18099 || !slices.Contains(e.Text, "version=test") || len(e.AddrIPv4)+len(e.AddrIPv6) == 0 {
				t.Fatalf("entry = %+v", e)
			}
			var found []string
			for _, ip := range append(e.AddrIPv4, e.AddrIPv6...) {
				found = append(found, ip.String())
			}
			for _, ip := range found {
				if !slices.Contains(ips, ip) {
					t.Fatalf("advertised %s, which is not a LAN address %v", ip, ips)
				}
			}
			return
		}
	}
}
