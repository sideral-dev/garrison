// Package config parses and validates every setting of the service.
// Settings come from environment variables only and are read once, at startup.
package config

import (
	"cmp"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/netip"
	"net/url"
	"os"
	"reflect"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/caarlos0/env/v11"

	"github.com/sideral-dev/garrison/backend/internal/platform/ratelimit"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
)

// Config is the full configuration. The doc tag feeds the generated .env.example.
type Config struct {
	HTTPAddr                  string        `env:"HTTP_ADDR"            envDefault:":8080" doc:"Listen address of the API."`
	DebugAddr                 string        `env:"DEBUG_ADDR"                              doc:"Listen address for pprof, for example 127.0.0.1:6060. Empty turns it off. Never expose it."`
	AllowNonLoopbackDebugAddr bool          `env:"ALLOW_NON_LOOPBACK_DEBUG_ADDR" envDefault:"false" doc:"Allows DEBUG_ADDR on a non-loopback address when PUBLIC_BASE_URL uses http (for containerized local/e2e port forwarding). Never allowed under https."`
	LogLevel                  slog.Level    `env:"LOG_LEVEL"            envDefault:"info"  doc:"debug, info, warn or error."`
	PublicBaseURL             url.URL       `env:"PUBLIC_BASE_URL,required"                doc:"External URL of the API, without a path. Used for OIDC redirects and HTTPS security headers."`
	CORSAllowedOrigins        []string      `env:"CORS_ALLOWED_ORIGINS"                    doc:"Comma-separated origins the web app is served from, for example https://app.example.com. The app on other platforms sends no origin."`
	TrustedProxyCIDRs         []string      `env:"TRUSTED_PROXY_CIDRS"                     doc:"Comma-separated CIDRs of proxies whose X-Forwarded-For header is trusted. Empty trusts none."`
	RequestTimeout            time.Duration `env:"HTTP_REQUEST_TIMEOUT" envDefault:"15s"   doc:"Deadline of one request, passed on to Postgres and Valkey calls."`
	ShutdownTimeout           time.Duration `env:"HTTP_SHUTDOWN_TIMEOUT" envDefault:"20s"  doc:"How long in-flight requests get to finish after SIGTERM."`
	WebDir                    string        `env:"WEB_DIR"                                 doc:"Folder with the release web build of the app (make -C frontend build-web). The API then answers GET and HEAD requests outside /v1/, /healthz and /readyz from it, so the app and the API share one origin. Empty serves no files."`

	DatabaseURL               secret.Value `env:"DATABASE_URL,required"                     doc:"Postgres URL of the application role, for example postgres://user:pass@host:5432/db?sslmode=verify-full."`
	DatabaseMaxConns          int32        `env:"DATABASE_MAX_CONNS" envDefault:"10"        doc:"Upper bound of the Postgres connection pool."`
	ValkeyURL                 secret.Value `env:"VALKEY_URL,required"                       doc:"Valkey URL, for example rediss://user:pass@host:6379/0 (the redis and rediss schemes are the wire protocol names)."`
	AllowInsecureDatastoreTLS bool         `env:"ALLOW_INSECURE_DATASTORE_TLS" envDefault:"false" doc:"Allows Postgres without verify-ca/verify-full or plaintext redis:// on non-loopback hosts when PUBLIC_BASE_URL is https. Only for trusted private networks."`

	AuthPasswordEnabled        bool         `env:"AUTH_PASSWORD_ENABLED"         envDefault:"false" doc:"Turns username and password sign-in on. At least one of AUTH_PASSWORD_ENABLED and AUTH_OIDC_ENABLED must be true."`
	AuthPasswordSignupEnabled  bool         `env:"AUTH_PASSWORD_SIGNUP_ENABLED"  envDefault:"false" doc:"Lets visitors create their own account. Needs AUTH_PASSWORD_ENABLED."`
	AuthBootstrapAdminUsername string       `env:"AUTH_BOOTSTRAP_ADMIN_USERNAME"                    doc:"Creates this admin account at startup when there are no users yet. Needs AUTH_PASSWORD_ENABLED."`
	AuthBootstrapAdminPassword secret.Value `env:"AUTH_BOOTSTRAP_ADMIN_PASSWORD"                    doc:"Password of the bootstrap admin, at least 12 characters."`

	AuthOIDCEnabled          bool         `env:"AUTH_OIDC_ENABLED"   envDefault:"false"                doc:"Turns sign-in through an OIDC provider on."`
	OIDCIssuerURL            string       `env:"OIDC_ISSUER_URL"                                       doc:"Issuer URL of the OIDC provider, exactly as in its discovery document."`
	OIDCClientID             string       `env:"OIDC_CLIENT_ID"                                        doc:"Client ID registered at the provider. Redirect URI to register: <PUBLIC_BASE_URL>/v1/auth/oidc/callback."`
	OIDCClientSecret         secret.Value `env:"OIDC_CLIENT_SECRET"                                    doc:"Client secret registered at the provider."`
	OIDCScopes               []string     `env:"OIDC_SCOPES"                 envDefault:"openid,profile,email"    doc:"Comma-separated scopes to request. Must include openid."`
	OIDCAutoProvision        bool         `env:"OIDC_AUTO_PROVISION"         envDefault:"true"                    doc:"Creates an account the first time someone signs in through the provider. When false, unknown identities are refused."`
	OIDCCACertFile           string       `env:"OIDC_CA_CERT_FILE"                                                doc:"PEM file with an extra certificate authority to trust when calling the provider. For private or local providers."`
	OIDCNativeRedirectScheme string       `env:"OIDC_NATIVE_REDIRECT_SCHEME" envDefault:"dev.sideral.garrison"    doc:"Lowercase reverse-domain URI scheme (RFC 8252 section 7.1) the API redirects native Android, iOS and macOS clients to after OIDC sign-in, as <scheme>:/auth/callback."`

	SessionIdleTTL     time.Duration `env:"SESSION_IDLE_TTL"     envDefault:"168h" doc:"A session ends after this long without a request."`
	SessionAbsoluteTTL time.Duration `env:"SESSION_ABSOLUTE_TTL" envDefault:"720h" doc:"A session ends this long after sign-in, whatever the activity."`

	RateLimitLogin ratelimit.Limit `env:"RATE_LIMIT_LOGIN" envDefault:"10/1m"  doc:"Sign-in attempts allowed per address and per username, as <count>/<window>."`
	RateLimitAPI   ratelimit.Limit `env:"RATE_LIMIT_API"   envDefault:"300/1m" doc:"Requests allowed per user, or per address when signed out, as <count>/<window>."`

	DiagnosticsTracesURL string       `env:"DIAGNOSTICS_TRACES_URL" doc:"OTLP/HTTP traces endpoint that the app's spans are relayed to once a user opted in, for example http://collector:4318/v1/traces. Empty turns the relay of traces off."`
	DiagnosticsErrorsDSN secret.Value `env:"DIAGNOSTICS_ERRORS_DSN" doc:"DSN of the GlitchTip (or Sentry) project that the app's error reports are relayed to once a user opted in, for example https://<key>@glitchtip.example.com/1. Empty turns the relay of error reports off. The DSN stays on the server; the app never sees it."`

	// Telemetry is derived from the standard OTEL_* variables, which the OpenTelemetry
	// SDK reads itself (endpoint, headers, sampler, resource attributes).
	Telemetry TelemetryExport
}

// Migrate is the configuration of "api migrate". It is separate from Config so the
// migration job needs, and gets, nothing but its own database credentials.
type Migrate struct {
	LogLevel                  slog.Level   `env:"LOG_LEVEL"                     envDefault:"info"  doc:"debug, info, warn or error."`
	DatabaseMigrateURL        secret.Value `env:"DATABASE_MIGRATE_URL,required"                    doc:"Postgres URL of the migration role, which owns the schema. Used only by 'api migrate'."`
	AllowInsecureDatastoreTLS bool         `env:"ALLOW_INSECURE_DATASTORE_TLS"  envDefault:"false" doc:"Allows migrations without verified TLS (verify-ca or verify-full) on non-loopback Postgres hosts."`
}

// LoadMigrate reads the migration configuration from the process environment.
func LoadMigrate() (Migrate, error) {
	return MigrateFromEnvironment(processEnvironment())
}

// MigrateFromEnvironment reads the migration configuration from the given variables.
func MigrateFromEnvironment(environment map[string]string) (Migrate, error) {
	var cfg Migrate
	if err := env.ParseWithOptions(&cfg, env.Options{Environment: environment}); err != nil {
		return Migrate{}, fmt.Errorf("config: %w", describeParseError[Migrate](err))
	}
	if err := validatePostgresURL("DATABASE_MIGRATE_URL", cfg.DatabaseMigrateURL, !cfg.AllowInsecureDatastoreTLS); err != nil {
		return Migrate{}, fmt.Errorf("config: %w", err)
	}
	return cfg, nil
}

// Probe is the configuration of "api healthcheck" and "web healthcheck", the containers'
// own probes. It is separate from Config so a probe needs, and reads, nothing but the
// listen address.
type Probe struct {
	HTTPAddr string `env:"HTTP_ADDR" envDefault:":8080"`
}

// LoadProbe reads the probe configuration from the process environment.
func LoadProbe() (Probe, error) {
	return ProbeFromEnvironment(processEnvironment())
}

// ProbeFromEnvironment reads the probe configuration from the given variables.
func ProbeFromEnvironment(environment map[string]string) (Probe, error) {
	var cfg Probe
	if err := env.ParseWithOptions(&cfg, env.Options{Environment: environment}); err != nil {
		return Probe{}, fmt.Errorf("config: %w", describeParseError[Probe](err))
	}
	return cfg, nil
}

// ReadinessURL is the URL of the API server's readiness endpoint on the loopback interface.
// Only a port number (and IPv6 loopback family, if explicitly bound) reaches it, so the
// probe cannot be pointed at another host or path.
func (p Probe) ReadinessURL() (string, error) {
	return p.probeURL("/readyz")
}

// HealthURL is the URL of the server's liveness endpoint on the loopback interface.
func (p Probe) HealthURL() (string, error) {
	return p.probeURL("/healthz")
}

func (p Probe) probeURL(endpoint string) (string, error) {
	host, port, err := net.SplitHostPort(p.HTTPAddr)
	if err != nil {
		return "", fmt.Errorf("config: HTTP_ADDR: %w", err)
	}
	number, err := strconv.ParseUint(port, 10, 16)
	if err != nil || number == 0 {
		return "", fmt.Errorf("config: HTTP_ADDR: port %q is not a number from 1 to 65535", port)
	}
	probeHost := "127.0.0.1"
	if addr, err := netip.ParseAddr(host); err == nil && addr.Is6() && addr.IsLoopback() {
		probeHost = "::1"
	}
	return "http://" + net.JoinHostPort(probeHost, strconv.FormatUint(number, 10)) + endpoint, nil
}

// Web is the configuration of the standalone static web server (cmd/web).
type Web struct {
	HTTPAddr        string        `env:"HTTP_ADDR"             envDefault:":8080" doc:"Listen address of the web server."`
	LogLevel        slog.Level    `env:"LOG_LEVEL"             envDefault:"info"  doc:"debug, info, warn or error."`
	WebDir          string        `env:"WEB_DIR"               envDefault:"/web"  doc:"Folder with the release web build of the app."`
	HTTPS           bool          `env:"WEB_HTTPS"             envDefault:"true"  doc:"Whether the site is served over HTTPS (controls Strict-Transport-Security)."`
	ShutdownTimeout time.Duration `env:"HTTP_SHUTDOWN_TIMEOUT" envDefault:"20s"   doc:"How long in-flight requests get to finish after SIGTERM."`
}

// LoadWeb reads the web server configuration from the process environment.
func LoadWeb() (Web, error) {
	return WebFromEnvironment(processEnvironment())
}

// WebFromEnvironment reads and validates the web server configuration from environment.
func WebFromEnvironment(environment map[string]string) (Web, error) {
	var cfg Web
	if err := env.ParseWithOptions(&cfg, env.Options{Environment: environment}); err != nil {
		return Web{}, fmt.Errorf("config: %w", describeParseError[Web](err))
	}
	var problems []error
	if raw, set := environment["WEB_DIR"]; (set && strings.TrimSpace(raw) == "") || strings.TrimSpace(cfg.WebDir) == "" {
		problems = append(problems, errors.New("WEB_DIR must not be empty"))
	}
	if cfg.ShutdownTimeout <= 0 {
		problems = append(problems, errors.New("HTTP_SHUTDOWN_TIMEOUT must be positive"))
	}
	if len(problems) > 0 {
		return Web{}, fmt.Errorf("config: %w", errors.Join(problems...))
	}
	return cfg, nil
}

// TelemetryExport says which signals are exported over OTLP.
type TelemetryExport struct {
	Traces  bool
	Metrics bool
	Logs    bool
}

// minPasswordLength and maxPasswordLength match SignupRequest.password in the API contract.
const (
	minPasswordLength = 12
	maxPasswordLength = 256
)

// dsnPublicKey matches the public key portion of a Sentry/GlitchTip DSN so it cannot
// smuggle commas, spaces or control characters into X-Sentry-Auth.
var dsnPublicKey = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)

// bootstrapUsername is the stored form of a username (see the users table).
var bootstrapUsername = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]{2,31}$`)

// maxNativeRedirectSchemeLength bounds OIDC_NATIVE_REDIRECT_SCHEME to a DNS name length.
const maxNativeRedirectSchemeLength = 253

// nativeRedirectScheme matches a lowercase reverse-domain URI scheme (RFC 8252 section 7.1,
// RFC 3986 section 3.1): at least two dot-separated labels starting with a letter. This
// rejects web and dangerous schemes (http, https, javascript, data, file) and any
// characters that could inject a host, path, query, fragment or header newline.
var nativeRedirectScheme = regexp.MustCompile(`^[a-z][a-z0-9-]*(\.[a-z0-9-]+)+$`)

// Load reads the configuration from the process environment and validates it.
func Load() (Config, error) {
	return FromEnvironment(processEnvironment())
}

// FromEnvironment reads the configuration from the given variables and validates it.
func FromEnvironment(environment map[string]string) (Config, error) {
	var cfg Config
	if err := env.ParseWithOptions(&cfg, env.Options{Environment: environment}); err != nil {
		return Config{}, fmt.Errorf("config: %w", describeParseError[Config](err))
	}
	if err := cfg.validate(environment); err != nil {
		return Config{}, fmt.Errorf("config: %w", err)
	}
	cfg.Telemetry = TelemetryExport{
		Traces:  exportEnabled(environment, "TRACES"),
		Metrics: exportEnabled(environment, "METRICS"),
		Logs:    exportEnabled(environment, "LOGS"),
	}
	return cfg, nil
}

// exportEnabled follows the OpenTelemetry environment variable specification: a signal is
// exported when an endpoint is set for it, unless the SDK or that exporter is switched off.
func exportEnabled(environment map[string]string, signal string) bool {
	if strings.EqualFold(environment["OTEL_SDK_DISABLED"], "true") {
		return false
	}
	if environment["OTEL_"+signal+"_EXPORTER"] == "none" {
		return false
	}
	return environment["OTEL_EXPORTER_OTLP_ENDPOINT"] != "" ||
		environment["OTEL_EXPORTER_OTLP_"+signal+"_ENDPOINT"] != ""
}

// TrustedProxies returns the parsed TRUSTED_PROXY_CIDRS. Call after validation.
func (c Config) TrustedProxies() []netip.Prefix {
	prefixes := make([]netip.Prefix, 0, len(c.TrustedProxyCIDRs))
	for _, raw := range c.TrustedProxyCIDRs {
		prefix, err := netip.ParsePrefix(raw)
		if err != nil {
			continue
		}
		if prefix.Addr().Is4In6() && prefix.Bits() >= 96 {
			prefix = netip.PrefixFrom(prefix.Addr().Unmap(), prefix.Bits()-96)
		}
		prefixes = append(prefixes, prefix)
	}
	return prefixes
}

// ServedOverHTTPS reports whether the API is served over HTTPS.
func (c Config) ServedOverHTTPS() bool {
	return c.PublicBaseURL.Scheme == "https"
}

// DiagnosticsAvailable reports whether the API relays at least one kind of the app's
// diagnostics: traces, error reports or both.
func (c Config) DiagnosticsAvailable() bool {
	_, errorsOK := c.ErrorsTarget()
	return c.DiagnosticsTracesURL != "" || errorsOK
}

// ErrorsTarget is DIAGNOSTICS_ERRORS_DSN taken apart: where the relay posts the app's
// error reports and what it authenticates with.
type ErrorsTarget struct {
	// EnvelopeURL is the envelope endpoint of the DSN's project:
	// <scheme>://<host>[<path prefix>]/api/<project>/envelope/. It holds no credential.
	EnvelopeURL string
	// Key is the public key of the DSN.
	Key secret.Value
	// DSN is the whole DSN.
	DSN secret.Value
}

// ErrorsTarget returns the parsed DIAGNOSTICS_ERRORS_DSN and whether one is set.
// Call after validation.
func (c Config) ErrorsTarget() (ErrorsTarget, bool) {
	if c.DiagnosticsErrorsDSN.IsZero() {
		return ErrorsTarget{}, false
	}
	target, err := parseErrorsDSN(c.DiagnosticsErrorsDSN)
	return target, err == nil
}

// parseErrorsDSN reads a DSN as the Sentry SDKs do: <scheme>://<key>[:<secret>]@<host>
// [<path prefix>]/<project>. Its errors never quote the DSN, which holds the key.
func parseErrorsDSN(dsn secret.Value) (ErrorsTarget, error) {
	parsed, err := url.Parse(dsn.Reveal())
	if err != nil {
		return ErrorsTarget{}, errors.New("is not a URL")
	}
	prefix, project, _ := strings.CutLast(parsed.Path, "/")
	switch {
	case parsed.Scheme != "http" && parsed.Scheme != "https":
		return ErrorsTarget{}, errors.New("must start with http:// or https://")
	case parsed.Host == "":
		return ErrorsTarget{}, errors.New("must have a host")
	case parsed.User.Username() == "":
		return ErrorsTarget{}, errors.New("must carry the project's public key: <scheme>://<key>@<host>/<project>")
	case !dsnPublicKey.MatchString(parsed.User.Username()):
		return ErrorsTarget{}, errors.New("has an invalid project public key")
	case project == "":
		return ErrorsTarget{}, errors.New("must end in the project ID: <scheme>://<key>@<host>/<project>")
	case parsed.RawQuery != "" || parsed.Fragment != "":
		return ErrorsTarget{}, errors.New("must not have a query or fragment")
	}
	endpoint := url.URL{Scheme: parsed.Scheme, Host: parsed.Host, Path: prefix + "/api/" + project + "/envelope/"}
	return ErrorsTarget{
		EnvelopeURL: endpoint.String(),
		Key:         secret.New(parsed.User.Username()),
		DSN:         dsn,
	}, nil
}

func (c Config) validate(environment map[string]string) error {
	var problems []error
	fail := func(format string, args ...any) {
		problems = append(problems, fmt.Errorf(format, args...))
	}

	base := c.PublicBaseURL
	switch {
	case base.Scheme != "http" && base.Scheme != "https":
		fail("PUBLIC_BASE_URL must start with http:// or https://")
	case base.Host == "":
		fail("PUBLIC_BASE_URL must have a host")
	case base.User != nil:
		fail("PUBLIC_BASE_URL must not carry credentials")
	case strings.Trim(base.Path, "/") != "" || base.RawQuery != "" || base.Fragment != "":
		fail("PUBLIC_BASE_URL must not have a path, query or fragment")
	case base.Scheme == "http" && !isLoopbackHost(base.Hostname()):
		fail("PUBLIC_BASE_URL must use https unless the host is localhost")
	}

	if c.DebugAddr != "" {
		host, port, err := net.SplitHostPort(c.DebugAddr)
		portNum, portErr := strconv.ParseUint(port, 10, 16)
		switch {
		case err != nil || portErr != nil || portNum == 0:
			fail("DEBUG_ADDR must be host:port with a port from 1 to 65535")
		case base.Scheme == "https" && !isLoopbackHost(host):
			fail("DEBUG_ADDR must bind to a loopback address when PUBLIC_BASE_URL uses https")
		case !isLoopbackHost(host) && !c.AllowNonLoopbackDebugAddr:
			fail("DEBUG_ADDR must bind to a loopback address unless ALLOW_NON_LOOPBACK_DEBUG_ADDR=true with an http PUBLIC_BASE_URL")
		}
	}

	for _, origin := range c.CORSAllowedOrigins {
		parsed, err := url.Parse(origin)
		if err != nil {
			fail("CORS_ALLOWED_ORIGINS: %q is not an origin (scheme://host[:port], no wildcard, no path, no trailing slash)", origin)
			continue
		}
		invalidOrigin := parsed.Scheme == "" || parsed.Host == "" || parsed.User != nil ||
			origin != parsed.Scheme+"://"+parsed.Host ||
			strings.ContainsAny(origin, "* \t\r\n")
		switch {
		case invalidOrigin:
			fail("CORS_ALLOWED_ORIGINS: %q is not an origin (scheme://host[:port], no wildcard, no path, no trailing slash)", origin)
		case base.Scheme == "https" && parsed.Scheme == "http" && !isLoopbackHost(parsed.Hostname()):
			fail("CORS_ALLOWED_ORIGINS: %q must use https when PUBLIC_BASE_URL uses https", origin)
		}
	}

	for _, raw := range c.TrustedProxyCIDRs {
		if _, err := netip.ParsePrefix(raw); err != nil {
			fail("TRUSTED_PROXY_CIDRS: %q is not a CIDR", raw)
		}
	}

	if c.RequestTimeout <= 0 {
		fail("HTTP_REQUEST_TIMEOUT must be positive")
	}
	if c.ShutdownTimeout <= 0 {
		fail("HTTP_SHUTDOWN_TIMEOUT must be positive")
	}
	if c.DatabaseMaxConns < 1 {
		fail("DATABASE_MAX_CONNS must be at least 1")
	}
	if err := validatePostgresURL("DATABASE_URL", c.DatabaseURL, base.Scheme == "https" && !c.AllowInsecureDatastoreTLS); err != nil {
		problems = append(problems, err)
	}
	if err := validateValkeyURL("VALKEY_URL", c.ValkeyURL, base.Scheme == "https" && !c.AllowInsecureDatastoreTLS); err != nil {
		problems = append(problems, err)
	}

	if !c.AuthPasswordEnabled && !c.AuthOIDCEnabled {
		fail("no sign-in method: set AUTH_PASSWORD_ENABLED or AUTH_OIDC_ENABLED to true")
	}
	if c.AuthPasswordSignupEnabled && !c.AuthPasswordEnabled {
		fail("AUTH_PASSWORD_SIGNUP_ENABLED needs AUTH_PASSWORD_ENABLED")
	}
	if c.AuthBootstrapAdminUsername != "" {
		if !c.AuthPasswordEnabled {
			fail("AUTH_BOOTSTRAP_ADMIN_USERNAME needs AUTH_PASSWORD_ENABLED")
		}
		if !bootstrapUsername.MatchString(c.AuthBootstrapAdminUsername) {
			fail("AUTH_BOOTSTRAP_ADMIN_USERNAME must be 3 to 32 characters: lower-case letters, digits, dot, dash or underscore")
		}
		pwLen := utf8.RuneCountInString(c.AuthBootstrapAdminPassword.Reveal())
		if pwLen < minPasswordLength || pwLen > maxPasswordLength {
			fail("AUTH_BOOTSTRAP_ADMIN_PASSWORD must have between %d and %d characters", minPasswordLength, maxPasswordLength)
		}
	} else if !c.AuthBootstrapAdminPassword.IsZero() {
		fail("AUTH_BOOTSTRAP_ADMIN_PASSWORD is set without AUTH_BOOTSTRAP_ADMIN_USERNAME")
	}

	if c.AuthOIDCEnabled {
		issuer, err := url.Parse(c.OIDCIssuerURL)
		switch {
		case c.OIDCIssuerURL == "":
			fail("AUTH_OIDC_ENABLED needs OIDC_ISSUER_URL")
		case err != nil || issuer.Host == "":
			fail("OIDC_ISSUER_URL is not a URL")
		case issuer.User != nil:
			fail("OIDC_ISSUER_URL must not carry credentials")
		case issuer.Scheme != "https" && (issuer.Scheme != "http" || !isLoopbackHost(issuer.Hostname())):
			fail("OIDC_ISSUER_URL must use https unless the host is localhost")
		}
		if c.OIDCClientID == "" {
			fail("AUTH_OIDC_ENABLED needs OIDC_CLIENT_ID")
		}
		if c.OIDCClientSecret.IsZero() {
			fail("AUTH_OIDC_ENABLED needs OIDC_CLIENT_SECRET")
		}
		if !slices.Contains(c.OIDCScopes, "openid") {
			fail("OIDC_SCOPES must include openid")
		}
	}
	if raw, set := environment["OIDC_NATIVE_REDIRECT_SCHEME"]; (set && raw == "") ||
		len(c.OIDCNativeRedirectScheme) > maxNativeRedirectSchemeLength ||
		!nativeRedirectScheme.MatchString(c.OIDCNativeRedirectScheme) {
		fail("OIDC_NATIVE_REDIRECT_SCHEME must be a lowercase reverse-domain URI scheme (for example dev.sideral.garrison)")
	}

	if c.SessionIdleTTL < time.Minute {
		fail("SESSION_IDLE_TTL must be at least 1m")
	}
	if c.SessionAbsoluteTTL < c.SessionIdleTTL {
		fail("SESSION_ABSOLUTE_TTL must not be shorter than SESSION_IDLE_TTL")
	}

	if c.DiagnosticsTracesURL != "" {
		target, err := url.Parse(c.DiagnosticsTracesURL)
		switch {
		case err != nil || target.Host == "" || (target.Scheme != "http" && target.Scheme != "https"):
			fail("DIAGNOSTICS_TRACES_URL is not an http:// or https:// URL")
		case target.User != nil:
			fail("DIAGNOSTICS_TRACES_URL must not carry credentials")
		case target.Fragment != "":
			fail("DIAGNOSTICS_TRACES_URL must not have a fragment")
		}
	}
	if !c.DiagnosticsErrorsDSN.IsZero() {
		if _, err := parseErrorsDSN(c.DiagnosticsErrorsDSN); err != nil {
			fail("DIAGNOSTICS_ERRORS_DSN %w", err)
		}
	}

	// Telemetry is exported over OTLP/HTTP only; the OTLP gRPC exporters are not linked in.
	for _, name := range []string{
		"OTEL_EXPORTER_OTLP_PROTOCOL",
		"OTEL_EXPORTER_OTLP_TRACES_PROTOCOL",
		"OTEL_EXPORTER_OTLP_METRICS_PROTOCOL",
		"OTEL_EXPORTER_OTLP_LOGS_PROTOCOL",
	} {
		if value := environment[name]; value != "" && value != "http/protobuf" {
			fail("%s=%q is not supported: use http/protobuf (collector port 4318)", name, value)
		}
	}

	return errors.Join(problems...)
}

// describeParseError rewrites the parser's errors so each one names the environment
// variable, which is what an operator sets, instead of the Go field.
func describeParseError[T any](err error) error {
	aggregate, ok := errors.AsType[env.AggregateError](err)
	if !ok {
		return err
	}
	problems := make([]error, 0, len(aggregate.Errors))
	for _, inner := range aggregate.Errors {
		parseErr, isParseErr := errors.AsType[env.ParseError](inner)
		notSet, isNotSet := errors.AsType[env.VarIsNotSetError](inner)
		switch {
		case isParseErr:
			problems = append(problems, fmt.Errorf("%s: %w", variableName[T](parseErr.Name), parseErr.Err))
		case isNotSet:
			problems = append(problems, fmt.Errorf("%s is required", notSet.Key))
		default:
			problems = append(problems, inner)
		}
	}
	return errors.Join(problems...)
}

// variableName returns the environment variable that fills the given field of T.
func variableName[T any](fieldName string) string {
	field, found := reflect.TypeFor[T]().FieldByName(fieldName)
	if !found {
		return fieldName
	}
	name, _, _ := strings.Cut(field.Tag.Get("env"), ",")
	return cmp.Or(name, fieldName)
}

func isLoopbackHost(host string) bool {
	if host == "localhost" || strings.HasSuffix(host, ".localhost") {
		return true
	}
	addr, err := netip.ParseAddr(host)
	return err == nil && addr.IsLoopback()
}

// validatePostgresURL checks that raw is a valid Postgres URL and, when requireTLS is
// true and any target host (including ?host= query overrides) is non-loopback, requires
// verified TLS (sslmode=verify-ca, verify-full, or sslrootcert=system). Errors never
// quote the URL.
func validatePostgresURL(name string, raw secret.Value, requireTLS bool) error {
	if raw.IsZero() {
		return fmt.Errorf("%s must not be empty", name)
	}
	parsed, err := url.Parse(raw.Reveal())
	if err != nil || (parsed.Scheme != "postgres" && parsed.Scheme != "postgresql") || parsed.Host == "" {
		return fmt.Errorf("%s must be a postgres:// or postgresql:// URL", name)
	}
	query := parsed.Query()
	if !requireTLS || postgresTargetsLocalOnly(parsed.Hostname(), query["host"]) {
		return nil
	}
	sslmode := query.Get("sslmode")
	if sslmode == "verify-ca" || sslmode == "verify-full" || query.Get("sslrootcert") == "system" {
		return nil
	}
	return fmt.Errorf("%s must use sslmode=verify-full or verify-ca on non-loopback hosts (or set ALLOW_INSECURE_DATASTORE_TLS=true)", name)
}

func postgresTargetsLocalOnly(primary string, hostOverrides []string) bool {
	if !isLoopbackHost(primary) {
		return false
	}
	for _, raw := range hostOverrides {
		for candidate := range strings.SplitSeq(raw, ",") {
			candidate = strings.TrimSpace(candidate)
			if candidate == "" || strings.HasPrefix(candidate, "/") {
				continue
			}
			if !isLoopbackHost(candidate) {
				return false
			}
		}
	}
	return true
}

// validateValkeyURL checks that raw is a valid Valkey URL and, when requireTLS is true
// and any target host (including ?addr= query overrides) is non-loopback, requires
// rediss:// without ?skip_verify. Errors never quote the URL.
func validateValkeyURL(name string, raw secret.Value, requireTLS bool) error {
	if raw.IsZero() {
		return fmt.Errorf("%s must not be empty", name)
	}
	parsed, err := url.Parse(raw.Reveal())
	if err != nil || (parsed.Scheme != "redis" && parsed.Scheme != "rediss") || parsed.Host == "" {
		return fmt.Errorf("%s must be a redis:// or rediss:// URL", name)
	}
	query := parsed.Query()
	if !requireTLS || valkeyTargetsLoopbackOnly(parsed.Hostname(), query["addr"]) {
		return nil
	}
	if parsed.Scheme != "rediss" {
		return fmt.Errorf("%s must use rediss:// on non-loopback hosts (or set ALLOW_INSECURE_DATASTORE_TLS=true)", name)
	}
	if query.Has("skip_verify") {
		for _, value := range query["skip_verify"] {
			skip, parseErr := strconv.ParseBool(value)
			if value == "" || parseErr != nil || skip {
				return fmt.Errorf("%s must not disable TLS verification with skip_verify on non-loopback hosts (or set ALLOW_INSECURE_DATASTORE_TLS=true)", name)
			}
		}
	}
	return nil
}

func valkeyTargetsLoopbackOnly(primary string, extraAddrs []string) bool {
	if !isLoopbackHost(primary) {
		return false
	}
	for _, addr := range extraAddrs {
		host, _, err := net.SplitHostPort(addr)
		if err != nil {
			host = strings.TrimSuffix(strings.TrimPrefix(addr, "["), "]")
		}
		if host != "" && !isLoopbackHost(host) {
			return false
		}
	}
	return true
}

// processEnvironment is the one place that reads the process environment.
func processEnvironment() map[string]string {
	return envMap(os.Environ()) //nolint:forbidigo // the one place that reads the environment
}

func envMap(environ []string) map[string]string {
	result := make(map[string]string, len(environ))
	for _, entry := range environ {
		if key, value, found := strings.Cut(entry, "="); found {
			result[key] = value
		}
	}
	return result
}
