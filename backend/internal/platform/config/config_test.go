package config_test

import (
	"fmt"
	"log/slog"
	"maps"
	"net/netip"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/platform/config"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
)

func validEnvironment() map[string]string {
	return map[string]string{
		"PUBLIC_BASE_URL": "https://api.example.com",
		"DATABASE_URL":    "postgres://app:database-password@db:5432/garrison?sslmode=verify-full",
		"VALKEY_URL":      "rediss://app:valkey-password@valkey:6379/0",

		"AUTH_PASSWORD_ENABLED": "true",
	}
}

func with(overrides map[string]string) map[string]string {
	environment := validEnvironment()
	maps.Copy(environment, overrides)
	return environment
}

func TestFromEnvironmentDefaults(t *testing.T) {
	t.Parallel()

	cfg, err := config.FromEnvironment(validEnvironment())
	if err != nil {
		t.Fatalf("FromEnvironment: %v", err)
	}

	if cfg.HTTPAddr != ":8080" {
		t.Errorf("HTTPAddr = %q, want :8080", cfg.HTTPAddr)
	}
	if cfg.DebugAddr != "" {
		t.Errorf("DebugAddr = %q, want it off by default", cfg.DebugAddr)
	}
	if cfg.LogLevel != slog.LevelInfo {
		t.Errorf("LogLevel = %v, want info", cfg.LogLevel)
	}
	if cfg.RequestTimeout != 15*time.Second || cfg.ShutdownTimeout != 20*time.Second {
		t.Errorf("timeouts = %v / %v", cfg.RequestTimeout, cfg.ShutdownTimeout)
	}
	if cfg.DatabaseMaxConns != 10 {
		t.Errorf("DatabaseMaxConns = %d, want 10", cfg.DatabaseMaxConns)
	}
	if !cfg.ServedOverHTTPS() {
		t.Error("ServedOverHTTPS must be true for an https base URL")
	}
	if cfg.Telemetry != (config.TelemetryExport{}) {
		t.Errorf("telemetry export must be off without an endpoint, got %+v", cfg.Telemetry)
	}
	if got := cfg.DatabaseURL.Reveal(); got != validEnvironment()["DATABASE_URL"] {
		t.Errorf("DatabaseURL = %q", got)
	}
	if cfg.WebDir != "" {
		t.Errorf("WebDir = %q, want no web build served by default", cfg.WebDir)
	}
	if cfg.OIDCNativeRedirectScheme != "dev.sideral.garrison" {
		t.Errorf("OIDCNativeRedirectScheme = %q, want dev.sideral.garrison", cfg.OIDCNativeRedirectScheme)
	}
	if cfg.DiagnosticsTracesURL != "" || !cfg.DiagnosticsErrorsDSN.IsZero() || cfg.DiagnosticsAvailable() {
		t.Errorf("diagnostics must be off by default, got traces %q, a DSN: %t", cfg.DiagnosticsTracesURL, !cfg.DiagnosticsErrorsDSN.IsZero())
	}
	if target, set := cfg.ErrorsTarget(); set || target.EnvelopeURL != "" {
		t.Errorf("ErrorsTarget without a DSN = %+v, %t", target, set)
	}
}

func TestDiagnosticsSettings(t *testing.T) {
	t.Parallel()

	const (
		tracesURL = "http://collector:4318/v1/traces"
		key       = "6761727269734f6e8465766c6f630001"
	)
	tests := []struct {
		name         string
		overrides    map[string]string
		wantEnvelope string
	}{
		{name: "traces only", overrides: map[string]string{"DIAGNOSTICS_TRACES_URL": tracesURL}},
		{
			name:         "errors only",
			overrides:    map[string]string{"DIAGNOSTICS_ERRORS_DSN": "https://" + key + "@glitchtip.example.com/1"},
			wantEnvelope: "https://glitchtip.example.com/api/1/envelope/",
		},
		{
			name:         "both, the DSN with a port",
			overrides:    map[string]string{"DIAGNOSTICS_TRACES_URL": tracesURL, "DIAGNOSTICS_ERRORS_DSN": "http://" + key + "@localhost:8010/1"},
			wantEnvelope: "http://localhost:8010/api/1/envelope/",
		},
		{
			name:         "a DSN behind a path prefix",
			overrides:    map[string]string{"DIAGNOSTICS_ERRORS_DSN": "https://" + key + "@example.com/errors/tracker/42"},
			wantEnvelope: "https://example.com/errors/tracker/api/42/envelope/",
		},
		{
			name:         "a DSN with the secret key of old Sentry versions",
			overrides:    map[string]string{"DIAGNOSTICS_ERRORS_DSN": "https://" + key + ":dsn-secret-key@sentry.example.com/7"},
			wantEnvelope: "https://sentry.example.com/api/7/envelope/",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			cfg, err := config.FromEnvironment(with(tt.overrides))
			if err != nil {
				t.Fatalf("FromEnvironment: %v", err)
			}
			if !cfg.DiagnosticsAvailable() {
				t.Error("DiagnosticsAvailable must be true when either target is set")
			}
			if cfg.DiagnosticsTracesURL != tt.overrides["DIAGNOSTICS_TRACES_URL"] {
				t.Errorf("DiagnosticsTracesURL = %q", cfg.DiagnosticsTracesURL)
			}

			target, set := cfg.ErrorsTarget()
			if set != (tt.wantEnvelope != "") || target.EnvelopeURL != tt.wantEnvelope {
				t.Fatalf("ErrorsTarget = %q, %t; want %q", target.EnvelopeURL, set, tt.wantEnvelope)
			}
			if !set {
				return
			}
			if target.Key.Reveal() != key {
				t.Errorf("the key of the DSN was not read: %d characters", len(target.Key.Reveal()))
			}
			if target.DSN.Reveal() != tt.overrides["DIAGNOSTICS_ERRORS_DSN"] {
				t.Error("ErrorsTarget.DSN must be the DSN as configured")
			}
			// The DSN is a credential of the server: no way of printing the configuration shows it.
			for _, printed := range []string{
				fmt.Sprintf("%v", cfg), fmt.Sprintf("%+v", cfg), fmt.Sprintf("%#v", cfg),
				fmt.Sprintf("%+v", target), fmt.Sprintf("%#v", target),
				slog.AnyValue(cfg.DiagnosticsErrorsDSN).Resolve().String(),
			} {
				if strings.Contains(printed, key) || strings.Contains(printed, "dsn-secret-key") {
					t.Errorf("printing the configuration shows the DSN's key: %s", printed)
				}
			}
		})
	}
}

func TestFromEnvironmentParsesLists(t *testing.T) {
	t.Parallel()

	cfg, err := config.FromEnvironment(with(map[string]string{
		"CORS_ALLOWED_ORIGINS": "https://app.example.com,app://garrison",
		"TRUSTED_PROXY_CIDRS":  "10.0.0.0/8,fd00::/8",
		"LOG_LEVEL":            "debug",
		"PUBLIC_BASE_URL":      "http://localhost:8080",
	}))
	if err != nil {
		t.Fatalf("FromEnvironment: %v", err)
	}

	if len(cfg.CORSAllowedOrigins) != 2 || cfg.CORSAllowedOrigins[1] != "app://garrison" {
		t.Errorf("CORSAllowedOrigins = %v", cfg.CORSAllowedOrigins)
	}
	want := []netip.Prefix{netip.MustParsePrefix("10.0.0.0/8"), netip.MustParsePrefix("fd00::/8")}
	got := cfg.TrustedProxies()
	if len(got) != len(want) || got[0] != want[0] || got[1] != want[1] {
		t.Errorf("TrustedProxies = %v, want %v", got, want)
	}
	if cfg.LogLevel != slog.LevelDebug {
		t.Errorf("LogLevel = %v, want debug", cfg.LogLevel)
	}
	if cfg.ServedOverHTTPS() {
		t.Error("ServedOverHTTPS must be false for an http base URL")
	}
}

func TestFromEnvironmentAcceptsCustomNativeRedirectScheme(t *testing.T) {
	t.Parallel()

	for _, scheme := range []string{
		"dev.sideral.garrison",
		"com.acme.garrison",
		"io.github.alice.garrison-app",
	} {
		cfg, err := config.FromEnvironment(with(map[string]string{
			"OIDC_NATIVE_REDIRECT_SCHEME": scheme,
		}))
		if err != nil {
			t.Fatalf("scheme %q: FromEnvironment: %v", scheme, err)
		}
		if cfg.OIDCNativeRedirectScheme != scheme {
			t.Errorf("OIDCNativeRedirectScheme = %q, want %q", cfg.OIDCNativeRedirectScheme, scheme)
		}
	}
}

func TestFromEnvironmentRejectsInvalidSettings(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name      string
		overrides map[string]string
		remove    string
		wantInErr string
	}{
		{name: "missing base URL", remove: "PUBLIC_BASE_URL", wantInErr: "PUBLIC_BASE_URL"},
		{name: "missing database URL", remove: "DATABASE_URL", wantInErr: "DATABASE_URL"},
		{name: "missing valkey URL", remove: "VALKEY_URL", wantInErr: "VALKEY_URL"},
		{name: "empty database URL", overrides: map[string]string{"DATABASE_URL": ""}, wantInErr: "DATABASE_URL"},
		{name: "base URL without scheme", overrides: map[string]string{"PUBLIC_BASE_URL": "api.example.com"}, wantInErr: "PUBLIC_BASE_URL must start with"},
		{name: "base URL with path", overrides: map[string]string{"PUBLIC_BASE_URL": "https://example.com/api"}, wantInErr: "must not have a path"},
		{name: "plain http on a public host", overrides: map[string]string{"PUBLIC_BASE_URL": "http://api.example.com"}, wantInErr: "must use https"},
		{name: "origin with path", overrides: map[string]string{"CORS_ALLOWED_ORIGINS": "https://app.example.com/"}, wantInErr: "is not an origin"},
		{name: "wildcard origin", overrides: map[string]string{"CORS_ALLOWED_ORIGINS": "*"}, wantInErr: "is not an origin"},
		{name: "bad proxy CIDR", overrides: map[string]string{"TRUSTED_PROXY_CIDRS": "10.0.0.1"}, wantInErr: "is not a CIDR"},
		{name: "bad log level", overrides: map[string]string{"LOG_LEVEL": "loud"}, wantInErr: "LOG_LEVEL"},
		{name: "zero request timeout", overrides: map[string]string{"HTTP_REQUEST_TIMEOUT": "0s"}, wantInErr: "HTTP_REQUEST_TIMEOUT"},
		{name: "zero shutdown timeout", overrides: map[string]string{"HTTP_SHUTDOWN_TIMEOUT": "0s"}, wantInErr: "HTTP_SHUTDOWN_TIMEOUT"},
		{name: "no connections", overrides: map[string]string{"DATABASE_MAX_CONNS": "0"}, wantInErr: "DATABASE_MAX_CONNS"},
		{name: "grpc telemetry", overrides: map[string]string{"OTEL_EXPORTER_OTLP_PROTOCOL": "grpc"}, wantInErr: "use http/protobuf"},

		{name: "no sign-in method", overrides: map[string]string{"AUTH_PASSWORD_ENABLED": "false"}, wantInErr: "no sign-in method"},
		{name: "signup without password auth", overrides: map[string]string{"AUTH_PASSWORD_ENABLED": "false", "AUTH_OIDC_ENABLED": "true", "OIDC_ISSUER_URL": "https://idp.example.com", "OIDC_CLIENT_ID": "garrison", "OIDC_CLIENT_SECRET": "oidc-client-secret", "AUTH_PASSWORD_SIGNUP_ENABLED": "true"}, wantInErr: "AUTH_PASSWORD_SIGNUP_ENABLED needs"},
		{name: "bootstrap admin without password", overrides: map[string]string{"AUTH_BOOTSTRAP_ADMIN_USERNAME": "admin"}, wantInErr: "AUTH_BOOTSTRAP_ADMIN_PASSWORD must have between 12 and 256"},
		{name: "bootstrap admin with a short password", overrides: map[string]string{"AUTH_BOOTSTRAP_ADMIN_USERNAME": "admin", "AUTH_BOOTSTRAP_ADMIN_PASSWORD": "short"}, wantInErr: "between 12 and 256"},
		{name: "wildcard cors origin", overrides: map[string]string{"CORS_ALLOWED_ORIGINS": "https://*"}, wantInErr: "CORS_ALLOWED_ORIGINS"},
		{name: "subdomain wildcard cors origin", overrides: map[string]string{"CORS_ALLOWED_ORIGINS": "https://*.example.com"}, wantInErr: "CORS_ALLOWED_ORIGINS"},
		{name: "plaintext non-loopback cors origin under https", overrides: map[string]string{"CORS_ALLOWED_ORIGINS": "http://app.example.com"}, wantInErr: "must use https"},
		{name: "public base url with credentials", overrides: map[string]string{"PUBLIC_BASE_URL": "https://u:p@api.example.com"}, wantInErr: "PUBLIC_BASE_URL must not carry credentials"},
		{name: "non-loopback debug addr under https", overrides: map[string]string{"DEBUG_ADDR": ":6060"}, wantInErr: "DEBUG_ADDR must bind to a loopback address"},
		{name: "non-loopback debug addr under http without opt-in", overrides: map[string]string{"PUBLIC_BASE_URL": "http://localhost:8080", "DEBUG_ADDR": ":6060"}, wantInErr: "DEBUG_ADDR must bind to a loopback address"},
		{name: "non-loopback debug addr under https even with opt-in", overrides: map[string]string{"DEBUG_ADDR": ":6060", "ALLOW_NON_LOOPBACK_DEBUG_ADDR": "true"}, wantInErr: "DEBUG_ADDR must bind to a loopback address"},
		{name: "invalid debug addr", overrides: map[string]string{"DEBUG_ADDR": "not-an-addr"}, wantInErr: "DEBUG_ADDR must be host:port"},
		{name: "postgres without verified tls under https", overrides: map[string]string{"DATABASE_URL": "postgres://app:database-password@db:5432/garrison"}, wantInErr: "DATABASE_URL must use sslmode=verify-full"},
		{name: "postgres loopback url with non-loopback host query override without tls", overrides: map[string]string{"DATABASE_URL": "postgres://app:database-password@127.0.0.1:5432/garrison?host=db.internal"}, wantInErr: "DATABASE_URL must use sslmode=verify-full"},
		{name: "valkey without tls under https", overrides: map[string]string{"VALKEY_URL": "redis://app:valkey-password@valkey:6379/0"}, wantInErr: "VALKEY_URL must use rediss://"},
		{name: "valkey rediss with skip_verify=true under https", overrides: map[string]string{"VALKEY_URL": "rediss://app:valkey-password@valkey:6379/0?skip_verify=true"}, wantInErr: "skip_verify"},
		{name: "valkey rediss with bare skip_verify under https", overrides: map[string]string{"VALKEY_URL": "rediss://app:valkey-password@valkey:6379/0?skip_verify"}, wantInErr: "skip_verify"},
		{name: "valkey loopback url with non-loopback addr query override without tls", overrides: map[string]string{"VALKEY_URL": "redis://app:valkey-password@127.0.0.1:6379/0?addr=valkey.internal:6379"}, wantInErr: "VALKEY_URL must use rediss://"},
		{name: "oidc issuer with credentials", overrides: map[string]string{"AUTH_OIDC_ENABLED": "true", "OIDC_ISSUER_URL": "https://u:p@idp.example.com", "OIDC_CLIENT_ID": "garrison", "OIDC_CLIENT_SECRET": "oidc-client-secret"}, wantInErr: "OIDC_ISSUER_URL must not carry credentials"},
		{name: "DSN with header-injection key", overrides: map[string]string{"DIAGNOSTICS_ERRORS_DSN": "https://key,bad@glitchtip.example.com/1"}, wantInErr: "invalid project public key"},
		{name: "bootstrap admin with an invalid username", overrides: map[string]string{"AUTH_BOOTSTRAP_ADMIN_USERNAME": "Admin User", "AUTH_BOOTSTRAP_ADMIN_PASSWORD": "long-enough-password"}, wantInErr: "AUTH_BOOTSTRAP_ADMIN_USERNAME must be"},
		{name: "bootstrap password without username", overrides: map[string]string{"AUTH_BOOTSTRAP_ADMIN_PASSWORD": "long-enough-password"}, wantInErr: "without AUTH_BOOTSTRAP_ADMIN_USERNAME"},
		{name: "oidc without issuer", overrides: map[string]string{"AUTH_OIDC_ENABLED": "true", "OIDC_CLIENT_ID": "garrison", "OIDC_CLIENT_SECRET": "oidc-client-secret"}, wantInErr: "needs OIDC_ISSUER_URL"},
		{name: "oidc with a plain http issuer", overrides: map[string]string{"AUTH_OIDC_ENABLED": "true", "OIDC_ISSUER_URL": "http://idp.example.com", "OIDC_CLIENT_ID": "garrison", "OIDC_CLIENT_SECRET": "oidc-client-secret"}, wantInErr: "OIDC_ISSUER_URL must use https"},
		{name: "oidc without client id", overrides: map[string]string{"AUTH_OIDC_ENABLED": "true", "OIDC_ISSUER_URL": "https://idp.example.com", "OIDC_CLIENT_SECRET": "oidc-client-secret"}, wantInErr: "needs OIDC_CLIENT_ID"},
		{name: "oidc without client secret", overrides: map[string]string{"AUTH_OIDC_ENABLED": "true", "OIDC_ISSUER_URL": "https://idp.example.com", "OIDC_CLIENT_ID": "garrison"}, wantInErr: "needs OIDC_CLIENT_SECRET"},
		{name: "oidc scopes without openid", overrides: map[string]string{"AUTH_OIDC_ENABLED": "true", "OIDC_ISSUER_URL": "https://idp.example.com", "OIDC_CLIENT_ID": "garrison", "OIDC_CLIENT_SECRET": "oidc-client-secret", "OIDC_SCOPES": "profile,email"}, wantInErr: "must include openid"},
		{name: "oidc native redirect scheme empty", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": ""}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme single label", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "garrison"}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme http", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "http"}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme https", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "https"}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme javascript", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "javascript"}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme uppercase", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "Com.Acme.Garrison"}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme with colon", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "dev.sideral.garrison:"}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme with path", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "dev.sideral.garrison/x"}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme empty label", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "dev..garrison"}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme trailing dot", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "dev.sideral."}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme leading digit", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "1.sideral.garrison"}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme too long", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "a." + strings.Repeat("b", 252)}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "oidc native redirect scheme header injection", overrides: map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": "dev.sideral.garrison\r\nX-Injected: 1"}, wantInErr: "OIDC_NATIVE_REDIRECT_SCHEME"},
		{name: "idle ttl too short", overrides: map[string]string{"SESSION_IDLE_TTL": "10s"}, wantInErr: "SESSION_IDLE_TTL"},
		{name: "absolute ttl shorter than idle", overrides: map[string]string{"SESSION_IDLE_TTL": "2h", "SESSION_ABSOLUTE_TTL": "1h"}, wantInErr: "SESSION_ABSOLUTE_TTL"},
		{name: "malformed rate limit", overrides: map[string]string{"RATE_LIMIT_LOGIN": "many"}, wantInErr: "RATE_LIMIT_LOGIN"},

		{name: "traces URL without scheme", overrides: map[string]string{"DIAGNOSTICS_TRACES_URL": "collector:4318/v1/traces"}, wantInErr: "DIAGNOSTICS_TRACES_URL is not an http:// or https:// URL"},
		{name: "traces URL with another scheme", overrides: map[string]string{"DIAGNOSTICS_TRACES_URL": "grpc://collector:4317"}, wantInErr: "DIAGNOSTICS_TRACES_URL is not an http:// or https:// URL"},
		{name: "traces URL without host", overrides: map[string]string{"DIAGNOSTICS_TRACES_URL": "http:///v1/traces"}, wantInErr: "DIAGNOSTICS_TRACES_URL is not an http:// or https:// URL"},
		{name: "traces URL with credentials", overrides: map[string]string{"DIAGNOSTICS_TRACES_URL": "https://user:traces-url-password@collector/v1/traces"}, wantInErr: "DIAGNOSTICS_TRACES_URL must not carry credentials"},
		{name: "traces URL with a fragment", overrides: map[string]string{"DIAGNOSTICS_TRACES_URL": "https://collector/v1/traces#x"}, wantInErr: "DIAGNOSTICS_TRACES_URL must not have a fragment"},
		{name: "DSN that is no URL", overrides: map[string]string{"DIAGNOSTICS_ERRORS_DSN": "dsn-public-key"}, wantInErr: "DIAGNOSTICS_ERRORS_DSN must start with http:// or https://"},
		{name: "DSN that cannot be parsed", overrides: map[string]string{"DIAGNOSTICS_ERRORS_DSN": "https://dsn-public-key@glitchtip.example.com:port/1"}, wantInErr: "DIAGNOSTICS_ERRORS_DSN is not a URL"},
		{name: "DSN without a key", overrides: map[string]string{"DIAGNOSTICS_ERRORS_DSN": "https://glitchtip.example.com/1"}, wantInErr: "DIAGNOSTICS_ERRORS_DSN must carry the project's public key"},
		{name: "DSN without a host", overrides: map[string]string{"DIAGNOSTICS_ERRORS_DSN": "https://dsn-public-key@/1"}, wantInErr: "DIAGNOSTICS_ERRORS_DSN must have a host"},
		{name: "DSN without a project", overrides: map[string]string{"DIAGNOSTICS_ERRORS_DSN": "https://dsn-public-key@glitchtip.example.com"}, wantInErr: "DIAGNOSTICS_ERRORS_DSN must end in the project ID"},
		{name: "DSN that ends in a slash", overrides: map[string]string{"DIAGNOSTICS_ERRORS_DSN": "https://dsn-public-key@glitchtip.example.com/1/"}, wantInErr: "DIAGNOSTICS_ERRORS_DSN must end in the project ID"},
		{name: "DSN with a query", overrides: map[string]string{"DIAGNOSTICS_ERRORS_DSN": "https://dsn-public-key@glitchtip.example.com/1?x=1"}, wantInErr: "DIAGNOSTICS_ERRORS_DSN must not have a query or fragment"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			environment := with(tt.overrides)
			if tt.remove != "" {
				delete(environment, tt.remove)
			}
			_, err := config.FromEnvironment(environment)
			if err == nil {
				t.Fatal("expected an error")
			}
			if !strings.Contains(err.Error(), tt.wantInErr) {
				t.Errorf("error %q does not mention %q", err, tt.wantInErr)
			}
			for _, secret := range []string{"database-password", "valkey-password", "oidc-client-secret", "long-enough-password", "dsn-public-key", "traces-url-password"} {
				if strings.Contains(err.Error(), secret) {
					t.Errorf("the error leaks a secret: %v", err)
				}
			}
		})
	}
}

func TestFromEnvironmentReportsEveryProblemAtOnce(t *testing.T) {
	t.Parallel()

	_, err := config.FromEnvironment(with(map[string]string{
		"PUBLIC_BASE_URL":     "ftp://example.com",
		"TRUSTED_PROXY_CIDRS": "nope",
		"DATABASE_MAX_CONNS":  "0",
	}))
	if err == nil {
		t.Fatal("expected an error")
	}
	for _, want := range []string{"PUBLIC_BASE_URL", "TRUSTED_PROXY_CIDRS", "DATABASE_MAX_CONNS"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("error does not mention %s: %v", want, err)
		}
	}
}

func TestTelemetryExportFollowsOTelVariables(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name      string
		overrides map[string]string
		want      config.TelemetryExport
	}{
		{
			name:      "general endpoint turns every signal on",
			overrides: map[string]string{"OTEL_EXPORTER_OTLP_ENDPOINT": "http://collector:4318"},
			want:      config.TelemetryExport{Traces: true, Metrics: true, Logs: true},
		},
		{
			name:      "signal endpoint turns one signal on",
			overrides: map[string]string{"OTEL_EXPORTER_OTLP_TRACES_ENDPOINT": "http://collector:4318/v1/traces"},
			want:      config.TelemetryExport{Traces: true},
		},
		{
			name: "an exporter can be switched off",
			overrides: map[string]string{
				"OTEL_EXPORTER_OTLP_ENDPOINT": "http://collector:4318",
				"OTEL_LOGS_EXPORTER":          "none",
			},
			want: config.TelemetryExport{Traces: true, Metrics: true},
		},
		{
			name: "the SDK can be switched off",
			overrides: map[string]string{
				"OTEL_EXPORTER_OTLP_ENDPOINT": "http://collector:4318",
				"OTEL_SDK_DISABLED":           "true",
			},
			want: config.TelemetryExport{},
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			cfg, err := config.FromEnvironment(with(tt.overrides))
			if err != nil {
				t.Fatalf("FromEnvironment: %v", err)
			}
			if cfg.Telemetry != tt.want {
				t.Errorf("Telemetry = %+v, want %+v", cfg.Telemetry, tt.want)
			}
		})
	}
}

func TestMigrateFromEnvironment(t *testing.T) {
	t.Parallel()

	cfg, err := config.MigrateFromEnvironment(map[string]string{
		"DATABASE_MIGRATE_URL": "postgres://migrate:migrate-password@db:5432/garrison?sslmode=verify-full",
	})
	if err != nil {
		t.Fatalf("MigrateFromEnvironment: %v", err)
	}
	if cfg.LogLevel != slog.LevelInfo || !strings.Contains(cfg.DatabaseMigrateURL.Reveal(), "migrate-password") {
		t.Errorf("cfg = %+v", cfg)
	}

	// The migration job must work with nothing but its own credentials.
	for name, environment := range map[string]map[string]string{
		"missing":       {},
		"empty":         {"DATABASE_MIGRATE_URL": ""},
		"bad log level": {"DATABASE_MIGRATE_URL": "postgres://x", "LOG_LEVEL": "loud"},
	} {
		_, err := config.MigrateFromEnvironment(environment)
		if err == nil {
			t.Errorf("%s: expected an error", name)
			continue
		}
		if !strings.Contains(err.Error(), "DATABASE_MIGRATE_URL") && !strings.Contains(err.Error(), "LOG_LEVEL") {
			t.Errorf("%s: the error must name the variable: %v", name, err)
		}
	}
}

func TestEnvExampleListsEverySetting(t *testing.T) {
	t.Parallel()

	example := config.EnvExample()
	for _, name := range []string{
		"HTTP_ADDR=:8080", "PUBLIC_BASE_URL=", "DATABASE_URL=", "DATABASE_MIGRATE_URL=", "VALKEY_URL=",
		"OTEL_EXPORTER_OTLP_ENDPOINT=", "GOMEMLIMIT=",
		"WEB_DIR=\n", "DIAGNOSTICS_TRACES_URL=\n", "DIAGNOSTICS_ERRORS_DSN=\n",
	} {
		if !strings.Contains(example, "\n"+name) {
			t.Errorf("the example does not list %q", name)
		}
	}
	if strings.Count(example, "\nLOG_LEVEL=") != 1 {
		t.Error("LOG_LEVEL must be listed exactly once")
	}
}

func TestFromEnvironmentAuthSettings(t *testing.T) {
	t.Parallel()

	cfg, err := config.FromEnvironment(with(map[string]string{
		"AUTH_PASSWORD_SIGNUP_ENABLED":  "true",
		"AUTH_BOOTSTRAP_ADMIN_USERNAME": "admin",
		"AUTH_BOOTSTRAP_ADMIN_PASSWORD": "long-enough-password",
		"AUTH_OIDC_ENABLED":             "true",
		"OIDC_ISSUER_URL":               "https://idp.example.com",
		"OIDC_CLIENT_ID":                "garrison",
		"OIDC_CLIENT_SECRET":            "oidc-client-secret",
		"RATE_LIMIT_LOGIN":              "5/30s",
	}))
	if err != nil {
		t.Fatalf("FromEnvironment: %v", err)
	}

	if !cfg.AuthPasswordEnabled || !cfg.AuthPasswordSignupEnabled || !cfg.AuthOIDCEnabled || !cfg.OIDCAutoProvision {
		t.Errorf("auth switches = %+v", cfg)
	}
	if got := cfg.OIDCScopes; len(got) != 3 || got[0] != "openid" {
		t.Errorf("OIDCScopes = %v, want the default openid,profile,email", got)
	}
	if cfg.SessionIdleTTL != 7*24*time.Hour || cfg.SessionAbsoluteTTL != 30*24*time.Hour {
		t.Errorf("session TTLs = %v / %v", cfg.SessionIdleTTL, cfg.SessionAbsoluteTTL)
	}
	if cfg.RateLimitLogin.Count != 5 || cfg.RateLimitLogin.Window != 30*time.Second {
		t.Errorf("RateLimitLogin = %+v", cfg.RateLimitLogin)
	}
	if cfg.RateLimitAPI.Count != 300 || cfg.RateLimitAPI.Window != time.Minute {
		t.Errorf("RateLimitAPI default = %+v", cfg.RateLimitAPI)
	}

	// A local provider may use http on a loopback host.
	if _, err := config.FromEnvironment(with(map[string]string{
		"AUTH_OIDC_ENABLED": "true", "OIDC_ISSUER_URL": "http://idp.localhost:9000",
		"OIDC_CLIENT_ID": "garrison", "OIDC_CLIENT_SECRET": "oidc-client-secret",
	})); err != nil {
		t.Errorf("an http issuer on a loopback host must be accepted: %v", err)
	}
}

func TestProbeReadinessURL(t *testing.T) {
	t.Parallel()

	for addr, want := range map[string]string{
		"":             "http://127.0.0.1:8080/readyz",
		":8080":        "http://127.0.0.1:8080/readyz",
		"0.0.0.0:9090": "http://127.0.0.1:9090/readyz",
		"[::]:1":       "http://127.0.0.1:1/readyz",
		"[::1]:8080":   "http://[::1]:8080/readyz",
		":65535":       "http://127.0.0.1:65535/readyz",
	} {
		environment := map[string]string{}
		if addr != "" {
			environment["HTTP_ADDR"] = addr
		}
		probe, err := config.ProbeFromEnvironment(environment)
		if err != nil {
			t.Errorf("ProbeFromEnvironment(HTTP_ADDR=%q): %v", addr, err)
			continue
		}
		if got, err := probe.ReadinessURL(); err != nil || got != want {
			t.Errorf("HTTP_ADDR=%q: ReadinessURL() = %q, %v; want %q", addr, got, err, want)
		}
	}

	// Only a port number may reach the URL: the probe never talks to another host or path.
	for _, addr := range []string{"8080", ":", ":0", ":65536", ":-1", ":http", ":80/../admin", ":80@evil.example", "evil.example:80:81"} {
		probe, err := config.ProbeFromEnvironment(map[string]string{"HTTP_ADDR": addr})
		if err != nil {
			continue
		}
		if got, err := probe.ReadinessURL(); err == nil {
			t.Errorf("HTTP_ADDR=%q: ReadinessURL() = %q, want an error", addr, got)
		}
		if got, err := probe.HealthURL(); err == nil {
			t.Errorf("HTTP_ADDR=%q: HealthURL() = %q, want an error", addr, got)
		}
	}

	probe, err := config.ProbeFromEnvironment(map[string]string{"HTTP_ADDR": ":8080"})
	if err != nil {
		t.Fatalf("ProbeFromEnvironment: %v", err)
	}
	if got, err := probe.HealthURL(); err != nil || got != "http://127.0.0.1:8080/healthz" {
		t.Errorf("HealthURL() = %q, %v; want http://127.0.0.1:8080/healthz", got, err)
	}
}

func TestWebFromEnvironment(t *testing.T) {
	t.Parallel()

	cfg, err := config.WebFromEnvironment(map[string]string{})
	if err != nil {
		t.Fatalf("WebFromEnvironment(defaults): %v", err)
	}
	if cfg.HTTPAddr != ":8080" || cfg.WebDir != "/web" || !cfg.HTTPS || cfg.LogLevel != slog.LevelInfo || cfg.ShutdownTimeout != 20*time.Second {
		t.Errorf("defaults = %+v", cfg)
	}

	custom, err := config.WebFromEnvironment(map[string]string{
		"HTTP_ADDR":             ":9090",
		"WEB_DIR":               "/srv/app",
		"WEB_HTTPS":             "false",
		"LOG_LEVEL":             "warn",
		"HTTP_SHUTDOWN_TIMEOUT": "5s",
	})
	if err != nil {
		t.Fatalf("WebFromEnvironment(custom): %v", err)
	}
	if custom.HTTPAddr != ":9090" || custom.WebDir != "/srv/app" || custom.HTTPS || custom.LogLevel != slog.LevelWarn || custom.ShutdownTimeout != 5*time.Second {
		t.Errorf("custom = %+v", custom)
	}

	for name, env := range map[string]map[string]string{
		"empty web dir":         {"WEB_DIR": ""},
		"whitespace web dir":    {"WEB_DIR": "   "},
		"zero shutdown timeout": {"HTTP_SHUTDOWN_TIMEOUT": "0s"},
		"bad log level":         {"LOG_LEVEL": "loud"},
	} {
		if _, err := config.WebFromEnvironment(env); err == nil {
			t.Errorf("%s: expected error", name)
		}
	}
}

func TestHardeningValidationRules(t *testing.T) {
	t.Parallel()

	// Unverified TLS on non-loopback Postgres/Valkey under HTTPS must fail unless opted out.
	for name, overrides := range map[string]map[string]string{
		"postgres sslmode=disable under https": {
			"DATABASE_URL": "postgres://app:pw@db.internal:5432/garrison?sslmode=disable",
		},
		"postgres sslmode=require under https": {
			"DATABASE_URL": "postgres://app:pw@db.internal:5432/garrison?sslmode=require",
		},
		"valkey redis:// on remote host under https": {
			"VALKEY_URL": "redis://app:pw@valkey.internal:6379/0",
		},
		"cors wildcard": {
			"CORS_ALLOWED_ORIGINS": "*",
		},
		"cors userinfo": {
			"CORS_ALLOWED_ORIGINS": "https://user:pass@app.example.com",
		},
		"cors non-loopback http": {
			"CORS_ALLOWED_ORIGINS": "http://app.example.com",
		},
		"public base url userinfo": {
			"PUBLIC_BASE_URL": "https://user:pass@api.example.com",
		},
		"non-loopback debug addr under https": {
			"DEBUG_ADDR": "0.0.0.0:6060",
		},
		"invalid dsn key chars": {
			"DIAGNOSTICS_ERRORS_DSN": "https://not!hex@errors.example.com/1",
		},
	} {
		if _, err := config.FromEnvironment(with(overrides)); err == nil {
			t.Errorf("%s: expected validation error", name)
		}
	}

	// Explicit opt-out allows plaintext Postgres/Valkey on cluster-internal hosts.
	if _, err := config.FromEnvironment(with(map[string]string{
		"DATABASE_URL":                 "postgres://app:pw@db.internal:5432/garrison?sslmode=disable",
		"VALKEY_URL":                   "redis://app:pw@valkey.internal:6379/0",
		"ALLOW_INSECURE_DATASTORE_TLS": "true",
	})); err != nil {
		t.Errorf("explicit insecure TLS opt-out must succeed: %v", err)
	}

	// IPv4-mapped IPv6 CIDR in TRUSTED_PROXY_CIDRS is normalized to IPv4.
	cfg, err := config.FromEnvironment(with(map[string]string{
		"TRUSTED_PROXY_CIDRS": "::ffff:10.0.0.0/104",
	}))
	if err != nil {
		t.Fatalf("TRUSTED_PROXY_CIDRS: %v", err)
	}
	proxies := cfg.TrustedProxies()
	if len(proxies) != 1 || proxies[0] != netip.MustParsePrefix("10.0.0.0/8") {
		t.Errorf("TrustedProxies = %v, want [10.0.0.0/8]", proxies)
	}

	// Containerized local/e2e stacks may opt into non-loopback DEBUG_ADDR under http.
	if _, err := config.FromEnvironment(with(map[string]string{
		"PUBLIC_BASE_URL":               "http://localhost:18080",
		"DEBUG_ADDR":                    ":6060",
		"ALLOW_NON_LOOPBACK_DEBUG_ADDR": "true",
	})); err != nil {
		t.Fatalf("non-loopback DEBUG_ADDR with http opt-in: %v", err)
	}
}

// Architecture check: no secret.Value environment variable may appear in the Kubernetes ConfigMap.
func TestNoSecretsInKubernetesConfigMap(t *testing.T) {
	t.Parallel()

	raw, err := os.ReadFile(filepath.Join("..", "..", "..", "..", "deploy", "k8s", "backend", "configmap.yaml"))
	if err != nil {
		t.Fatalf("read configmap.yaml: %v", err)
	}
	content := string(raw)

	var collect func(reflect.Type)
	var secretKeys []string
	secretType := reflect.TypeFor[secret.Value]()
	collect = func(typ reflect.Type) {
		for field := range typ.Fields() {
			if field.Type == secretType {
				if tag, ok := field.Tag.Lookup("env"); ok {
					key, _, _ := strings.Cut(tag, ",")
					secretKeys = append(secretKeys, key)
				}
				continue
			}
			if field.Type.Kind() == reflect.Struct {
				collect(field.Type)
			}
		}
	}
	collect(reflect.TypeFor[config.Config]())
	collect(reflect.TypeFor[config.Migrate]())
	if len(secretKeys) == 0 {
		t.Fatal("expected at least one secret.Value field in config structs")
	}
	for _, key := range secretKeys {
		if strings.Contains(content, key+":") {
			t.Errorf("secret env var %s must not appear in deploy/k8s/backend/configmap.yaml", key)
		}
	}
}
