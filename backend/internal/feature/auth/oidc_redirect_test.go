package auth

import (
	"log/slog"
	"math"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock/clocktest"
	"github.com/sideral-dev/garrison/backend/internal/platform/ratelimit"
	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

// The exact address a flow returns to. The app is written against these strings.
func TestBackBuildsTheRedirectOfEachKindOfFlow(t *testing.T) {
	t.Parallel()

	code := url.Values{"code": {"one-time-code"}}
	failure := url.Values{"error": {string(api.ErrorCodeOidcFailed)}}
	tests := []struct {
		name  string
		state flowState
		query url.Values
		want  string
	}{
		{name: "the app's scheme, a code", state: flowState{Mode: api.Token}, query: code, want: "dev.sideral.garrison:/auth/callback?code=one-time-code"},
		{name: "the app's scheme, a failure", state: flowState{Mode: api.Token}, query: failure, want: "dev.sideral.garrison:/auth/callback?error=oidc_failed"},
		{name: "the loopback interface, a code", state: flowState{Mode: api.Token, LoopbackPort: 49152}, query: code, want: "http://127.0.0.1:49152/auth/callback?code=one-time-code"},
		{name: "the loopback interface, a failure", state: flowState{Mode: api.Token, LoopbackPort: 49152}, query: failure, want: "http://127.0.0.1:49152/auth/callback?error=oidc_failed"},
		{name: "the lowest port", state: flowState{Mode: api.Token, LoopbackPort: 1024}, query: code, want: "http://127.0.0.1:1024/auth/callback?code=one-time-code"},
		{name: "the highest port", state: flowState{Mode: api.Token, LoopbackPort: 65535}, query: code, want: "http://127.0.0.1:65535/auth/callback?code=one-time-code"},
		// A page named by returnTo is not replaced by anything a token-mode flow knows.
		{
			name:  "token mode ignores a page to return to",
			state: flowState{Mode: api.Token, LoopbackPort: 50000, ReturnTo: "https://evil.example/"},
			query: code,
			want:  "http://127.0.0.1:50000/auth/callback?code=one-time-code",
		},
		{name: "token mode without a port ignores it too", state: flowState{Mode: api.Token, ReturnTo: "https://evil.example/"}, query: code, want: "dev.sideral.garrison:/auth/callback?code=one-time-code"},
		{name: "the web, a failure", state: flowState{Mode: api.Cookie, ReturnTo: "https://app.example.com/after?tab=boards"}, query: failure, want: "https://app.example.com/after?error=oidc_failed&tab=boards"},
		// A port has no meaning in cookie mode, and Start refuses it; were one stored, the page still wins.
		{name: "cookie mode never goes to the loopback interface", state: flowState{Mode: api.Cookie, ReturnTo: "https://app.example.com/", LoopbackPort: 50000}, query: failure, want: "https://app.example.com/?error=oidc_failed"},
	}
	flow := &OIDC{}
	for _, tt := range tests {
		if got := flow.back(tt.state, tt.query); got != tt.want {
			t.Errorf("%s: back = %q, want %q", tt.name, got, tt.want)
		}
	}

	custom := &OIDC{settings: OIDCSettings{NativeRedirectScheme: "com.acme.garrison"}}
	for _, tt := range []struct {
		name  string
		query url.Values
		want  string
	}{
		{name: "custom scheme, a code", query: code, want: "com.acme.garrison:/auth/callback?code=one-time-code"},
		{name: "custom scheme, a failure", query: failure, want: "com.acme.garrison:/auth/callback?error=oidc_failed"},
	} {
		if got := custom.back(flowState{Mode: api.Token}, tt.query); got != tt.want {
			t.Errorf("%s: back = %q, want %q", tt.name, got, tt.want)
		}
	}
}

// For every port of the contract's range the address is the literal loopback address,
// that port and the one path: no port turns into another host, a user or a path.
func TestBackOnEveryLoopbackPort(t *testing.T) {
	t.Parallel()

	flow := &OIDC{}
	for port := int32(minLoopbackPort); port <= maxLoopbackPort; port++ {
		got := flow.back(flowState{Mode: api.Token, LoopbackPort: port}, url.Values{"code": {"c"}})
		if want := "http://127.0.0.1:" + strconv.Itoa(int(port)) + "/auth/callback?code=c"; got != want {
			t.Fatalf("port %d: back = %q, want %q", port, got, want)
		}
	}
	if minLoopbackPort != 1024 || maxLoopbackPort != 65535 {
		t.Errorf("the range of loopback ports is %d to %d, want that of the API contract, 1024 to 65535", minLoopbackPort, maxLoopbackPort)
	}
}

// The request validator holds `loopbackPort` to the contract's range before Start runs.
// Start builds an address from the number, so it does not rely on that: called with a
// port no validator has seen, it refuses, and nothing is stored for the flow.
func TestStartChecksTheLoopbackPortItself(t *testing.T) {
	t.Parallel()
	client := testenv.Valkey(t)
	fake := clocktest.NewFake(testNow)
	service, err := NewService(Settings{OIDCEnabled: true, LoginLimit: ratelimit.Limit{Count: 100, Window: time.Minute}},
		nil, NewSessions(client, fake, time.Hour, 24*time.Hour), nil, ratelimit.New(client), slog.New(slog.DiscardHandler))
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	// No provider is configured: a refused start must not get as far as asking for one.
	flow := NewOIDC(OIDCSettings{IssuerURL: "http://127.0.0.1:1/unreachable", ReturnOrigins: []string{"https://app.example.com"}}, service, client)
	challenge := strings.Repeat("a", 43)

	for name, tt := range map[string]struct {
		params   api.StartOidcParams
		wantCode string
	}{
		"below the range":              {params: api.StartOidcParams{SessionMode: api.Token, CodeChallenge: &challenge, LoopbackPort: new(int32(1023))}, wantCode: "out_of_range"},
		"a privileged port":            {params: api.StartOidcParams{SessionMode: api.Token, CodeChallenge: &challenge, LoopbackPort: new(int32(80))}, wantCode: "out_of_range"},
		"zero":                         {params: api.StartOidcParams{SessionMode: api.Token, CodeChallenge: &challenge, LoopbackPort: new(int32(0))}, wantCode: "out_of_range"},
		"negative":                     {params: api.StartOidcParams{SessionMode: api.Token, CodeChallenge: &challenge, LoopbackPort: new(int32(-8080))}, wantCode: "out_of_range"},
		"above the range":              {params: api.StartOidcParams{SessionMode: api.Token, CodeChallenge: &challenge, LoopbackPort: new(int32(65536))}, wantCode: "out_of_range"},
		"the largest int32":            {params: api.StartOidcParams{SessionMode: api.Token, CodeChallenge: &challenge, LoopbackPort: new(int32(math.MaxInt32))}, wantCode: "out_of_range"},
		"a port in cookie mode":        {params: api.StartOidcParams{SessionMode: api.Cookie, ReturnTo: new("https://app.example.com/after"), LoopbackPort: new(int32(50123))}, wantCode: "not_allowed"},
		"a wrong port in cookie":       {params: api.StartOidcParams{SessionMode: api.Cookie, ReturnTo: new("https://app.example.com/after"), LoopbackPort: new(int32(80))}, wantCode: "not_allowed"},
		"codeChallenge in cookie mode": {params: api.StartOidcParams{SessionMode: api.Cookie, ReturnTo: new("https://app.example.com/after"), CodeChallenge: &challenge}, wantCode: "not_allowed"},
	} {
		result, err := flow.Start(t.Context(), tt.params, netip.MustParseAddr("203.0.113.7"))
		refused, ok := apierror.As(err)
		wantField := "loopbackPort"
		if strings.Contains(name, "codeChallenge") {
			wantField = "codeChallenge"
		}
		validRefusal := ok && refused.Code == api.ErrorCodeInvalidRequest && result.Location == "" &&
			len(refused.Fields) == 1 && refused.Fields[0].Field == wantField && refused.Fields[0].Code == tt.wantCode
		if !validRefusal {
			t.Errorf("%s: Start = %+v, %v; want invalid_request for %s (%s)", name, result, err, wantField, tt.wantCode)
		}
	}

	if keys := testenv.ValkeyKeys(t, "garrison:oidc-state:*"); len(keys) != 0 {
		t.Errorf("refused starts left %d flow states behind", len(keys))
	}
}
