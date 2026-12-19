package proxy

import (
	"errors"
	"net"
	"net/http"
	"net/netip"
	"syscall"
	"time"
)

// openTimeout bounds the connection to an upstream, TLS included.
const openTimeout = 10 * time.Second

// errBlockedAddress is a dial the proxy refuses: the address is private or special.
var errBlockedAddress = errors.New("the upstream resolves to an address the proxy does not dial")

// blockedPrefixes are the special-purpose ranges (RFC 6890) beyond what netip's own
// predicates cover, as UrlSafetyValidator::BLOCKED_RANGES lists them in Rails.
// 100.64.0.0/10 matters most: EKS clusters often put their pod network in it.
var blockedPrefixes = func() []netip.Prefix {
	var out []netip.Prefix
	for _, cidr := range []string{
		"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "192.88.99.0/24", "198.18.0.0/15",
		"198.51.100.0/24", "203.0.113.0/24", "224.0.0.0/4", "240.0.0.0/4",
		"::/128", "100::/64", "2001::/32", "2001:db8::/32", "64:ff9b:1::/48", "ff00::/8",
	} {
		out = append(out, netip.MustParsePrefix(cidr))
	}
	return out
}()

var (
	nat64Prefix  = netip.MustParsePrefix("64:ff9b::/96")
	sixToFour    = netip.MustParsePrefix("2002::/16")
	ipv4Compat   = netip.MustParsePrefix("::/96")
	ipv6Loopback = netip.MustParseAddr("::1")
)

// Blocked says whether an address must never be dialed: private, loopback, link-local
// (the cloud metadata address among them), unspecified, multicast or special-purpose. An
// IPv6 address that carries an IPv4 one is judged by the IPv4 inside it. The rules are
// Rails' UrlSafetyValidator.blocked_ip?: the check is made again here, at the dial,
// because the name is resolved again here.
func Blocked(ip netip.Addr) bool {
	if embedded, ok := embeddedIPv4(ip); ok {
		return Blocked(embedded)
	}
	if ip.IsPrivate() || ip.IsLoopback() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() ||
		ip.IsUnspecified() || ip.IsMulticast() || ip.IsInterfaceLocalMulticast() {
		return true
	}
	for _, p := range blockedPrefixes {
		if p.Contains(ip) {
			return true
		}
	}
	return false
}

func embeddedIPv4(ip netip.Addr) (netip.Addr, bool) {
	if !ip.Is6() {
		return netip.Addr{}, false
	}
	if ip.Is4In6() {
		return ip.Unmap(), true
	}
	b := ip.As16()
	switch {
	case nat64Prefix.Contains(ip):
		return netip.AddrFrom4([4]byte{b[12], b[13], b[14], b[15]}), true
	case sixToFour.Contains(ip):
		return netip.AddrFrom4([4]byte{b[2], b[3], b[4], b[5]}), true
	case ipv4Compat.Contains(ip) && ip != ipv6Loopback && !ip.IsUnspecified():
		return netip.AddrFrom4([4]byte{b[12], b[13], b[14], b[15]}), true
	}
	return netip.Addr{}, false
}

// guardedControl refuses a connection to a blocked address. It runs after the name is
// resolved, on the address the socket is about to connect to, so a name that resolves
// to a public address for Rails and a private one here is still refused.
func guardedControl(_, address string, _ syscall.RawConn) error {
	host, _, err := net.SplitHostPort(address)
	if err != nil {
		return errBlockedAddress
	}
	ip, err := netip.ParseAddr(host)
	if err != nil || Blocked(ip) {
		return errBlockedAddress
	}
	return nil
}

// NewTransport is the forward's transport: the open timeout, no decompression (the bytes
// are the upstream's), no proxy from the environment, and, unless allowPrivate, no dial
// to a blocked address.
func NewTransport(allowPrivate bool) *http.Transport {
	dialer := &net.Dialer{Timeout: openTimeout, KeepAlive: 30 * time.Second}
	if !allowPrivate {
		dialer.Control = guardedControl
	}
	return &http.Transport{
		DialContext:           dialer.DialContext,
		TLSHandshakeTimeout:   openTimeout,
		ResponseHeaderTimeout: 0, // a tool may run for many minutes before its answer starts
		DisableCompression:    true,
		ForceAttemptHTTP2:     true,
		MaxIdleConns:          200,
		MaxIdleConnsPerHost:   20,
		IdleConnTimeout:       60 * time.Second,
	}
}
