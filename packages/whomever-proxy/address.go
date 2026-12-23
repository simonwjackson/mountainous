package main

import (
	"errors"
	"net/netip"
	"net/url"
)

const maxAddressLength = 4096

var (
	errAddress = errors.New("not a web address")
	errRefused = errors.New("not a public address")
)

// The special-purpose ranges of IANA's registries: this machine, home and
// cloud networks, the tailnet (100.64.0.0/10), the cloud's metadata service
// (169.254.169.254), and IPv6 ranges that carry an IPv4 address inside.
var special = func(ranges ...string) (out []netip.Prefix) {
	for _, r := range ranges {
		out = append(out, netip.MustParsePrefix(r))
	}
	return out
}(
	"0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16",
	"172.16.0.0/12", "192.0.0.0/24", "192.0.2.0/24", "192.88.99.0/24",
	"192.168.0.0/16", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24",
	"224.0.0.0/3",
	"2001::/23", "2001:db8::/32", "2002::/16", "3fff::/20",
)

// Everything public in IPv6 is in here; fd00::/8, fe80::/10, ::1 and NAT64 are not.
var globalIPv6 = netip.MustParsePrefix("2000::/3")

func public(addr netip.Addr) bool {
	if !addr.IsValid() || addr.Zone() != "" {
		return false
	}
	addr = addr.Unmap()
	if addr.Is6() && !globalIPv6.Contains(addr) {
		return false
	}
	for _, r := range special {
		if r.Contains(addr) {
			return false
		}
	}
	return true
}

// publicWeb is the rule for every connection: a public address, a web port.
func publicWeb(to netip.AddrPort) bool {
	return public(to.Addr()) && (to.Port() == 80 || to.Port() == 443)
}

// webAddress reads an address that a person, a page or a redirect gave.
// base, when there is one, completes a relative address.
func webAddress(raw string, base *url.URL) (*url.URL, error) {
	if raw == "" || len(raw) > maxAddressLength {
		return nil, errAddress
	}
	u, err := url.Parse(raw)
	if err != nil {
		return nil, errAddress
	}
	if base != nil {
		u = base.ResolveReference(u)
	}
	if (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" || u.User != nil {
		return nil, errAddress
	}
	u.Fragment, u.RawFragment = "", ""
	return u, nil
}
