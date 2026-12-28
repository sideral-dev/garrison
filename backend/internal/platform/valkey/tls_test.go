package valkey

import (
	"crypto/tls"
	"testing"
)

func TestParseOptionsEnforcesTLS13AndPostQuantumDefaults(t *testing.T) {
	t.Parallel()

	t.Run("rediss enforces TLS 1.3 and preserves SNI", func(t *testing.T) {
		t.Parallel()
		opts, err := parseOptions("rediss://garrison:pass@valkey.example.test:6379/0")
		if err != nil {
			t.Fatalf("parseOptions: %v", err)
		}
		if opts.TLSConfig == nil {
			t.Fatal("TLSConfig is nil; want TLS 1.3 config")
		}
		if opts.TLSConfig.MinVersion != tls.VersionTLS13 {
			t.Errorf("MinVersion = 0x%x, want TLS 1.3 (0x%x)", opts.TLSConfig.MinVersion, tls.VersionTLS13)
		}
		if opts.TLSConfig.CurvePreferences != nil {
			t.Errorf("CurvePreferences = %v, want nil", opts.TLSConfig.CurvePreferences)
		}
		if opts.TLSConfig.ServerName != "valkey.example.test" {
			t.Errorf("ServerName = %q, want valkey.example.test", opts.TLSConfig.ServerName)
		}
	})

	t.Run("redis leaves TLS disabled", func(t *testing.T) {
		t.Parallel()
		opts, err := parseOptions("redis://garrison:pass@127.0.0.1:6379/0")
		if err != nil {
			t.Fatalf("parseOptions: %v", err)
		}
		if opts.TLSConfig != nil {
			t.Errorf("TLSConfig = %+v, want nil for redis://", opts.TLSConfig)
		}
	})
}
