package postgres

import (
	"crypto/tls"
	"testing"
)

func TestParseConfigsEnforceTLS13AndPostQuantumDefaults(t *testing.T) {
	t.Parallel()

	t.Run("pool config hardens primary and fallback TLS configs", func(t *testing.T) {
		t.Parallel()
		cfg, err := parsePoolConfig(Options{
			URL:             "postgres://app:pass@db1.example.test:5432/garrison?sslmode=verify-full&host=db1.example.test,db2.example.test",
			MaxConns:        4,
			ApplicationName: "garrison-api",
		})
		if err != nil {
			t.Fatalf("parsePoolConfig: %v", err)
		}
		if cfg.ConnConfig.TLSConfig == nil {
			t.Fatal("primary TLSConfig is nil; want TLS 1.3 config")
		}
		if cfg.ConnConfig.TLSConfig.MinVersion != tls.VersionTLS13 {
			t.Errorf("primary MinVersion = 0x%x, want TLS 1.3 (0x%x)", cfg.ConnConfig.TLSConfig.MinVersion, tls.VersionTLS13)
		}
		if cfg.ConnConfig.TLSConfig.CurvePreferences != nil {
			t.Errorf("primary CurvePreferences = %v, want nil", cfg.ConnConfig.TLSConfig.CurvePreferences)
		}
		if len(cfg.ConnConfig.Fallbacks) == 0 {
			t.Fatal("expected fallback configs for multi-host URL")
		}
		for i, fb := range cfg.ConnConfig.Fallbacks {
			if fb.TLSConfig == nil {
				t.Errorf("fallback[%d] TLSConfig is nil", i)
				continue
			}
			if fb.TLSConfig.MinVersion != tls.VersionTLS13 {
				t.Errorf("fallback[%d] MinVersion = 0x%x, want TLS 1.3 (0x%x)", i, fb.TLSConfig.MinVersion, tls.VersionTLS13)
			}
			if fb.TLSConfig.CurvePreferences != nil {
				t.Errorf("fallback[%d] CurvePreferences = %v, want nil", i, fb.TLSConfig.CurvePreferences)
			}
		}
	})

	t.Run("migrate config hardens TLS config", func(t *testing.T) {
		t.Parallel()
		cfg, err := parseMigrateConfig("postgres://mig:pass@db.example.test:5432/garrison?sslmode=verify-full")
		if err != nil {
			t.Fatalf("parseMigrateConfig: %v", err)
		}
		if cfg.TLSConfig == nil {
			t.Fatal("migrate TLSConfig is nil; want TLS 1.3 config")
		}
		if cfg.TLSConfig.MinVersion != tls.VersionTLS13 {
			t.Errorf("migrate MinVersion = 0x%x, want TLS 1.3 (0x%x)", cfg.TLSConfig.MinVersion, tls.VersionTLS13)
		}
		if cfg.TLSConfig.CurvePreferences != nil {
			t.Errorf("migrate CurvePreferences = %v, want nil", cfg.TLSConfig.CurvePreferences)
		}
	})

	t.Run("sslmode=disable keeps TLS disabled", func(t *testing.T) {
		t.Parallel()
		cfg, err := parsePoolConfig(Options{
			URL:             "postgres://app:pass@127.0.0.1:5432/garrison?sslmode=disable",
			MaxConns:        1,
			ApplicationName: "garrison-api",
		})
		if err != nil {
			t.Fatalf("parsePoolConfig: %v", err)
		}
		if cfg.ConnConfig.TLSConfig != nil {
			t.Errorf("TLSConfig = %+v, want nil for sslmode=disable", cfg.ConnConfig.TLSConfig)
		}
	})
}
