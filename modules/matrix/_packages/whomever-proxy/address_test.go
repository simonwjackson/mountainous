package main

import (
	"net/netip"
	"net/url"
	"strings"
	"testing"
)

func TestOnlyPublicWebAddressesMayBeContacted(t *testing.T) {
	for _, to := range []string{
		"93.184.215.14:443", "1.1.1.1:80", "172.15.0.1:443", "172.32.0.1:443", "100.63.255.255:443", "100.128.0.1:443",
		"[2606:4700:4700::1111]:443", "[2001:4860:4860::8888]:443", "[::ffff:1.1.1.1]:443",
	} {
		if !publicWeb(netip.MustParseAddrPort(to)) {
			t.Errorf("%s is public, but it is refused", to)
		}
	}
	for _, to := range []string{
		// This machine, home and cloud networks.
		"127.0.0.1:80", "127.8.9.1:443", "0.0.0.0:80", "10.0.0.5:443", "172.16.0.1:80", "172.31.255.255:80", "192.168.1.1:80",
		// The tailnet, its DNS server, and the cloud's metadata services.
		"100.64.0.1:443", "100.100.100.100:80", "100.127.255.255:443", "169.254.169.254:80", "192.0.0.192:80",
		"224.0.0.1:80", "255.255.255.255:80", "198.18.0.1:80", "203.0.113.7:80",
		// The same in IPv6, and IPv4 addresses inside IPv6 ones.
		"[::1]:80", "[::]:80", "[fe80::1]:80", "[fd7a:115c:a1e0::53]:80", "[fc00::1]:443", "[ff02::1]:80", "[2001:db8::1]:80",
		"[::ffff:127.0.0.1]:80", "[::ffff:192.168.1.1]:443", "[::127.0.0.1]:80", "[64:ff9b::7f00:1]:80", "[2002:7f00:1::]:80", "[2001:0:4136:e378::1]:80",
		// Public, but not a web port.
		"1.1.1.1:22", "1.1.1.1:8080", "[2606:4700:4700::1111]:53",
	} {
		if publicWeb(netip.MustParseAddrPort(to)) {
			t.Errorf("%s may be contacted", to)
		}
	}
	if public(netip.Addr{}) || public(netip.MustParseAddr("2606:4700::1").WithZone("eth0")) {
		t.Error("an address that is empty or has a zone may be contacted")
	}
}

func TestReadsWebAddresses(t *testing.T) {
	base, _ := url.Parse("https://news.example/a/b?c=d")
	for raw, want := range map[string]string{
		"https://news.example/x?y=z#part": "https://news.example/x?y=z",
		"/pictures/1.png":                 "https://news.example/pictures/1.png",
		"//cdn.example/1.png":             "https://cdn.example/1.png",
		"HTTP://News.example":             "http://News.example",
	} {
		if got, err := webAddress(raw, base); err != nil || got.String() != want {
			t.Errorf("%q: got %v, %v, want %s", raw, got, err, want)
		}
	}
	for _, raw := range []string{
		"", "news.example", "/x", "file:///etc/passwd", "ftp://news.example/", "gopher://127.0.0.1:70/", "javascript:alert(1)",
		"data:text/html,x", "https://", "https:///x", "https://simon:secret@news.example/", "https://news.example/\x7f",
		"https://news.example/" + strings.Repeat("a", maxAddressLength),
	} {
		if got, err := webAddress(raw, nil); err == nil {
			t.Errorf("%q counts as the web address %s", raw, got)
		}
	}
}
