// Package tlsconfig defines the outbound TLS client policy shared across the service.
//
// Outbound connections require TLS 1.3 and leave CurvePreferences unset so Go's default
// group order applies, prioritizing Chrome's hybrid post-quantum key exchange
// (X25519MLKEM768, RFC 10024) with classical TLS 1.3 curves as fallback.
package tlsconfig

import "crypto/tls"

// Client returns a TLS client configuration requiring TLS 1.3 and using Go's default
// post-quantum-first key exchange order (X25519MLKEM768 first).
func Client() *tls.Config {
	return &tls.Config{
		MinVersion: tls.VersionTLS13,
	}
}

// HardenClient applies the outbound TLS 1.3 and post-quantum-first key exchange policy
// in place to a driver-constructed client configuration while preserving peer
// verification settings such as ServerName, RootCAs, Certificates, NextProtos and
// VerifyPeerCertificate. It is a no-op when cfg is nil.
func HardenClient(cfg *tls.Config) {
	if cfg == nil {
		return
	}
	cfg.MinVersion = tls.VersionTLS13
	cfg.CurvePreferences = nil
}
