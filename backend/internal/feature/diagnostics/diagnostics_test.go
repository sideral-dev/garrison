package diagnostics

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json/jsontext"
	"encoding/json/v2"
	"errors"
	"io"
	"log/slog"
	"maps"
	"net"
	"net/http"
	"net/http/httptest"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
	"uuid"

	gocmp "github.com/google/go-cmp/cmp"

	"github.com/sideral-dev/garrison/backend/internal/feature/user"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/authz"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock/clocktest"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

func TestMain(m *testing.M) { testenv.Run(m) }

const (
	testVersion = "1.2.3"
	// testKey is the public key of the stand-in error tracker's DSN.
	testKey = "00000000000000000000000000000001"
	// marker is in every body the tests relay. It must never reach a log line or an error.
	marker = "diagnostics-body-marker"
	// The person who sends the diagnostics. Nothing of them may reach a target.
	personUsername = "alice-the-person"
	personEmail    = "alice-the-person@example.com"
)

var testNow = time.Date(2026, 3, 4, 5, 6, 7, 0, time.UTC)

// received is one request as a stand-in target saw it.
type received struct {
	method string
	path   string
	query  string
	header http.Header
	body   []byte
}

// target is a stand-in for the collector or the error tracker. It records what it is
// sent and answers the way the test tells it to.
type target struct {
	server *httptest.Server
	// answer handles a recorded request. Nil answers 200.
	answer http.HandlerFunc

	mu       sync.Mutex
	requests []received
}

func newTarget(t *testing.T, answer http.HandlerFunc) *target {
	t.Helper()
	tg := &target{answer: answer}
	tg.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, err := io.ReadAll(r.Body)
		if err != nil {
			t.Errorf("the target could not read the request: %v", err)
		}
		tg.mu.Lock()
		tg.requests = append(tg.requests, received{
			method: r.Method, path: r.URL.Path, query: r.URL.RawQuery, header: r.Header.Clone(), body: body,
		})
		tg.mu.Unlock()
		if tg.answer != nil {
			tg.answer(w, r)
		}
	}))
	t.Cleanup(tg.server.Close)
	return tg
}

func (tg *target) got() []received {
	tg.mu.Lock()
	defer tg.mu.Unlock()
	return slices.Clone(tg.requests)
}

// only returns the one request the target received.
func (tg *target) only(t *testing.T) received {
	t.Helper()
	requests := tg.got()
	if len(requests) != 1 {
		t.Fatalf("the target received %d requests, want 1", len(requests))
	}
	return requests[0]
}

func (tg *target) dsn() string {
	return strings.Replace(tg.server.URL, "http://", "http://"+testKey+"@", 1) + "/7"
}

type lockedBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *lockedBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *lockedBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

// logged is a log line as the tests read it.
type logged struct {
	Level  string `json:"level"`
	Msg    string `json:"msg"`
	Kind   string `json:"kind"`
	Reason string `json:"reason"`
}

// people is the users table of one test, on a real Postgres. Subtests share it: each
// gets a person of its own, which costs a row, not a database.
type people struct {
	users *user.Store

	mu    sync.Mutex
	count int
}

func newPeople(t *testing.T) *people {
	t.Helper()
	return &people{users: user.NewStore(testenv.Postgres(t), clocktest.NewFake(testNow))}
}

// relay is a diagnostics handler with a person to send as.
type relay struct {
	handler *Handler
	users   *user.Store
	person  user.User
	logs    *lockedBuffer
}

// relay returns a handler with the given settings and a new person.
func (p *people) relay(t *testing.T, settings Settings) *relay {
	t.Helper()
	p.mu.Lock()
	p.count++
	username := personUsername + "-" + strconv.Itoa(p.count)
	p.mu.Unlock()

	person, err := p.users.Create(t.Context(), user.NewUser{
		Username: &username, DisplayName: "Alice", Email: new(personEmail), Role: api.RoleUser,
	})
	if err != nil {
		t.Fatalf("create the user: %v", err)
	}
	settings.Version = testVersion
	r := &relay{users: p.users, person: person, logs: &lockedBuffer{}}
	r.handler = NewHandler(settings, p.users, slog.New(slog.NewJSONHandler(r.logs, &slog.HandlerOptions{Level: slog.LevelDebug})))
	t.Cleanup(r.handler.Close)
	return r
}

// newRelay returns a handler on a database of its own.
func newRelay(t *testing.T, settings Settings) *relay {
	t.Helper()
	return newPeople(t).relay(t, settings)
}

// errorsSettings points the relay of error reports at a stand-in target.
func errorsSettings(tg *target) Settings {
	return Settings{ErrorsURL: tg.server.URL + "/api/7/envelope/", ErrorsKey: secret.New(testKey), ErrorsDSN: secret.New(tg.dsn())}
}

func (r *relay) optIn(t *testing.T, value bool) {
	t.Helper()
	if _, err := r.users.UpdateSettings(t.Context(), r.person.ID, user.Settings{DiagnosticsOptIn: &value}); err != nil {
		t.Fatalf("change the opt-in: %v", err)
	}
}

// as returns a context of a request the person sent.
func (r *relay) as(t *testing.T) context.Context {
	t.Helper()
	return authz.WithPrincipal(t.Context(), authz.Principal{UserID: r.person.ID, Role: api.RoleUser, SessionKey: "session-key-of-the-person"})
}

func (r *relay) logLines(t *testing.T) []logged {
	t.Helper()
	var lines []logged
	decoder := jsontext.NewDecoder(strings.NewReader(r.logs.String()))
	for {
		var line logged
		err := json.UnmarshalDecode(decoder, &line)
		if errors.Is(err, io.EOF) {
			return lines
		}
		if err != nil {
			t.Fatalf("read the logs: %v", err)
		}
		lines = append(lines, line)
	}
}

// export is what the app sends: spans of one resource, with the marker in a span name.
func export(service string) *api.TraceExport {
	return &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{{
		Resource: api.TraceResource{Attributes: []api.TraceAttribute{
			text("service.name", service), text("service.version", "0.1.0"),
		}},
		ScopeSpans: []api.TraceScopeSpans{{
			Scope: &api.TraceScope{Name: "garrison"},
			Spans: []api.TraceSpan{{
				TraceId: "4bf92f3577b34da6a3ce929d0e0e4736", SpanId: "00f067aa0ba902b7", ParentSpanId: new("00f067aa0ba902b8"),
				Name: marker, Kind: 3,
				StartTimeUnixNano: "1767225600000000000", EndTimeUnixNano: "1767225600050000000",
				Attributes: &[]api.TraceAttribute{
					text("http.request.method", "GET"),
					{Key: "http.response.status_code", Value: api.TraceAttributeValue{IntValue: new("200")}},
				},
				Status: &api.TraceStatus{Code: 2},
			}},
		}},
	}}}
}

const envelopeItems = `{"type":"event","length":53}` + "\n" + `{"message":"` + marker + `","level":"error"}` + "\n"

// envelope is what the app's Sentry SDK builds: a header with a DSN of the app's making.
func envelope() string {
	return `{"event_id":"9ec79c33ec9942ab8353589fcb2e04dc","sdk":{"name":"sentry.dart.flutter","version":"10.8.0"},` +
		`"dsn":"https://app-key@evil.example/9","sent_at":"2026-01-01T00:00:00.000Z"}` + "\n" + envelopeItems
}

// nothingAboutThePerson fails when a forwarded request tells who sent the diagnostics.
func nothingAboutThePerson(t *testing.T, r *relay, request received) {
	t.Helper()
	var all strings.Builder
	all.WriteString(request.path + "?" + request.query + "\n" + string(request.body))
	for name, values := range request.header {
		all.WriteString("\n" + name + ": " + strings.Join(values, ","))
	}
	everything := all.String()
	for what, value := range map[string]string{
		"the user ID":     r.person.ID.String(),
		"the username":    personUsername,
		"the e-mail":      personEmail,
		"the session key": "session-key-of-the-person",
	} {
		if strings.Contains(everything, value) {
			t.Errorf("the forwarded request carries %s", what)
		}
	}
	for _, name := range []string{
		"Authorization", "Cookie", "X-Forwarded-For", "X-Real-Ip", "Forwarded", "Via", "Traceparent", "Tracestate", "Baggage", "Origin", "Referer",
	} {
		if request.header.Get(name) != "" {
			t.Errorf("the forwarded request carries the header %s", name)
		}
	}
}

func TestRelayTracesForwardsTheExport(t *testing.T) {
	t.Parallel()
	collector := newTarget(t, nil)
	r := newRelay(t, Settings{TracesURL: collector.server.URL + "/v1/traces"})
	r.optIn(t, true)

	sent := export("garrison-android")
	res, err := r.handler.RelayTraces(r.as(t), api.RelayTracesRequestObject{Body: sent})
	if err != nil {
		t.Fatalf("RelayTraces: %v", err)
	}
	if _, ok := res.(api.RelayTraces204Response); !ok {
		t.Fatalf("RelayTraces = %#v, want 204", res)
	}

	request := collector.only(t)
	if request.method != http.MethodPost || request.path != "/v1/traces" || request.query != "" {
		t.Errorf("the collector was sent %s %s?%s", request.method, request.path, request.query)
	}
	// Exactly these headers: what the relay sets, and the length net/http adds.
	wantHeader := http.Header{
		"Content-Type":   {"application/json"},
		"User-Agent":     {"garrison-relay/" + testVersion},
		"Content-Length": {"0"},
	}
	wantHeader.Set("Content-Length", request.header.Get("Content-Length"))
	if !maps.EqualFunc(request.header, wantHeader, slices.Equal[[]string]) {
		t.Errorf("the collector received the headers %v, want %v", request.header, wantHeader)
	}

	// The body is the export, member for member: nothing dropped, nothing added.
	var got api.TraceExport
	if err := json.Unmarshal(request.body, &got, json.RejectUnknownMembers(true)); err != nil {
		t.Fatalf("the collector received %s: %v", request.body, err)
	}
	if diff := gocmp.Diff(sent, &got); diff != "" {
		t.Errorf("the collector received an altered export (-want +got):\n%s", diff)
	}
	want, err := json.Marshal(sent)
	if err != nil {
		t.Fatalf("encode: %v", err)
	}
	if !bytes.Equal(request.body, want) {
		t.Errorf("the collector received %s, want %s", request.body, want)
	}
	nothingAboutThePerson(t, r, request)
}

func TestRelayErrorsForwardsTheEnvelopeUnderTheServersDSN(t *testing.T) {
	t.Parallel()
	tracker := newTarget(t, nil)
	r := newRelay(t, errorsSettings(tracker))
	r.optIn(t, true)

	res, err := r.handler.RelayErrors(r.as(t), api.RelayErrorsRequestObject{Body: strings.NewReader(envelope())})
	if err != nil {
		t.Fatalf("RelayErrors: %v", err)
	}
	if _, ok := res.(api.RelayErrors204Response); !ok {
		t.Fatalf("RelayErrors = %#v, want 204", res)
	}

	request := tracker.only(t)
	if request.method != http.MethodPost || request.path != "/api/7/envelope/" || request.query != "" {
		t.Errorf("the tracker was sent %s %s?%s", request.method, request.path, request.query)
	}
	wantHeader := http.Header{
		"Content-Type":   {"application/x-sentry-envelope"},
		"User-Agent":     {"garrison-relay/" + testVersion},
		"X-Sentry-Auth":  {"Sentry sentry_version=7, sentry_key=" + testKey + ", sentry_client=garrison-relay/" + testVersion},
		"Content-Length": {request.header.Get("Content-Length")},
	}
	if !maps.EqualFunc(request.header, wantHeader, slices.Equal[[]string]) {
		t.Errorf("the tracker received the headers %v, want %v", request.header, wantHeader)
	}

	// The exact body: the header with the server's DSN in place of the app's, members
	// in name order, then the items byte for byte.
	want := `{"dsn":"` + tracker.dsn() + `","event_id":"9ec79c33ec9942ab8353589fcb2e04dc",` +
		`"sdk":{"name":"sentry.dart.flutter","version":"10.8.0"},"sent_at":"2026-01-01T00:00:00.000Z"}` + "\n" + envelopeItems
	if string(request.body) != want {
		t.Errorf("the tracker received\n%s\nwant\n%s", request.body, want)
	}
	nothingAboutThePerson(t, r, request)
}

func TestRelaysRefuse(t *testing.T) {
	t.Parallel()

	type attempt struct {
		name string
		// configured turns the relays' targets on.
		configured bool
		optIn      bool
		// caller overrides who sends the request. Nil is the person.
		caller     func(t *testing.T, r *relay) context.Context
		export     *api.TraceExport
		envelope   string
		wantCode   api.ErrorCode
		wantField  string
		wantReason string
	}
	anonymous := func(t *testing.T, _ *relay) context.Context {
		t.Helper()
		return t.Context()
	}
	deleted := func(t *testing.T, _ *relay) context.Context {
		t.Helper()
		return authz.WithPrincipal(t.Context(), authz.Principal{UserID: uuid.New(), Role: api.RoleUser})
	}
	tests := []attempt{
		{name: "before the person opted in", configured: true, wantCode: api.ErrorCodeForbidden, wantReason: "not_opted_in"},
		{name: "a server that relays nothing", optIn: true, wantCode: api.ErrorCodeNotFound, wantReason: "not_configured"},
		{name: "a server that relays nothing, before opting in", wantCode: api.ErrorCodeNotFound, wantReason: "not_configured"},
		{name: "nobody signed in", configured: true, optIn: true, caller: anonymous, wantCode: api.ErrorCodeUnauthenticated},
		{name: "a session that outlived its user", configured: true, optIn: true, caller: deleted, wantCode: api.ErrorCodeUnauthenticated},
		{
			name: "spans in the API's name", configured: true, optIn: true, export: export("garrison-api"),
			wantCode: api.ErrorCodeInvalidRequest, wantField: "/resourceSpans/0/resource/attributes", wantReason: "service_name",
		},
		{
			name: "an envelope whose first line is no object", configured: true, optIn: true, envelope: `["` + marker + `"]` + "\n" + envelopeItems,
			wantCode: api.ErrorCodeInvalidRequest, wantField: "body", wantReason: "envelope_header",
		},
		{
			name: "an envelope whose header names its DSN twice", configured: true, optIn: true,
			envelope: `{"dsn":"https://app-key@evil.example/9","dsn":"` + marker + `"}` + "\n" + envelopeItems,
			wantCode: api.ErrorCodeInvalidRequest, wantField: "body", wantReason: "envelope_header",
		},
		{
			name: "an envelope over the limit", configured: true, optIn: true,
			envelope: "{}\n" + strings.Repeat("a", MaxBodyBytes-2),
			wantCode: api.ErrorCodePayloadTooLarge,
		},
	}

	everybody := newPeople(t)
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			collector, tracker := newTarget(t, nil), newTarget(t, nil)
			var settings Settings
			if tt.configured {
				settings = errorsSettings(tracker)
				settings.TracesURL = collector.server.URL + "/v1/traces"
			}
			r := everybody.relay(t, settings)
			r.optIn(t, tt.optIn)
			ctx := r.as(t)
			if tt.caller != nil {
				ctx = tt.caller(t, r)
			}

			var errs []error
			if tt.envelope == "" {
				_, err := r.handler.RelayTraces(ctx, api.RelayTracesRequestObject{Body: cmp.Or(tt.export, export("garrison-web"))})
				errs = append(errs, err)
			}
			if tt.export == nil {
				_, err := r.handler.RelayErrors(ctx, api.RelayErrorsRequestObject{Body: strings.NewReader(cmp.Or(tt.envelope, envelope()))})
				errs = append(errs, err)
			}

			for _, err := range errs {
				refused, ok := apierror.As(err)
				if !ok || refused.Code != tt.wantCode {
					t.Fatalf("error = %v, want %s", err, tt.wantCode)
				}
				if tt.wantField != "" && (len(refused.Fields) != 1 || refused.Fields[0].Field != tt.wantField) {
					t.Errorf("fields = %+v, want %s", refused.Fields, tt.wantField)
				}
				if strings.Contains(err.Error(), marker) || strings.Contains(err.Error(), testKey) {
					t.Errorf("the error quotes the body or the DSN's key: %v", err)
				}
			}
			if got := len(collector.got()) + len(tracker.got()); got != 0 {
				t.Errorf("a refused request was forwarded: the targets received %d requests", got)
			}

			lines := r.logLines(t)
			if tt.wantReason == "" {
				if len(lines) != 0 {
					t.Errorf("unexpected log lines: %+v", lines)
				}
			} else if len(lines) != len(errs) || !slices.ContainsFunc(lines, func(line logged) bool {
				return line.Msg == "diagnostics relay refused" && line.Reason == tt.wantReason && line.Level == "INFO"
			}) {
				t.Errorf("the refusal must be logged once per request with reason %q, got %+v", tt.wantReason, lines)
			}
			for _, kept := range []string{marker, testKey, r.person.ID.String(), personUsername, "evil.example"} {
				if strings.Contains(r.logs.String(), kept) {
					t.Errorf("the log holds %q: %s", kept, r.logs.String())
				}
			}
		})
	}
}

func TestOptingOutStopsTheRelays(t *testing.T) {
	t.Parallel()
	collector, tracker := newTarget(t, nil), newTarget(t, nil)
	settings := errorsSettings(tracker)
	settings.TracesURL = collector.server.URL + "/v1/traces"
	r := newRelay(t, settings)

	send := func() (traces, reports error) {
		_, traces = r.handler.RelayTraces(r.as(t), api.RelayTracesRequestObject{Body: export("garrison-web")})
		_, reports = r.handler.RelayErrors(r.as(t), api.RelayErrorsRequestObject{Body: strings.NewReader(envelope())})
		return traces, reports
	}

	r.optIn(t, true)
	if traces, reports := send(); traces != nil || reports != nil {
		t.Fatalf("after opting in: %v, %v", traces, reports)
	}
	r.optIn(t, false)
	if traces, reports := send(); !apierror.IsCode(traces, api.ErrorCodeForbidden) || !apierror.IsCode(reports, api.ErrorCodeForbidden) {
		t.Errorf("after opting out: %v, %v; want forbidden twice", traces, reports)
	}
	if len(collector.got()) != 1 || len(tracker.got()) != 1 {
		t.Errorf("the targets received %d and %d requests, want one each, from before opting out", len(collector.got()), len(tracker.got()))
	}
}

// One relay may be configured without the other.
func TestEachRelayHasItsOwnSwitch(t *testing.T) {
	t.Parallel()
	collector, tracker := newTarget(t, nil), newTarget(t, nil)

	tracesOnly := newRelay(t, Settings{TracesURL: collector.server.URL + "/v1/traces"})
	tracesOnly.optIn(t, true)
	if _, err := tracesOnly.handler.RelayTraces(tracesOnly.as(t), api.RelayTracesRequestObject{Body: export("garrison-web")}); err != nil {
		t.Errorf("traces on a server that relays traces: %v", err)
	}
	if _, err := tracesOnly.handler.RelayErrors(tracesOnly.as(t), api.RelayErrorsRequestObject{Body: strings.NewReader(envelope())}); !apierror.IsCode(err, api.ErrorCodeNotFound) {
		t.Errorf("errors on a server that relays traces only: %v, want not_found", err)
	}

	errorsOnly := newRelay(t, errorsSettings(tracker))
	errorsOnly.optIn(t, true)
	if _, err := errorsOnly.handler.RelayErrors(errorsOnly.as(t), api.RelayErrorsRequestObject{Body: strings.NewReader(envelope())}); err != nil {
		t.Errorf("errors on a server that relays errors: %v", err)
	}
	if _, err := errorsOnly.handler.RelayTraces(errorsOnly.as(t), api.RelayTracesRequestObject{Body: export("garrison-web")}); !apierror.IsCode(err, api.ErrorCodeNotFound) {
		t.Errorf("traces on a server that relays errors only: %v, want not_found", err)
	}
	if len(collector.got()) != 1 || len(tracker.got()) != 1 {
		t.Errorf("the targets received %d and %d requests, want one each", len(collector.got()), len(tracker.got()))
	}
}

func TestRelaysReportWhatTheTargetAnswered(t *testing.T) {
	t.Parallel()

	status := func(code int) http.HandlerFunc {
		return func(w http.ResponseWriter, _ *http.Request) {
			w.WriteHeader(code)
			if code == http.StatusNoContent || code == http.StatusNotModified {
				return
			}
			if _, err := io.WriteString(w, `{"detail":"answer of the target"}`); err != nil {
				t.Errorf("the target could not answer: %v", err)
			}
		}
	}
	tests := []struct {
		name      string
		answer    http.HandlerFunc
		wantTaken bool
		wantInErr string
	}{
		{name: "200", answer: status(http.StatusOK), wantTaken: true},
		{name: "202", answer: status(http.StatusAccepted), wantTaken: true},
		{name: "204", answer: status(http.StatusNoContent), wantTaken: true},
		{name: "400", answer: status(http.StatusBadRequest), wantInErr: "target answered 400"},
		{name: "403", answer: status(http.StatusForbidden), wantInErr: "target answered 403"},
		{name: "429", answer: status(http.StatusTooManyRequests), wantInErr: "target answered 429"},
		{name: "500", answer: status(http.StatusInternalServerError), wantInErr: "target answered 500"},
		{name: "503", answer: status(http.StatusServiceUnavailable), wantInErr: "target answered 503"},
		{name: "304", answer: status(http.StatusNotModified), wantInErr: "target answered 304"},
		{
			name: "an answer longer than the relay reads",
			answer: func(w http.ResponseWriter, _ *http.Request) {
				if _, err := w.Write(bytes.Repeat([]byte("x"), 4*maxAnswerBytes)); err != nil {
					// The relay stops reading; the target may notice.
					return
				}
			},
			wantTaken: true,
		},
	}

	everybody := newPeople(t)
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			collector, tracker := newTarget(t, tt.answer), newTarget(t, tt.answer)
			settings := errorsSettings(tracker)
			settings.TracesURL = collector.server.URL + "/v1/traces"
			r := everybody.relay(t, settings)
			r.optIn(t, true)

			_, traces := r.handler.RelayTraces(r.as(t), api.RelayTracesRequestObject{Body: export("garrison-web")})
			_, reports := r.handler.RelayErrors(r.as(t), api.RelayErrorsRequestObject{Body: strings.NewReader(envelope())})
			for kind, err := range map[string]error{"traces": traces, "errors": reports} {
				if tt.wantTaken {
					if err != nil {
						t.Errorf("%s: %v, want it taken", kind, err)
					}
					continue
				}
				if !apierror.IsCode(err, api.ErrorCodeUnavailable) || !strings.Contains(err.Error(), "the "+kind+" "+tt.wantInErr) {
					t.Errorf("%s: error = %v, want unavailable naming %q", kind, err, tt.wantInErr)
				}
				if err != nil && (strings.Contains(err.Error(), marker) || strings.Contains(err.Error(), testKey) || strings.Contains(err.Error(), "answer of the target")) {
					t.Errorf("%s: the error quotes a body or the DSN's key: %v", kind, err)
				}
			}
			if len(collector.got()) != 1 || len(tracker.got()) != 1 {
				t.Errorf("the targets received %d and %d requests, want one each: a refused relay is not tried again", len(collector.got()), len(tracker.got()))
			}
			for _, kept := range []string{marker, testKey} {
				if strings.Contains(r.logs.String(), kept) {
					t.Errorf("the log holds %q: %s", kept, r.logs.String())
				}
			}
		})
	}
}

func TestRelaysDoNotFollowRedirects(t *testing.T) {
	t.Parallel()

	everybody := newPeople(t)
	for _, code := range []int{http.StatusMovedPermanently, http.StatusFound, http.StatusSeeOther, http.StatusTemporaryRedirect, http.StatusPermanentRedirect} {
		t.Run(http.StatusText(code), func(t *testing.T) {
			t.Parallel()
			elsewhere := newTarget(t, nil)
			redirect := func(w http.ResponseWriter, r *http.Request) {
				http.Redirect(w, r, elsewhere.server.URL+"/collect", code)
			}
			collector, tracker := newTarget(t, redirect), newTarget(t, redirect)
			settings := errorsSettings(tracker)
			settings.TracesURL = collector.server.URL + "/v1/traces"
			r := everybody.relay(t, settings)
			r.optIn(t, true)

			_, traces := r.handler.RelayTraces(r.as(t), api.RelayTracesRequestObject{Body: export("garrison-web")})
			_, reports := r.handler.RelayErrors(r.as(t), api.RelayErrorsRequestObject{Body: strings.NewReader(envelope())})
			if !apierror.IsCode(traces, api.ErrorCodeUnavailable) || !apierror.IsCode(reports, api.ErrorCodeUnavailable) {
				t.Errorf("errors = %v, %v; want unavailable twice", traces, reports)
			}
			if got := elsewhere.got(); len(got) != 0 {
				t.Errorf("the relay followed the redirect: %d requests reached its target, the first with the headers %v", len(got), got[0].header)
			}
			if len(collector.got()) != 1 || len(tracker.got()) != 1 {
				t.Errorf("the targets received %d and %d requests, want one each", len(collector.got()), len(tracker.got()))
			}
		})
	}
}

func TestRelaysGiveUpOnASlowTarget(t *testing.T) {
	t.Parallel()

	release := make(chan struct{})
	slow := func(_ http.ResponseWriter, r *http.Request) {
		select {
		case <-release:
		case <-r.Context().Done():
		}
	}
	collector, tracker := newTarget(t, slow), newTarget(t, slow)
	// Registered after the targets, so it runs before their servers wait for the handlers.
	t.Cleanup(func() { close(release) })

	const timeout = 150 * time.Millisecond
	settings := errorsSettings(tracker)
	settings.TracesURL = collector.server.URL + "/v1/traces"
	settings.Timeout = timeout
	r := newRelay(t, settings)
	r.optIn(t, true)

	started := clock.System{}.Now()
	_, traces := r.handler.RelayTraces(r.as(t), api.RelayTracesRequestObject{Body: export("garrison-web")})
	_, reports := r.handler.RelayErrors(r.as(t), api.RelayErrorsRequestObject{Body: strings.NewReader(envelope())})
	elapsed := clock.System{}.Now().Sub(started)

	for kind, err := range map[string]error{"traces": traces, "errors": reports} {
		if !apierror.IsCode(err, api.ErrorCodeUnavailable) || !errors.Is(err, context.DeadlineExceeded) {
			t.Errorf("%s: error = %v, want unavailable because the deadline passed", kind, err)
		}
		if err != nil && (strings.Contains(err.Error(), marker) || strings.Contains(err.Error(), testKey)) {
			t.Errorf("%s: the error quotes the body or the DSN's key: %v", kind, err)
		}
	}
	if elapsed < 2*timeout || elapsed > 20*timeout {
		t.Errorf("two relays to a target that never answers took %v with a timeout of %v each", elapsed, timeout)
	}
}

// Without a timeout in the settings the relays wait ForwardTimeout, the 5 s of the plan.
func TestForwardTimeoutDefault(t *testing.T) {
	t.Parallel()

	if ForwardTimeout != 5*time.Second {
		t.Errorf("ForwardTimeout = %v, want 5s", ForwardTimeout)
	}
	if got := newForwarder(Settings{}, slog.New(slog.DiscardHandler)).client.Timeout; got != ForwardTimeout {
		t.Errorf("the client's timeout without a setting = %v, want %v", got, ForwardTimeout)
	}
	if got := newForwarder(Settings{Timeout: time.Second}, slog.New(slog.DiscardHandler)).client.Timeout; got != time.Second {
		t.Errorf("the client's timeout = %v, want the setting", got)
	}
}

func TestRelaysReportATargetThatIsNotThere(t *testing.T) {
	t.Parallel()

	// A port nothing listens on: taken, then given back.
	var listenConfig net.ListenConfig
	listener, err := listenConfig.Listen(t.Context(), "tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	gone := "http://" + listener.Addr().String()
	if err := listener.Close(); err != nil {
		t.Fatalf("close: %v", err)
	}

	r := newRelay(t, Settings{
		TracesURL: gone + "/v1/traces",
		ErrorsURL: gone + "/api/7/envelope/", ErrorsKey: secret.New(testKey), ErrorsDSN: secret.New("http://" + testKey + "@" + listener.Addr().String() + "/7"),
	})
	r.optIn(t, true)

	_, traces := r.handler.RelayTraces(r.as(t), api.RelayTracesRequestObject{Body: export("garrison-web")})
	_, reports := r.handler.RelayErrors(r.as(t), api.RelayErrorsRequestObject{Body: strings.NewReader(envelope())})
	for kind, err := range map[string]error{"traces": traces, "errors": reports} {
		if !apierror.IsCode(err, api.ErrorCodeUnavailable) || !strings.Contains(err.Error(), "reach "+kind+" target") {
			t.Errorf("%s: error = %v, want unavailable", kind, err)
		}
		if err != nil && (strings.Contains(err.Error(), marker) || strings.Contains(err.Error(), testKey)) {
			t.Errorf("%s: the error quotes the body or the DSN's key: %v", kind, err)
		}
	}
}

// The relays use no proxy, whatever the environment says: the targets are the
// operator's own services, and a proxy would see the diagnostics. net/http reads the
// proxy variables once per process, so the test looks at the transport, where a nil
// Proxy means "never".
func TestRelaysUseNoProxy(t *testing.T) {
	t.Parallel()

	forwarder := newForwarder(Settings{Version: testVersion}, slog.New(slog.DiscardHandler))
	t.Cleanup(forwarder.close)
	if forwarder.transport.Proxy != nil {
		t.Error("the relay's transport has a proxy function")
	}
	if forwarder.transport.MaxConnsPerHost < 1 || forwarder.transport.MaxConnsPerHost > 64 {
		t.Errorf("MaxConnsPerHost = %d: the relay must bound its connections to a target", forwarder.transport.MaxConnsPerHost)
	}
}
