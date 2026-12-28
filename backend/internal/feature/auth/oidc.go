package auth

import (
	"cmp"
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json/v2"
	"errors"
	"fmt"
	"log/slog"
	"maps"
	"net"
	"net/http"
	"net/mail"
	"net/netip"
	"net/url"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
	"uuid"

	"github.com/coreos/go-oidc/v3/oidc"
	valkeygo "github.com/valkey-io/valkey-go"
	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"
	"golang.org/x/oauth2"

	"github.com/sideral-dev/garrison/backend/internal/feature/user"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/coalesce"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
	"github.com/sideral-dev/garrison/backend/internal/platform/tlsconfig"
	"github.com/sideral-dev/garrison/backend/internal/platform/valkey"
)

const (
	// defaultNativeRedirectScheme is the default custom URI scheme where the app receives
	// the one-time code on Android, iOS and macOS when OIDCSettings.NativeRedirectScheme is
	// unset (RFC 8252, section 7.1: reverse-domain form).
	defaultNativeRedirectScheme = "dev.sideral.garrison"

	// The app on Linux and Windows listens on the loopback interface instead (RFC 8252,
	// section 7.3), on a port it picks per attempt. The address is the literal one, never
	// "localhost", which a resolver could point elsewhere, and the port is the only part
	// of it that a request decides.
	loopbackHost = "127.0.0.1"
	callbackPath = "/auth/callback"
	// The range of `loopbackPort` in the API contract: no privileged port.
	minLoopbackPort = 1024
	maxLoopbackPort = 65535

	// stateTTL is how long a user has to finish signing in at the provider.
	stateTTL = 10 * time.Minute
	// exchangeTTL is how long the one-time code from the redirect stays valid.
	exchangeTTL = time.Minute
	// discoveryTimeout bounds one coalesced OIDC discovery fetch.
	discoveryTimeout = 10 * time.Second

	maxDisplayNameLength = 128
	maxEmailLength       = 254
)

// OIDCSettings configures sign-in through an OIDC provider.
type OIDCSettings struct {
	IssuerURL    string
	ClientID     string
	ClientSecret secret.Value
	Scopes       []string
	// RedirectURL is this API's callback, registered at the provider.
	RedirectURL string
	// AutoProvision creates an account for an identity seen for the first time.
	AutoProvision bool
	// ReturnOrigins are the web origins a cookie-mode flow may return to.
	ReturnOrigins []string
	// NativeRedirectScheme is the custom URI scheme for token-mode redirects on Android,
	// iOS and macOS (<scheme>:/auth/callback). Empty uses defaultNativeRedirectScheme.
	NativeRedirectScheme string
	// HTTPClient calls the provider. See NewOIDCHTTPClient.
	HTTPClient *http.Client
}

// NewOIDCHTTPClient returns the HTTP client used to call the provider: traced, with a
// timeout, TLS 1.3 with post-quantum key exchange preferred, and trusting the extra
// certificate authority in caFile when one is given.
func NewOIDCHTTPClient(caFile string) (*http.Client, error) {
	transport, err := newOIDCTransport(caFile)
	if err != nil {
		return nil, err
	}

	return &http.Client{
		Timeout:   10 * time.Second,
		Transport: otelhttp.NewTransport(transport),
		// The provider's endpoints are fixed; a redirect would be an anomaly.
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}, nil
}

func newOIDCTransport(caFile string) (*http.Transport, error) {
	transport, ok := http.DefaultTransport.(*http.Transport) //nolint:forbidigo // cloned for its defaults, never used as it is
	if !ok {
		return nil, errors.New("auth: unexpected default HTTP transport")
	}
	transport = transport.Clone()

	transport.TLSClientConfig = tlsconfig.Client()
	if caFile != "" {
		pem, err := os.ReadFile(caFile) //nolint:gosec // the path comes from the operator's configuration
		if err != nil {
			return nil, fmt.Errorf("auth: read OIDC_CA_CERT_FILE: %w", err)
		}
		pool, err := x509.SystemCertPool()
		if err != nil {
			pool = x509.NewCertPool()
		}
		if !pool.AppendCertsFromPEM(pem) {
			return nil, errors.New("auth: OIDC_CA_CERT_FILE holds no PEM certificate")
		}
		transport.TLSClientConfig.RootCAs = pool
	}
	return transport, nil
}

// OIDC runs the authorization code flow with PKCE. The backend is the confidential
// client for every platform; clients never see the provider's tokens.
// OIDC is safe for concurrent use.
type OIDC struct {
	settings OIDCSettings
	service  *Service
	client   valkeygo.Client

	// The provider's metadata is fetched on first use and kept, so the API starts
	// even when the provider is briefly down. Concurrent discovery calls coalesce
	// without holding mu across network I/O.
	mu       sync.Mutex
	provider *oidc.Provider
	flight   coalesce.Single[*oidc.Provider]
}

// NewOIDC returns the OIDC flow.
func NewOIDC(settings OIDCSettings, service *Service, client valkeygo.Client) *OIDC {
	return &OIDC{settings: settings, service: service, client: client}
}

// flowState is kept in Valkey between Start and Complete, keyed by the hash of state.
type flowState struct {
	Nonce         string          `json:"nonce"`
	Verifier      string          `json:"verifier"`
	Mode          api.SessionMode `json:"mode"`
	ReturnTo      string          `json:"return_to,omitempty"`
	BrowserHash   string          `json:"browser_hash,omitempty"`
	CodeChallenge string          `json:"code_challenge,omitempty"`
	// LoopbackPort is the port of the app's listener when a token-mode flow ends on the
	// loopback interface, zero when it ends at the native redirect scheme. It is stored with
	// the flow, so success and every failure return to where the flow was started for.
	LoopbackPort int32 `json:"loopback_port,omitzero"`
}

// exchangeRecord is kept in Valkey between Complete and Exchange, keyed by the hash
// of the one-time code.
type exchangeRecord struct {
	UserID        uuid.UUID `json:"user_id"`
	CodeChallenge string    `json:"code_challenge"`
}

func hashed(value string) string {
	digest := sha256.Sum256([]byte(value))
	return hex.EncodeToString(digest[:])
}

func stateKey(state string) string   { return valkey.Key("oidc-state", hashed(state)) }
func exchangeKey(code string) string { return valkey.Key("oidc-exchange", hashed(code)) }

// providerContext returns a context that makes go-oidc and oauth2 use the settings' HTTP client.
func (o *OIDC) providerContext(ctx context.Context) context.Context {
	return oidc.ClientContext(ctx, o.settings.HTTPClient)
}

// discover returns the provider, fetching its metadata on first use. Concurrent callers
// share one in-flight fetch and stop waiting if their own context is cancelled.
func (o *OIDC) discover(ctx context.Context) (*oidc.Provider, error) {
	o.mu.Lock()
	if o.provider != nil {
		provider := o.provider
		o.mu.Unlock()
		return provider, nil
	}
	o.mu.Unlock()

	provider, err := o.flight.Do(ctx, func() (*oidc.Provider, error) {
		o.mu.Lock()
		if o.provider != nil {
			provider := o.provider
			o.mu.Unlock()
			return provider, nil
		}
		o.mu.Unlock()

		discoverCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), discoveryTimeout)
		defer cancel()
		provider, err := oidc.NewProvider(o.providerContext(discoverCtx), o.settings.IssuerURL)
		if err != nil {
			return nil, apierror.Wrap(err, api.ErrorCodeUnavailable, "the identity provider is not reachable")
		}
		o.mu.Lock()
		o.provider = provider
		o.mu.Unlock()
		return provider, nil
	})
	if err != nil {
		if ctx.Err() != nil {
			return nil, apierror.Wrap(ctx.Err(), api.ErrorCodeUnavailable, "the identity provider is not reachable")
		}
		if apiErr, ok := apierror.As(err); ok {
			return nil, apiErr
		}
		return nil, apierror.Wrap(err, api.ErrorCodeUnavailable, "the identity provider is not reachable")
	}
	return provider, nil
}

func (o *OIDC) oauthConfig(provider *oidc.Provider) *oauth2.Config {
	return &oauth2.Config{
		ClientID:     o.settings.ClientID,
		ClientSecret: o.settings.ClientSecret.Reveal(),
		Endpoint:     provider.Endpoint(),
		RedirectURL:  o.settings.RedirectURL,
		Scopes:       o.settings.Scopes,
	}
}

// StartResult is what Start returns: where to redirect the browser and, in cookie mode,
// the one-time binding token to place in the browser cookie.
type StartResult struct {
	Location      string
	BindingCookie string
}

// Start validates where the flow should end and returns the provider URL to send the
// browser to.
func (o *OIDC) Start(ctx context.Context, params api.StartOidcParams, clientIP netip.Addr) (StartResult, error) {
	if err := o.service.limitAttempt(ctx, clientIP, ""); err != nil {
		if apierror.IsCode(err, api.ErrorCodeRateLimited) {
			o.service.audit(ctx, "login", methodOIDC, "rate_limited")
		}
		return StartResult{}, err
	}

	var bindingToken string
	state := flowState{Mode: params.SessionMode}
	switch params.SessionMode {
	case api.Cookie:
		if params.ReturnTo == nil {
			return StartResult{}, apierror.Invalid("returnTo", "required", "returnTo is required when sessionMode is cookie")
		}
		if !o.allowedReturn(*params.ReturnTo) {
			return StartResult{}, apierror.Invalid("returnTo", "not_allowed", "returnTo is not on an allowed origin")
		}
		if params.LoopbackPort != nil {
			return StartResult{}, apierror.Invalid("loopbackPort", "not_allowed", "loopbackPort is for sessionMode token only")
		}
		if params.CodeChallenge != nil {
			return StartResult{}, apierror.Invalid("codeChallenge", "not_allowed", "codeChallenge is for sessionMode token only")
		}
		var err error
		bindingToken, err = newToken()
		if err != nil {
			return StartResult{}, err
		}
		state.BrowserHash = hashed(bindingToken)
		state.ReturnTo = *params.ReturnTo
	case api.Token:
		if params.CodeChallenge == nil {
			return StartResult{}, apierror.Invalid("codeChallenge", "required", "codeChallenge is required when sessionMode is token")
		}
		state.CodeChallenge = *params.CodeChallenge
		if params.LoopbackPort != nil {
			// The validator holds the port to the contract's range; the redirect is
			// built from this number, so it is checked where it is used too.
			if *params.LoopbackPort < minLoopbackPort || *params.LoopbackPort > maxLoopbackPort {
				return StartResult{}, apierror.Invalid("loopbackPort", "out_of_range", "loopbackPort must be a port from 1024 to 65535")
			}
			state.LoopbackPort = *params.LoopbackPort
		}
	default:
		return StartResult{}, apierror.Invalid("sessionMode", "enum", "unknown session mode")
	}

	provider, err := o.discover(ctx)
	if err != nil {
		return StartResult{}, err
	}

	stateToken, err := newToken()
	if err != nil {
		return StartResult{}, err
	}
	if state.Nonce, err = newToken(); err != nil {
		return StartResult{}, err
	}
	state.Verifier = oauth2.GenerateVerifier()

	encoded, err := json.Marshal(state)
	if err != nil {
		return StartResult{}, fmt.Errorf("auth: encode OIDC state: %w", err)
	}
	err = o.client.Do(ctx, o.client.B().Set().Key(stateKey(stateToken)).Value(string(encoded)).Px(stateTTL).Build()).Error()
	if err != nil {
		return StartResult{}, fmt.Errorf("auth: store OIDC state: %w", err)
	}

	return StartResult{
		Location: o.oauthConfig(provider).AuthCodeURL(stateToken,
			oidc.Nonce(state.Nonce),
			oauth2.S256ChallengeOption(state.Verifier),
		),
		BindingCookie: bindingToken,
	}, nil
}

// allowedReturn reports whether a cookie-mode flow may send the browser to target.
// Only the configured web origins qualify; anything else would be an open redirect.
func (o *OIDC) allowedReturn(target string) bool {
	parsed, err := url.Parse(target)
	if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" || parsed.User != nil {
		return false
	}
	return slices.Contains(o.settings.ReturnOrigins, parsed.Scheme+"://"+parsed.Host)
}

// Completion is the outcome of the provider callback: where to send the browser,
// whether to clear the OIDC binding cookie, and in cookie mode the session to set.
type Completion struct {
	Location           string
	Session            *Session
	ClearBindingCookie bool
}

// take reads and deletes a one-time record, so it can never be used twice.
func (o *OIDC) take[T any](ctx context.Context, key string) (record T, found bool, err error) {
	raw, err := o.client.Do(ctx, o.client.B().Getdel().Key(key).Build()).ToString()
	if valkeygo.IsValkeyNil(err) {
		return record, false, nil
	}
	if err != nil {
		return record, false, fmt.Errorf("auth: read one-time record: %w", err)
	}
	if err := json.Unmarshal([]byte(raw), &record); err != nil {
		return record, false, fmt.Errorf("auth: decode one-time record: %w", err)
	}
	return record, true, nil
}

// Complete handles the provider's redirect. An unknown state or missing/mismatched
// browser binding cookie is a 400 error response; provider/claim/policy failures send
// the browser back with error=<code>, while upstream/storage outages return 503/500.
func (o *OIDC) Complete(ctx context.Context, params api.CompleteOidcParams, bindingCookie string) (Completion, error) {
	state, found, err := o.take[flowState](ctx, stateKey(params.State))
	if err != nil {
		return Completion{}, err
	}
	if !found {
		o.service.audit(ctx, "login", methodOIDC, "unknown_state")
		return Completion{}, apierror.Invalid("state", "unknown", "the sign-in attempt is unknown or has expired; start again")
	}
	clearBinding := state.Mode == api.Cookie
	if state.Mode == api.Cookie {
		var gotHash string
		if bindingCookie != "" {
			gotHash = hashed(bindingCookie)
		}
		if state.BrowserHash == "" || subtle.ConstantTimeCompare([]byte(gotHash), []byte(state.BrowserHash)) != 1 {
			o.service.audit(ctx, "login", methodOIDC, "binding_mismatch")
			return Completion{}, apierror.Invalid("state", "unknown", "the sign-in attempt is unknown or has expired; start again")
		}
	}

	failed := func(code api.ErrorCode, outcome string) (Completion, error) {
		o.service.audit(ctx, "login", methodOIDC, outcome)
		return Completion{
			Location:           o.back(state, url.Values{"error": {string(code)}}),
			ClearBindingCookie: clearBinding,
		}, nil
	}

	if params.Error != nil {
		return failed(api.ErrorCodeOidcFailed, "provider_error")
	}
	if params.Code == nil {
		return failed(api.ErrorCodeOidcFailed, "no_code")
	}

	identity, claims, reason, err := o.verify(ctx, *params.Code, state)
	if err != nil {
		if apiErr, ok := apierror.As(err); ok {
			return Completion{}, apiErr
		}
		return failed(api.ErrorCodeOidcFailed, reason)
	}

	account, err := o.resolve(ctx, identity, claims)
	switch {
	case apierror.IsCode(err, api.ErrorCodeForbidden):
		return failed(api.ErrorCodeForbidden, "refused")
	case err != nil:
		return Completion{}, err
	}

	if state.Mode == api.Cookie {
		session, err := o.service.sessions.Create(ctx, account.ID, account.Role)
		if err != nil {
			return Completion{}, err
		}
		o.service.audit(ctx, "login", methodOIDC, "success", slog.String("user_id", account.ID.String()))
		return Completion{Location: state.ReturnTo, Session: new(session), ClearBindingCookie: true}, nil
	}

	code, err := newToken()
	if err != nil {
		return Completion{}, err
	}
	encoded, err := json.Marshal(exchangeRecord{UserID: account.ID, CodeChallenge: state.CodeChallenge})
	if err != nil {
		return Completion{}, fmt.Errorf("auth: encode exchange record: %w", err)
	}
	err = o.client.Do(ctx, o.client.B().Set().Key(exchangeKey(code)).Value(string(encoded)).Px(exchangeTTL).Build()).Error()
	if err != nil {
		return Completion{}, fmt.Errorf("auth: store exchange record: %w", err)
	}
	o.service.audit(ctx, "login", methodOIDC, "success", slog.String("user_id", account.ID.String()))
	return Completion{Location: o.back(state, url.Values{"code": {code}})}, nil
}

// back builds the URL that returns the browser to the client that started the flow:
// the web page it named (cookie mode), the app's listener on the loopback interface
// (token mode with a port), or the app's own scheme.
func (o *OIDC) back(state flowState, query url.Values) string {
	var target *url.URL
	switch {
	case state.Mode == api.Cookie:
		parsed, err := url.Parse(state.ReturnTo)
		if err != nil {
			return state.ReturnTo
		}
		target = parsed
	case state.LoopbackPort != 0:
		// Nothing of the request is in this address but the port, a number.
		target = &url.URL{
			Scheme: "http",
			Host:   net.JoinHostPort(loopbackHost, strconv.Itoa(int(state.LoopbackPort))),
			Path:   callbackPath,
		}
	default:
		target = &url.URL{
			Scheme:   cmp.Or(o.settings.NativeRedirectScheme, defaultNativeRedirectScheme),
			OmitHost: true,
			Path:     callbackPath,
		}
	}
	merged := target.Query()
	maps.Copy(merged, query)
	target.RawQuery = merged.Encode()
	return target.String()
}

// identityClaims is what the service reads about a user from the provider.
type identityClaims struct {
	Name              string `json:"name"`
	PreferredUsername string `json:"preferred_username"`
	Email             string `json:"-"`
	EmailVerified     bool   `json:"-"`
}

type idTokenExtraClaims struct {
	AuthorizedParty string `json:"azp"`
}

// verify trades the authorization code for tokens, checks the ID token and reads the
// user's claims from the UserInfo endpoint (not every provider puts them in the ID token).
// On a non-outage failure it returns a fixed machine-readable reason suitable for audit
// logs without exposing raw upstream response bodies.
func (o *OIDC) verify(ctx context.Context, code string, state flowState) (user.Identity, identityClaims, string, error) {
	provider, err := o.discover(ctx)
	if err != nil {
		return user.Identity{}, identityClaims{}, "", err
	}
	ctx = o.providerContext(ctx)

	token, err := o.oauthConfig(provider).Exchange(ctx, code, oauth2.VerifierOption(state.Verifier))
	if err != nil {
		return user.Identity{}, identityClaims{}, "code_exchange_failed", errors.New("exchange the authorization code failed")
	}
	rawIDToken, ok := token.Extra("id_token").(string)
	if !ok || rawIDToken == "" {
		return user.Identity{}, identityClaims{}, "missing_id_token", errors.New("the token response has no id_token")
	}
	idToken, err := provider.Verifier(&oidc.Config{ClientID: o.settings.ClientID}).Verify(ctx, rawIDToken)
	if err != nil {
		return user.Identity{}, identityClaims{}, "id_token_invalid", errors.New("verify the ID token failed")
	}
	if idToken.Subject == "" {
		return user.Identity{}, identityClaims{}, "empty_subject", errors.New("the ID token has no subject")
	}
	if subtle.ConstantTimeCompare([]byte(idToken.Nonce), []byte(state.Nonce)) != 1 {
		return user.Identity{}, identityClaims{}, "nonce_mismatch", errors.New("the ID token nonce does not match")
	}
	var extra idTokenExtraClaims
	if err := idToken.Claims(&extra); err != nil {
		return user.Identity{}, identityClaims{}, "id_token_claims_invalid", errors.New("decode ID token claims failed")
	}
	missingAZP := len(idToken.Audience) > 1 && extra.AuthorizedParty == ""
	wrongAZP := extra.AuthorizedParty != "" && extra.AuthorizedParty != o.settings.ClientID
	if missingAZP || wrongAZP {
		return user.Identity{}, identityClaims{}, "azp_mismatch", errors.New("the ID token authorized party does not match")
	}
	if idToken.AccessTokenHash != "" {
		if err := idToken.VerifyAccessToken(token.AccessToken); err != nil {
			return user.Identity{}, identityClaims{}, "at_hash_mismatch", errors.New("the access token hash does not match")
		}
	}

	info, err := provider.UserInfo(ctx, oauth2.StaticTokenSource(token))
	if err != nil {
		return user.Identity{}, identityClaims{}, "userinfo_failed", errors.New("read UserInfo failed")
	}
	if info.Subject != idToken.Subject {
		return user.Identity{}, identityClaims{}, "subject_mismatch", errors.New("UserInfo is about another subject than the ID token")
	}
	var claims identityClaims
	if err := info.Claims(&claims); err != nil {
		return user.Identity{}, identityClaims{}, "userinfo_decode_failed", errors.New("decode UserInfo failed")
	}
	// Read email and email_verified from go-oidc's UserInfo directly, which handles
	// providers that encode email_verified as a JSON string ("true").
	claims.Email = info.Email
	claims.EmailVerified = info.EmailVerified

	return user.Identity{Issuer: idToken.Issuer, Subject: idToken.Subject}, claims, "", nil
}

// resolve finds the account linked to the identity, or creates it when auto-provisioning
// is on. Accounts are matched by issuer and subject only, never by e-mail address.
func (o *OIDC) resolve(ctx context.Context, identity user.Identity, claims identityClaims) (user.User, error) {
	displayName := displayNameFrom(claims)
	email := emailFrom(claims)
	refused := apierror.New(api.ErrorCodeForbidden, "this account may not sign in")

	account, err := o.service.users.GetByIdentity(ctx, identity)
	if apierror.IsCode(err, api.ErrorCodeNotFound) {
		if !o.settings.AutoProvision {
			return user.User{}, refused
		}
		account, err = o.service.users.CreateWithIdentity(ctx,
			user.NewUser{DisplayName: displayName, Email: email, Role: api.RoleUser}, identity)
		if !apierror.IsCode(err, api.ErrorCodeConflict) {
			return account, err
		}
		// Two callbacks for the same new identity raced; fetch the account created by the
		// winner and continue through the disabled check below.
		account, err = o.service.users.GetByIdentity(ctx, identity)
	}
	if err != nil {
		return user.User{}, err
	}
	if account.Disabled {
		return user.User{}, refused
	}
	if err := o.service.users.RecordIdentityLogin(ctx, account.ID, identity, displayName, email); err != nil {
		return user.User{}, err
	}
	account.DisplayName = displayName
	account.Email = email
	return account, nil
}

func displayNameFrom(claims identityClaims) string {
	for _, candidate := range []string{claims.Name, claims.PreferredUsername} {
		candidate = strings.TrimSpace(candidate)
		if candidate == "" || !utf8.ValidString(candidate) {
			continue
		}
		if runes := []rune(candidate); len(runes) > maxDisplayNameLength {
			candidate = string(runes[:maxDisplayNameLength])
		}
		return candidate
	}
	return "User"
}

// emailFrom returns the address only when the provider says it is verified and it is a
// valid bare address within the schema's rune bounds.
func emailFrom(claims identityClaims) *string {
	email := strings.TrimSpace(claims.Email)
	length := utf8.RuneCountInString(email)
	if !claims.EmailVerified || length < 3 || length > maxEmailLength {
		return nil
	}
	parsed, err := mail.ParseAddress(email)
	if err != nil || parsed.Address != email || parsed.Name != "" {
		return nil
	}
	return &email
}

// Exchange trades the one-time code from the redirect to the app for a session.
// The code is deleted on first use, whether or not the verifier matches.
func (o *OIDC) Exchange(ctx context.Context, code, verifier string, clientIP netip.Addr) (user.User, Session, error) {
	if err := o.service.limitAttempt(ctx, clientIP, ""); err != nil {
		if apierror.IsCode(err, api.ErrorCodeRateLimited) {
			o.service.audit(ctx, "session_exchange", methodOIDC, "rate_limited")
		}
		return user.User{}, Session{}, err
	}
	invalid := apierror.New(api.ErrorCodeInvalidCode, "the code is invalid or has expired")

	record, found, err := o.take[exchangeRecord](ctx, exchangeKey(code))
	if err != nil {
		return user.User{}, Session{}, err
	}
	if !found {
		o.service.audit(ctx, "session_exchange", methodOIDC, "unknown_code")
		return user.User{}, Session{}, invalid
	}

	digest := sha256.Sum256([]byte(verifier))
	challenge := base64.RawURLEncoding.EncodeToString(digest[:])
	if subtle.ConstantTimeCompare([]byte(challenge), []byte(record.CodeChallenge)) != 1 {
		o.service.audit(ctx, "session_exchange", methodOIDC, "wrong_verifier", slog.String("user_id", record.UserID.String()))
		return user.User{}, Session{}, invalid
	}

	account, err := o.service.users.Get(ctx, record.UserID)
	if apierror.IsCode(err, api.ErrorCodeNotFound) || (err == nil && account.Disabled) {
		o.service.audit(ctx, "session_exchange", methodOIDC, "disabled", slog.String("user_id", record.UserID.String()))
		return user.User{}, Session{}, invalid
	}
	if err != nil {
		return user.User{}, Session{}, err
	}

	session, err := o.service.sessions.Create(ctx, account.ID, account.Role)
	if err != nil {
		return user.User{}, Session{}, err
	}
	o.service.audit(ctx, "session_exchange", methodOIDC, "success", slog.String("user_id", account.ID.String()))
	return account, session, nil
}
