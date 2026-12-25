package httpserver

import (
	"context"
	"net"
	"net/http"
	"net/netip"
	"slices"
	"strings"
)

// ClientIP returns the address of the client that sent the request.
//
// X-Forwarded-For is honoured only when the direct peer is a trusted proxy. The header
// is walked backward in place without splitting, skipping trusted proxies, so a client
// cannot forge its address or force large allocations with a long header.
func ClientIP(r *http.Request, trustedProxies []netip.Prefix) netip.Addr {
	directPeer := remoteAddr(r)
	if !isTrusted(directPeer, trustedProxies) {
		return directPeer
	}

	for _, header := range slices.Backward(r.Header.Values("X-Forwarded-For")) {
		rest := header
		for {
			before, entry, found := strings.CutLast(rest, ",")
			if !found {
				entry = rest
			}
			addr, ok := parseForwardedAddr(strings.TrimSpace(entry))
			if !ok {
				// A malformed entry cannot be trusted, nor anything to its left.
				return directPeer
			}
			if !isTrusted(addr, trustedProxies) {
				return addr
			}
			if !found {
				break
			}
			rest = before
		}
	}
	return directPeer
}

// RateLimitIP normalizes an address for rate-limit bucketing: IPv4 as-is, IPv6 as its
// /64 prefix (without zone ID), so rotating host bits within one /64 allocation cannot
// bypass rate limits or flood Valkey with per-host keys.
func RateLimitIP(addr netip.Addr) string {
	if !addr.IsValid() {
		return ""
	}
	addr = addr.Unmap().WithZone("")
	if addr.Is6() {
		return netip.PrefixFrom(addr, 64).Masked().String()
	}
	return addr.String()
}

func parseForwardedAddr(raw string) (netip.Addr, bool) {
	if raw == "" {
		return netip.Addr{}, false
	}
	if addr, err := netip.ParseAddr(raw); err == nil {
		return addr.Unmap().WithZone(""), true
	}
	if addrPort, err := netip.ParseAddrPort(raw); err == nil {
		return addrPort.Addr().Unmap().WithZone(""), true
	}
	return netip.Addr{}, false
}

func remoteAddr(r *http.Request) netip.Addr {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	addr, err := netip.ParseAddr(host)
	if err != nil {
		return netip.Addr{}
	}
	return addr.Unmap().WithZone("")
}

func isTrusted(addr netip.Addr, trustedProxies []netip.Prefix) bool {
	if !addr.IsValid() {
		return false
	}
	return slices.ContainsFunc(trustedProxies, func(prefix netip.Prefix) bool {
		return prefix.Contains(addr)
	})
}

type clientIPKey struct{}

// WithClientIP stores the client address of the request in its context, for handlers
// and services that rate limit by address.
func WithClientIP(trustedProxies []netip.Prefix) Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ctx := context.WithValue(r.Context(), clientIPKey{}, ClientIP(r, trustedProxies))
			next.ServeHTTP(w, r.WithContext(ctx))
		})
	}
}

// ClientIPFrom returns the address stored by WithClientIP, or the zero address.
func ClientIPFrom(ctx context.Context) netip.Addr {
	if addr, ok := ctx.Value(clientIPKey{}).(netip.Addr); ok {
		return addr
	}
	return netip.Addr{}
}
