package app_test

import (
	"encoding/json/jsontext"
	"encoding/json/v2"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
)

const (
	// dsnKey is the public key of the stand-in error tracker's DSN: a credential of the
	// server that must reach neither a client nor a log.
	dsnKey = "6761727269734f6e8465766c6f630001"
	// bodyMarker is in every body the tests relay. It must reach the target and nothing else.
	bodyMarker = "relayed-body-marker"
)

// relayed is one request as a stand-in target received it.
type relayed struct {
	path   string
	header http.Header
	body   string
}

// relayTarget stands in for the collector or the error tracker.
type relayTarget struct {
	server *httptest.Server

	mu       sync.Mutex
	status   int
	requests []relayed
}

func newRelayTarget(t *testing.T) *relayTarget {
	t.Helper()
	target := &relayTarget{status: http.StatusOK}
	target.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, err := io.ReadAll(r.Body)
		if err != nil {
			t.Errorf("the target could not read the request: %v", err)
		}
		target.mu.Lock()
		target.requests = append(target.requests, relayed{path: r.URL.Path, header: r.Header.Clone(), body: string(body)})
		status := target.status
		target.mu.Unlock()
		w.WriteHeader(status)
	}))
	t.Cleanup(target.server.Close)
	return target
}

func (rt *relayTarget) answer(status int) {
	rt.mu.Lock()
	defer rt.mu.Unlock()
	rt.status = status
}

func (rt *relayTarget) got() []relayed {
	rt.mu.Lock()
	defer rt.mu.Unlock()
	return slices.Clone(rt.requests)
}

func (rt *relayTarget) dsn() string {
	return strings.Replace(rt.server.URL, "http://", "http://"+dsnKey+"@", 1) + "/1"
}

// traceExport is an OTLP/HTTP JSON export request as the app sends it.
func traceExport(service string) rawJSON {
	return rawJSON(`{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"` + service + `"}}]},` +
		`"scopeSpans":[{"scope":{"name":"garrison"},"spans":[{"traceId":"4bf92f3577b34da6a3ce929d0e0e4736","spanId":"00f067aa0ba902b7",` +
		`"name":"` + bodyMarker + `","kind":3,"startTimeUnixNano":"1767225600000000000","endTimeUnixNano":"1767225600050000000",` +
		`"attributes":[{"key":"http.response.status_code","value":{"intValue":"200"}}],"status":{"code":0}}]}]}]}`)
}

const sentryItems = `{"type":"event","length":49}` + "\n" + `{"message":"` + bodyMarker + `","level":"error"}` + "\n"

// sentryEnvelope is an error report as the app's Sentry SDK builds it.
const sentryEnvelope = envelopeBody(`{"event_id":"9ec79c33ec9942ab8353589fcb2e04dc","dsn":"https://app-key@evil.example/9"}` + "\n" + sentryItems)

func (h *harness) optIn(token string, value bool) api.User {
	h.t.Helper()
	r := h.expect(h.call(http.MethodPatch, "/v1/me", api.UpdateMeRequest{DiagnosticsOptIn: &value}, bearer(token)), http.StatusOK, "")
	var account api.User
	r.decode(h.t, &account)
	return account
}

func (h *harness) me(token string) api.User {
	h.t.Helper()
	r := h.expect(h.call(http.MethodGet, "/v1/me", nil, bearer(token)), http.StatusOK, "")
	var account api.User
	r.decode(h.t, &account)
	return account
}

func TestDiagnosticsAreOffUntilThePersonOptsIn(t *testing.T) {
	t.Parallel()
	collector := newRelayTarget(t)
	h := start(t, map[string]string{"DIAGNOSTICS_TRACES_URL": collector.server.URL + "/v1/traces"})

	off := api.Diagnostics{Available: true, OptIn: false}
	on := api.Diagnostics{Available: true, OptIn: true}

	// Every way of getting a user says the same: the server relays, the person has not agreed.
	admin := h.login(adminUsername, adminPassword)
	if admin.User.Diagnostics != off {
		t.Errorf("login: diagnostics = %+v, want %+v", admin.User.Diagnostics, off)
	}
	if got := h.me(*admin.Token).Diagnostics; got != off {
		t.Errorf("me: diagnostics = %+v, want %+v", got, off)
	}
	h.remember("a-new-users-password")
	signedUp := h.expect(h.call(http.MethodPost, "/v1/auth/signup", api.SignupRequest{
		Username: "newcomer", Password: "a-new-users-password", SessionMode: api.Token,
	}), http.StatusCreated, "")
	var newcomer api.Session
	signedUp.decode(t, &newcomer)
	h.remember(*newcomer.Token)
	if newcomer.User.Diagnostics != off {
		t.Errorf("signup: diagnostics = %+v, want %+v", newcomer.User.Diagnostics, off)
	}
	verifier, challenge := pkce("d")
	_, native := h.oidcSignIn(url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}})
	code := native.Query().Get("code")
	h.remember(code)
	exchanged := h.expect(h.call(http.MethodPost, "/v1/auth/session/exchange",
		api.SessionExchangeRequest{Code: code, CodeVerifier: verifier}), http.StatusOK, "")
	var viaOIDC api.Session
	exchanged.decode(t, &viaOIDC)
	h.remember(*viaOIDC.Token)
	if viaOIDC.User.Diagnostics != off {
		t.Errorf("OIDC exchange: diagnostics = %+v, want %+v", viaOIDC.User.Diagnostics, off)
	}

	// Opting in answers with the user and lasts: the next request and the next sign-in see it.
	if got := h.optIn(*admin.Token, true); got.Diagnostics != on || got.Id != admin.User.Id {
		t.Errorf("PATCH /v1/me = %+v, want the admin with %+v", got, on)
	}
	if got := h.me(*admin.Token).Diagnostics; got != on {
		t.Errorf("me after opting in: diagnostics = %+v, want %+v", got, on)
	}
	if again := h.login(adminUsername, adminPassword); again.User.Diagnostics != on {
		t.Errorf("login after opting in: diagnostics = %+v, want %+v", again.User.Diagnostics, on)
	}
	// It is this person's choice only.
	if got := h.me(*newcomer.Token).Diagnostics; got != off {
		t.Errorf("another user after the admin opted in: diagnostics = %+v, want %+v", got, off)
	}
	if got := h.me(*viaOIDC.Token).Diagnostics; got != off {
		t.Errorf("the OIDC user after the admin opted in: diagnostics = %+v, want %+v", got, off)
	}
	// And it can be taken back.
	if got := h.optIn(*admin.Token, false); got.Diagnostics != off {
		t.Errorf("PATCH /v1/me back = %+v, want %+v", got.Diagnostics, off)
	}
	if got := h.me(*admin.Token).Diagnostics; got != off {
		t.Errorf("me after opting out: diagnostics = %+v, want %+v", got, off)
	}

	// What the endpoint refuses.
	h.expect(h.call(http.MethodPatch, "/v1/me", api.UpdateMeRequest{DiagnosticsOptIn: new(true)}), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)
	for name, body := range map[string]rawJSON{
		"nothing to change": `{}`,
		"an unknown member": `{"diagnosticsOptIn":true,"role":"admin"}`,
		"not a boolean":     `{"diagnosticsOptIn":"true"}`,
		"null":              `{"diagnosticsOptIn":null}`,
		"not an object":     `true`,
	} {
		if r := h.call(http.MethodPatch, "/v1/me", body, bearer(*newcomer.Token)); r.status != http.StatusBadRequest || r.problem.Code != api.ErrorCodeInvalidRequest {
			t.Errorf("PATCH /v1/me with %s = %d %q, want 400 invalid_request", name, r.status, r.problem.Code)
		}
	}
	if got := h.me(*newcomer.Token); got.Diagnostics != off || got.Role != api.RoleUser {
		t.Errorf("after refused changes: %+v", got)
	}
	if len(collector.got()) != 0 {
		t.Errorf("opting in sent %d requests to the collector", len(collector.got()))
	}
}

// A browser on another site cannot opt somebody in: the change needs the app's origin.
func TestOptInFromAnotherSiteIsRefused(t *testing.T) {
	t.Parallel()
	h := start(t, map[string]string{"DIAGNOSTICS_TRACES_URL": "http://collector.invalid/v1/traces"})

	signedIn := h.expect(h.call(http.MethodPost, "/v1/auth/login", api.LoginRequest{
		Username: adminUsername, Password: adminPassword, SessionMode: api.Cookie,
	}, header("Origin", webOrigin)), http.StatusOK, "")
	session := signedIn.cookie()

	h.expect(h.call(http.MethodPatch, "/v1/me", api.UpdateMeRequest{DiagnosticsOptIn: new(true)},
		cookie(session), header("Origin", "https://evil.example"), header("Sec-Fetch-Site", "cross-site")), http.StatusForbidden, api.ErrorCodeForbidden)
	me := h.call(http.MethodGet, "/v1/me", nil, cookie(session))
	var account api.User
	me.decode(t, &account)
	if account.Diagnostics.OptIn {
		t.Error("a request from another site opted the user in")
	}
	h.expect(h.call(http.MethodPatch, "/v1/me", api.UpdateMeRequest{DiagnosticsOptIn: new(true)},
		cookie(session), header("Origin", webOrigin)), http.StatusOK, "")
}

func TestDiagnosticsAvailableFollowsTheConfiguration(t *testing.T) {
	t.Parallel()

	const dsn = "http://" + dsnKey + "@tracker.invalid/1"
	for name, tt := range map[string]struct {
		overrides map[string]string
		want      bool
	}{
		"no target":   {nil, false},
		"traces only": {map[string]string{"DIAGNOSTICS_TRACES_URL": "http://collector.invalid/v1/traces"}, true},
		"errors only": {map[string]string{"DIAGNOSTICS_ERRORS_DSN": dsn}, true},
		"both":        {map[string]string{"DIAGNOSTICS_TRACES_URL": "http://collector.invalid/v1/traces", "DIAGNOSTICS_ERRORS_DSN": dsn}, true},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := start(t, tt.overrides)
			h.remember(dsnKey)

			session := h.login(adminUsername, adminPassword)
			want := api.Diagnostics{Available: tt.want}
			if session.User.Diagnostics != want {
				t.Errorf("login: diagnostics = %+v, want %+v", session.User.Diagnostics, want)
			}
			if got := h.me(*session.Token).Diagnostics; got != want {
				t.Errorf("me: diagnostics = %+v, want %+v", got, want)
			}
			// The choice is the person's whether or not the server relays today.
			if got := h.optIn(*session.Token, true).Diagnostics; got != (api.Diagnostics{Available: tt.want, OptIn: true}) {
				t.Errorf("after opting in: diagnostics = %+v", got)
			}
			// No answer shows the DSN.
			for _, r := range []reply{
				h.call(http.MethodGet, "/v1/me", nil, bearer(*session.Token)),
				h.call(http.MethodGet, "/v1/auth/methods", nil),
			} {
				if strings.Contains(string(r.body), dsnKey) || strings.Contains(string(r.body), "tracker.invalid") {
					t.Errorf("an answer shows the DSN: %s", r.body)
				}
			}
		})
	}
}

func TestDiagnosticsRelays(t *testing.T) {
	t.Parallel()
	collector, tracker := newRelayTarget(t), newRelayTarget(t)
	h := start(t, map[string]string{
		"DIAGNOSTICS_TRACES_URL": collector.server.URL + "/v1/traces",
		"DIAGNOSTICS_ERRORS_DSN": tracker.dsn(),
	})
	h.remember(dsnKey, bodyMarker)
	session := h.login(adminUsername, adminPassword)
	token := *session.Token
	// What a browser and a proxy in front of the API add to a request.
	asAClient := []requestOption{
		bearer(token),
		header("X-Forwarded-For", "203.0.113.7"),
		header("User-Agent", "garrison-app/1.0 (the person's device)"),
		header("Traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"),
		header("Referer", "https://app.example.com/boards/42"),
	}

	// Without a session nothing is relayed, and the answer does not say what the server relays.
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/traces", traceExport("garrison-web")), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/errors", sentryEnvelope), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)

	// Signed in is not enough: the person has not opted in.
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/traces", traceExport("garrison-web"), asAClient...), http.StatusForbidden, api.ErrorCodeForbidden)
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/errors", sentryEnvelope, asAClient...), http.StatusForbidden, api.ErrorCodeForbidden)
	if got := len(collector.got()) + len(tracker.got()); got != 0 {
		t.Fatalf("%d requests were relayed before the person opted in", got)
	}

	h.optIn(token, true)

	taken := h.call(http.MethodPost, "/v1/diagnostics/traces", traceExport("garrison-web"), asAClient...)
	if taken.status != http.StatusNoContent || len(taken.body) != 0 || len(taken.header.Get("Trace-Id")) != 32 {
		t.Fatalf("traces = %d %q (Trace-Id %q), want 204 with a trace ID", taken.status, taken.body, taken.header.Get("Trace-Id"))
	}
	reported := h.call(http.MethodPost, "/v1/diagnostics/errors", sentryEnvelope, asAClient...)
	if reported.status != http.StatusNoContent || len(reported.body) != 0 || len(reported.header.Get("Trace-Id")) != 32 {
		t.Fatalf("errors = %d %q (Trace-Id %q), want 204 with a trace ID", reported.status, reported.body, reported.header.Get("Trace-Id"))
	}

	// What the targets received: the app's data under the server's name, and nothing of
	// the request that carried it.
	spans, reports := collector.got(), tracker.got()
	if len(spans) != 1 || len(reports) != 1 {
		t.Fatalf("the targets received %d and %d requests, want one each", len(spans), len(reports))
	}
	if spans[0].path != "/v1/traces" || spans[0].header.Get("Content-Type") != "application/json" {
		t.Errorf("the collector received %s as %q", spans[0].path, spans[0].header.Get("Content-Type"))
	}
	if !jsonEqual(t, spans[0].body, string(traceExport("garrison-web"))) {
		t.Errorf("the collector received %s, want the export as sent", spans[0].body)
	}
	if reports[0].path != "/api/1/envelope/" || reports[0].header.Get("Content-Type") != "application/x-sentry-envelope" {
		t.Errorf("the tracker received %s as %q", reports[0].path, reports[0].header.Get("Content-Type"))
	}
	if want := "Sentry sentry_version=7, sentry_key=" + dsnKey + ", sentry_client=garrison-relay/" + buildVersion; reports[0].header.Get("X-Sentry-Auth") != want {
		t.Errorf("X-Sentry-Auth = %q, want %q", reports[0].header.Get("X-Sentry-Auth"), want)
	}
	if want := `{"dsn":"` + tracker.dsn() + `","event_id":"9ec79c33ec9942ab8353589fcb2e04dc"}` + "\n" + sentryItems; reports[0].body != want {
		t.Errorf("the tracker received\n%s\nwant\n%s", reports[0].body, want)
	}
	for _, request := range slices.Concat(spans, reports) {
		if got := request.header.Get("User-Agent"); got != "garrison-relay/"+buildVersion {
			t.Errorf("User-Agent = %q, want the relay's name", got)
		}
		for _, name := range []string{"Authorization", "Cookie", "X-Forwarded-For", "Forwarded", "Traceparent", "Tracestate", "Baggage", "Referer", "Origin"} {
			if request.header.Get(name) != "" {
				t.Errorf("the forwarded request carries the header %s: %q", name, request.header.Get(name))
			}
		}
		var all strings.Builder
		all.WriteString(request.body)
		for name, values := range request.header {
			all.WriteString("\n" + name + ": " + strings.Join(values, ","))
		}
		everything := all.String()
		for what, value := range map[string]string{
			"the user ID": session.User.Id.String(), "the username": adminUsername, "the session token": token,
			"the client's address": "203.0.113.7", "the client's user agent": "the person's device", "the page": "boards/42",
		} {
			if strings.Contains(everything, value) {
				t.Errorf("the forwarded request carries %s", what)
			}
		}
	}

	// Bodies that are not what the endpoints relay.
	for name, r := range map[string]reply{
		"spans in the API's name":            h.call(http.MethodPost, "/v1/diagnostics/traces", traceExport("garrison-api"), bearer(token)),
		"spans without a service name":       h.call(http.MethodPost, "/v1/diagnostics/traces", rawJSON(strings.Replace(string(traceExport("garrison-web")), "service.name", "service.version", 1)), bearer(token)),
		"an export with an unknown member":   h.call(http.MethodPost, "/v1/diagnostics/traces", rawJSON(`{"resourceSpans":[],"resourceLogs":[]}`), bearer(token)),
		"an export that is not JSON":         h.call(http.MethodPost, "/v1/diagnostics/traces", rawJSON(`{"resourceSpans":`), bearer(token)),
		"an envelope whose header is a list": h.call(http.MethodPost, "/v1/diagnostics/errors", envelopeBody(`["`+bodyMarker+`"]`+"\n"+sentryItems), bearer(token)),
		"an envelope without a header":       h.call(http.MethodPost, "/v1/diagnostics/errors", envelopeBody("\n"+sentryItems), bearer(token)),
		"a compressed envelope":              h.call(http.MethodPost, "/v1/diagnostics/errors", envelopeBody("\x1f\x8b\x08\x00"+bodyMarker), bearer(token)),
		"an empty envelope":                  h.call(http.MethodPost, "/v1/diagnostics/errors", envelopeBody(""), bearer(token)),
	} {
		if r.status != http.StatusBadRequest || r.problem.Code != api.ErrorCodeInvalidRequest {
			t.Errorf("%s: got %d %q, want 400 invalid_request", name, r.status, r.problem.Code)
		}
		if strings.Contains(string(r.body), bodyMarker) {
			t.Errorf("%s: the answer quotes the body: %s", name, r.body)
		}
	}
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/errors", rawJSON(sentryEnvelope), bearer(token)), http.StatusUnsupportedMediaType, api.ErrorCodeUnsupportedMediaType)
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/traces", envelopeBody(traceExport("garrison-web")), bearer(token)), http.StatusUnsupportedMediaType, api.ErrorCodeUnsupportedMediaType)

	// 256 KiB is the limit of both, for a body the contract allows.
	padding := strings.Repeat(" ", 256<<10)
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/traces", rawJSON(string(traceExport("garrison-web"))+padding), bearer(token)), http.StatusRequestEntityTooLarge, api.ErrorCodePayloadTooLarge)
	wide := strings.Repeat("\u20ac", 100<<10) // 100 Ki characters, 300 KiB
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/errors", envelopeBody(string(sentryEnvelope)+wide), bearer(token)), http.StatusRequestEntityTooLarge, api.ErrorCodePayloadTooLarge)
	// (The size comes before what only the relay checks, the service name.)
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/traces", rawJSON(string(traceExport("garrison-api"))+padding), bearer(token)), http.StatusRequestEntityTooLarge, api.ErrorCodePayloadTooLarge)
	// A body that breaks the contract is invalid, whatever its size: the validator
	// answers before any size limit does. The API fuzzer holds the server to this.
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/traces",
		rawJSON(strings.Replace(string(traceExport("garrison-web")), `"kind":3`, `"kind":9`, 1)+padding), bearer(token)), http.StatusBadRequest, api.ErrorCodeInvalidRequest)
	// The contract counts an envelope in characters: at most 262144.
	for name, envelope := range map[string]string{
		"one character over, one byte each":                         strings.Repeat("a", 256<<10+1),
		"one character over, four bytes each (found by the fuzzer)": strings.Repeat("\U000907ab", 256<<10+1),
		"over the megabyte that is read of it":                      string(sentryEnvelope) + strings.Repeat(padding, 5),
	} {
		tooLong := h.call(http.MethodPost, "/v1/diagnostics/errors", envelopeBody(envelope), bearer(token))
		hasMaxLength := tooLong.problem.Errors != nil && slices.Contains(*tooLong.problem.Errors, api.FieldError{Field: "body", Code: "max_length"})
		if tooLong.status != http.StatusBadRequest || tooLong.problem.Code != api.ErrorCodeInvalidRequest || !hasMaxLength {
			t.Errorf("an envelope %s: got %d %q %v, want 400 invalid_request with body max_length", name, tooLong.status, tooLong.problem.Code, tooLong.problem.Errors)
		}
	}
	header := `{"event_id":"9ec79c33ec9942ab8353589fcb2e04dc","dsn":"https://app-key@evil.example/9"}` + "\n"
	itemHeader := `{"type":"event"}` + "\n"
	prefix := `{"message":"` + bodyMarker + `","detail":"`
	suffix := "\"}\n"
	atTheLimit := header + itemHeader + prefix + strings.Repeat("a", 256<<10-len(header)-len(itemHeader)-len(prefix)-len(suffix)) + suffix
	if r := h.call(http.MethodPost, "/v1/diagnostics/errors", envelopeBody(atTheLimit), bearer(token)); r.status != http.StatusNoContent {
		t.Errorf("an envelope of exactly 256 KiB = %d %s, want 204", r.status, r.body)
	}
	if got := len(collector.got()) + len(tracker.got()); got != 3 {
		t.Errorf("the targets received %d requests, want 3: a refused body must not be relayed", got)
	}

	// A target that does not take the data.
	collector.answer(http.StatusInternalServerError)
	tracker.answer(http.StatusForbidden)
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/traces", traceExport("garrison-web"), bearer(token)), http.StatusServiceUnavailable, api.ErrorCodeUnavailable)
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/errors", sentryEnvelope, bearer(token)), http.StatusServiceUnavailable, api.ErrorCodeUnavailable)

	// Opting out closes both again.
	collector.answer(http.StatusOK)
	tracker.answer(http.StatusOK)
	h.optIn(token, false)
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/traces", traceExport("garrison-web"), bearer(token)), http.StatusForbidden, api.ErrorCodeForbidden)
	h.expect(h.call(http.MethodPost, "/v1/diagnostics/errors", sentryEnvelope, bearer(token)), http.StatusForbidden, api.ErrorCodeForbidden)
	if got := len(collector.got()) + len(tracker.got()); got != 5 {
		t.Errorf("the targets received %d requests, want 5", got)
	}

	// The log: every refusal and failure, by kind and reason, with the route; never a body.
	logs := h.requestLogs()
	for _, want := range []requestLog{
		{Level: "INFO", Msg: "diagnostics relay refused", Kind: "traces", Reason: "not_opted_in"},
		{Level: "INFO", Msg: "diagnostics relay refused", Kind: "errors", Reason: "not_opted_in"},
		{Level: "INFO", Msg: "diagnostics relay refused", Kind: "traces", Reason: "service_name"},
		{Level: "INFO", Msg: "diagnostics relay refused", Kind: "errors", Reason: "envelope_header"},
		{Level: "ERROR", Msg: "request failed", Code: "unavailable", Error: "unavailable: the diagnostics target did not take the data: diagnostics: the traces target answered 500"},
		{Level: "ERROR", Msg: "request failed", Code: "unavailable", Error: "unavailable: the diagnostics target did not take the data: diagnostics: the errors target answered 403"},
		{Level: "INFO", Msg: "request", Method: http.MethodPost, Route: "POST /v1/diagnostics/traces", Status: http.StatusNoContent},
		{Level: "INFO", Msg: "request", Method: http.MethodPost, Route: "POST /v1/diagnostics/errors", Status: http.StatusNoContent},
		{Level: "WARN", Msg: "request", Method: http.MethodPost, Route: "POST /v1/diagnostics/traces", Status: http.StatusServiceUnavailable},
	} {
		if !slices.Contains(logs, want) {
			t.Errorf("no log line %+v", want)
		}
	}
	for _, kept := range []string{"evil.example", "203.0.113.7", "the person's device", "boards/42"} {
		if strings.Contains(h.logs.String(), kept) {
			t.Errorf("the log holds %q", kept)
		}
	}
}

// jsonEqual compares two JSON texts by value.
func jsonEqual(t *testing.T, a, b string) bool {
	t.Helper()
	canonical := func(text string) string {
		value := jsontext.Value(text)
		if err := value.Canonicalize(); err != nil {
			t.Fatalf("%s is not JSON: %v", text, err)
		}
		return string(value)
	}
	return canonical(a) == canonical(b)
}

func TestARelayThatIsNotConfiguredIsNotFound(t *testing.T) {
	t.Parallel()
	collector, tracker := newRelayTarget(t), newRelayTarget(t)

	for name, tt := range map[string]struct {
		overrides              map[string]string
		wantTraces, wantErrors int
	}{
		"no target":   {wantTraces: http.StatusNotFound, wantErrors: http.StatusNotFound},
		"traces only": {overrides: map[string]string{"DIAGNOSTICS_TRACES_URL": collector.server.URL + "/v1/traces"}, wantTraces: http.StatusNoContent, wantErrors: http.StatusNotFound},
		"errors only": {overrides: map[string]string{"DIAGNOSTICS_ERRORS_DSN": tracker.dsn()}, wantTraces: http.StatusNotFound, wantErrors: http.StatusNoContent},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := start(t, tt.overrides)
			h.remember(dsnKey, bodyMarker)
			session := h.login(adminUsername, adminPassword)
			h.optIn(*session.Token, true)

			for path, want := range map[string]int{"/v1/diagnostics/traces": tt.wantTraces, "/v1/diagnostics/errors": tt.wantErrors} {
				var body any = traceExport("garrison-linux")
				if strings.HasSuffix(path, "errors") {
					body = sentryEnvelope
				}
				r := h.call(http.MethodPost, path, body, bearer(*session.Token))
				if r.status != want || (want == http.StatusNotFound && r.problem.Code != api.ErrorCodeNotFound) {
					t.Errorf("POST %s = %d %q, want %d", path, r.status, r.problem.Code, want)
				}
			}
		})
	}
}

func TestDiagnosticsRelaysAreRateLimited(t *testing.T) {
	t.Parallel()
	collector := newRelayTarget(t)
	h := start(t, map[string]string{
		"DIAGNOSTICS_TRACES_URL": collector.server.URL + "/v1/traces",
		"RATE_LIMIT_API":         "6/1m",
	})
	h.remember(bodyMarker)
	// Signing in counts against the address; the six requests after it against the session.
	session := h.login(adminUsername, adminPassword)
	h.optIn(*session.Token, true)

	for i := range 5 {
		if r := h.call(http.MethodPost, "/v1/diagnostics/traces", traceExport("garrison-web"), bearer(*session.Token)); r.status != http.StatusNoContent {
			t.Fatalf("relay %d = %d %s", i+1, r.status, r.body)
		}
	}
	limited := h.expect(h.call(http.MethodPost, "/v1/diagnostics/traces", traceExport("garrison-web"), bearer(*session.Token)), http.StatusTooManyRequests, api.ErrorCodeRateLimited)
	if limited.header.Get("Retry-After") == "" {
		t.Error("the 429 has no Retry-After")
	}
	if got := len(collector.got()); got != 5 {
		t.Errorf("the collector received %d requests, want 5: a limited request is not relayed", got)
	}
}

// The contract of a relayed body is the server's to hold: the collector must never see a
// span the validator has not read.
func TestRelayedTracesAreExactlyWhatWasValidated(t *testing.T) {
	t.Parallel()
	collector := newRelayTarget(t)
	h := start(t, map[string]string{"DIAGNOSTICS_TRACES_URL": collector.server.URL + "/v1/traces"})
	session := h.login(adminUsername, adminPassword)
	h.optIn(*session.Token, true)

	// Members in another order, extra white space, escapes: the same export.
	sent := `{ "resourceSpans" : [ { "scopeSpans":[{"spans":[{"kind":1,"name":"\u0047ET /v1/me","spanId":"00f067aa0ba902b7",` +
		`"traceId":"4bf92f3577b34da6a3ce929d0e0e4736","endTimeUnixNano":"2","startTimeUnixNano":"1"}]}],` +
		`"resource":{"attributes":[{"value":{"stringValue":"garrison-macos"},"key":"service.name"}]} } ] }`
	if r := h.call(http.MethodPost, "/v1/diagnostics/traces", rawJSON(sent), bearer(*session.Token)); r.status != http.StatusNoContent {
		t.Fatalf("relay = %d %s", r.status, r.body)
	}
	got := collector.got()
	if len(got) != 1 || !jsonEqual(t, got[0].body, sent) {
		t.Errorf("the collector received %+v, want the export as sent", got)
	}
	var decoded api.TraceExport
	if err := json.Unmarshal([]byte(got[0].body), &decoded, json.RejectUnknownMembers(true)); err != nil || decoded.ResourceSpans[0].ScopeSpans[0].Spans[0].Name != "GET /v1/me" {
		t.Errorf("the collector received %s: %v", got[0].body, err)
	}
}
