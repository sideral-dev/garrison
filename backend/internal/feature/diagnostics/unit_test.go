package diagnostics

import (
	"bytes"
	"encoding/json/jsontext"
	"encoding/json/v2"
	"errors"
	"slices"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
)

// serverDSN is the DSN of the stand-in error tracker in the unit tests.
const serverDSN = "https://0123456789abcdef0123456789abcdef@errors.example.com/7"

func withServerDSN(envelope []byte, dsn string) ([]byte, error) {
	rewritten, items, hasItems, err := prepareEnvelope(envelope, dsn)
	if err != nil {
		return nil, err
	}
	if !hasItems {
		return rewritten, nil
	}
	return slices.Concat(rewritten, []byte{'\n'}, items), nil
}

func resource(attributes ...api.TraceAttribute) api.TraceResourceSpans {
	return api.TraceResourceSpans{
		Resource: api.TraceResource{Attributes: attributes},
		ScopeSpans: []api.TraceScopeSpans{{Spans: []api.TraceSpan{{
			TraceId: "4bf92f3577b34da6a3ce929d0e0e4736", SpanId: "00f067aa0ba902b7", Name: "GET /v1/me", Kind: 3,
			StartTimeUnixNano: "1767225600000000000", EndTimeUnixNano: "1767225600050000000",
		}}}},
	}
}

func text(key, value string) api.TraceAttribute {
	return api.TraceAttribute{Key: key, Value: api.TraceAttributeValue{StringValue: &value}}
}

func TestCheckServiceNames(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name      string
		export    *api.TraceExport
		wantField string
	}{
		{name: "web", export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.name", "garrison-web"))}}},
		{name: "android", export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.name", "garrison-android"))}}},
		{name: "ios", export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.name", "garrison-ios"))}}},
		{name: "macos", export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.name", "garrison-macos"))}}},
		{name: "linux", export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.name", "garrison-linux"))}}},
		{name: "windows", export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.name", "garrison-windows"))}}},
		{
			name: "the name among other attributes",
			export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{
				resource(text("service.version", "1.0.0"), text("service.name", "garrison-linux"), text("os.type", "linux")),
			}},
		},
		{
			name: "several resources, each named",
			export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{
				resource(text("service.name", "garrison-web")), resource(text("service.name", "garrison-ios")),
			}},
		},
		{
			name:      "the API's own name",
			export:    &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.name", "garrison-api"))}},
			wantField: "/resourceSpans/0/resource/attributes",
		},
		{
			name:      "a name that only starts right",
			export:    &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.name", "garrison-webhook"))}},
			wantField: "/resourceSpans/0/resource/attributes",
		},
		{
			name:      "another case",
			export:    &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.name", "Garrison-Web"))}},
			wantField: "/resourceSpans/0/resource/attributes",
		},
		{
			name:      "an empty name",
			export:    &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.name", ""))}},
			wantField: "/resourceSpans/0/resource/attributes",
		},
		{
			name:      "no name",
			export:    &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text("service.version", "1.0.0"))}},
			wantField: "/resourceSpans/0/resource/attributes",
		},
		{
			name: "a name that is a number",
			export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(
				api.TraceAttribute{Key: "service.name", Value: api.TraceAttributeValue{IntValue: new("7")}},
			)}},
			wantField: "/resourceSpans/0/resource/attributes",
		},
		{
			name: "the name twice, the second one the API's",
			export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{
				resource(text("service.name", "garrison-web"), text("service.name", "garrison-api")),
			}},
			wantField: "/resourceSpans/0/resource/attributes",
		},
		{
			name: "the name twice, both allowed",
			export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{
				resource(text("service.name", "garrison-web"), text("service.name", "garrison-web")),
			}},
			wantField: "/resourceSpans/0/resource/attributes",
		},
		{
			name: "the second resource under another name",
			export: &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{
				resource(text("service.name", "garrison-web")), resource(text("service.name", "garrison-api")),
			}},
			wantField: "/resourceSpans/1/resource/attributes",
		},
		{name: "no body", export: nil, wantField: "body"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			_, err := checkTraceExport(tt.export)
			if tt.wantField == "" {
				if err != nil {
					t.Fatalf("checkTraceExport: %v", err)
				}
				return
			}
			refused, ok := apierror.As(err)
			if !ok || refused.Code != api.ErrorCodeInvalidRequest || len(refused.Fields) != 1 || refused.Fields[0].Field != tt.wantField {
				t.Fatalf("checkTraceExport = %v, want invalid_request for %s", err, tt.wantField)
			}
			if strings.Contains(err.Error(), "garrison-api") || strings.Contains(err.Error(), "webhook") {
				t.Errorf("the error quotes the refused name: %v", err)
			}
		})
	}
}

// header decodes the first line of an envelope.
func header(t *testing.T, envelope []byte) map[string]jsontext.Value {
	t.Helper()
	line, _, _ := bytes.Cut(envelope, []byte{'\n'})
	var members map[string]jsontext.Value
	if err := json.Unmarshal(line, &members); err != nil {
		t.Fatalf("the header %q is not a JSON object: %v", line, err)
	}
	return members
}

func TestWithServerDSN(t *testing.T) {
	t.Parallel()

	const items = `{"type":"event","length":34}` + "\n" + `{"message":"boom","level":"error"}` + "\n"

	tests := []struct {
		name     string
		envelope string
		// wantRest is everything after the header line, which must pass unchanged.
		wantRest    string
		wantMembers map[string]string
	}{
		{
			name:        "the app's DSN is replaced",
			envelope:    `{"event_id":"9ec79c33ec9942ab8353589fcb2e04dc","dsn":"https://app-key@evil.example/9","sent_at":"2026-01-01T00:00:00.000Z"}` + "\n" + items,
			wantRest:    "\n" + items,
			wantMembers: map[string]string{"event_id": `"9ec79c33ec9942ab8353589fcb2e04dc"`, "sent_at": `"2026-01-01T00:00:00.000Z"`},
		},
		{
			name:        "a header without a DSN gets one",
			envelope:    `{"event_id":"9ec79c33ec9942ab8353589fcb2e04dc","sdk":{"name":"sentry.dart.flutter","version":"10.8.0"}}` + "\n" + items,
			wantRest:    "\n" + items,
			wantMembers: map[string]string{"event_id": `"9ec79c33ec9942ab8353589fcb2e04dc"`, "sdk": `{"name":"sentry.dart.flutter","version":"10.8.0"}`},
		},
		{
			name:        "a DSN that is no string is replaced too",
			envelope:    `{"dsn":{"nested":["https://app-key@evil.example/9"]}}` + "\n" + items,
			wantRest:    "\n" + items,
			wantMembers: map[string]string{},
		},
		{name: "an empty header", envelope: "{}\n" + items, wantRest: "\n" + items, wantMembers: map[string]string{}},
		{name: "a header and nothing else", envelope: `{"event_id":"9ec79c33ec9942ab8353589fcb2e04dc"}`, wantRest: "", wantMembers: map[string]string{"event_id": `"9ec79c33ec9942ab8353589fcb2e04dc"`}},
		{name: "a header and a line end", envelope: "{}\n", wantRest: "\n", wantMembers: map[string]string{}},
		{name: "white space around the header", envelope: " \t{ \"a\" : 1 } \r\n" + items, wantRest: "\n" + items, wantMembers: map[string]string{"a": "1"}},
		{
			name:        "a later line that looks like a header stays as it is",
			envelope:    "{}\n" + `{"type":"event"}` + "\n" + `{"dsn":"https://app-key@evil.example/9"}` + "\n",
			wantRest:    "\n" + `{"type":"event"}` + "\n" + `{"dsn":"https://app-key@evil.example/9"}` + "\n",
			wantMembers: map[string]string{},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			got, err := withServerDSN([]byte(tt.envelope), serverDSN)
			if err != nil {
				t.Fatalf("withServerDSN: %v", err)
			}
			line, rest, found := bytes.Cut(got, []byte{'\n'})
			if found {
				rest = append([]byte{'\n'}, rest...)
			}
			if string(rest) != tt.wantRest {
				t.Errorf("after the header: %q, want %q", rest, tt.wantRest)
			}
			if bytes.ContainsAny(line, "\r\n") {
				t.Errorf("the header %q spans more than one line", line)
			}

			members := header(t, got)
			if dsn := string(members["dsn"]); dsn != `"`+serverDSN+`"` {
				t.Errorf("dsn = %s, want the server's", dsn)
			}
			delete(members, "dsn")
			if len(members) != len(tt.wantMembers) {
				t.Errorf("the header has members %v, want %v", members, tt.wantMembers)
			}
			for name, want := range tt.wantMembers {
				if string(members[name]) != want {
					t.Errorf("member %s = %s, want %s", name, members[name], want)
				}
			}
			if strings.Contains(string(line), "evil.example") {
				t.Errorf("the app's DSN is still in the header: %s", line)
			}
		})
	}
}

func TestWithServerDSNRefusesWhatIsNoHeader(t *testing.T) {
	t.Parallel()

	for name, envelope := range map[string]string{
		"nothing":                      "",
		"an empty first line":          "\n{}\n",
		"an array":                     `["dsn"]` + "\n",
		"a string":                     `"dsn"` + "\n",
		"a number":                     "1\n",
		"null":                         "null\n",
		"true":                         "true\n",
		"an object that does not end":  `{"event_id":"9ec79c33"` + "\n}\n",
		"two objects on one line":      `{}{}` + "\n",
		"text after the object":        `{} x` + "\n",
		"a member named twice":         `{"dsn":"a","dsn":"b"}` + "\n",
		"a member that is not JSON":    `{"a":01}` + "\n",
		"text that is not UTF-8":       "{\"a\":\"\xff\"}\n",
		"an escaped lone surrogate":    `{"a":"\ud800"}` + "\n",
		"a compressed body":            "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff",
		"a carriage return for a line": "{}\r{}",
	} {
		got, err := withServerDSN([]byte(envelope), serverDSN)
		if !errors.Is(err, errEnvelopeHeader) || got != nil {
			t.Errorf("%s: withServerDSN = %q, %v; want errEnvelopeHeader", name, got, err)
		}
	}
}

func TestWithServerDSNRefusesMalformedItems(t *testing.T) {
	t.Parallel()

	for name, envelope := range map[string]string{
		"disallowed item type":       "{}\n" + `{"type":"transaction"}` + "\n{}\n",
		"disallowed attachment item": "{}\n" + `{"type":"attachment","length":4}` + "\nabcd\n",
		"truncated item length":      "{}\n" + `{"type":"event","length":100}` + "\n{}\n",
		"negative item length":       "{}\n" + `{"type":"event","length":-1}` + "\n{}\n",
		"too many items":             "{}\n" + strings.Repeat(`{"type":"event","length":2}`+"\n{}\n", maxEnvelopeItems+1),
	} {
		got, err := withServerDSN([]byte(envelope), serverDSN)
		if !errors.Is(err, errEnvelopeItems) || got != nil {
			t.Errorf("%s: withServerDSN = %q, %v; want errEnvelopeItems", name, got, err)
		}
	}
}

func TestCheckTraceExportValidatesIDsAndNumbers(t *testing.T) {
	t.Parallel()

	base := func() *api.TraceExport {
		return &api.TraceExport{ResourceSpans: []api.TraceResourceSpans{resource(text(serviceNameKey, "garrison-web"))}}
	}

	t.Run("all-zero traceId", func(t *testing.T) {
		t.Parallel()
		req := base()
		req.ResourceSpans[0].ScopeSpans[0].Spans[0].TraceId = strings.Repeat("0", 32)
		if _, err := checkTraceExport(req); err == nil {
			t.Error("all-zero traceId must be rejected")
		}
	})

	t.Run("all-zero spanId", func(t *testing.T) {
		t.Parallel()
		req := base()
		req.ResourceSpans[0].ScopeSpans[0].Spans[0].SpanId = strings.Repeat("0", 16)
		if _, err := checkTraceExport(req); err == nil {
			t.Error("all-zero spanId must be rejected")
		}
	})

	t.Run("end before start", func(t *testing.T) {
		t.Parallel()
		req := base()
		req.ResourceSpans[0].ScopeSpans[0].Spans[0].StartTimeUnixNano = "200"
		req.ResourceSpans[0].ScopeSpans[0].Spans[0].EndTimeUnixNano = "100"
		if _, err := checkTraceExport(req); err == nil {
			t.Error("end < start must be rejected")
		}
	})

	t.Run("uint64 overflow timestamp", func(t *testing.T) {
		t.Parallel()
		req := base()
		req.ResourceSpans[0].ScopeSpans[0].Spans[0].EndTimeUnixNano = "99999999999999999999"
		if _, err := checkTraceExport(req); err == nil {
			t.Error("uint64 overflow timestamp must be rejected")
		}
	})

	t.Run("int64 overflow intValue", func(t *testing.T) {
		t.Parallel()
		req := base()
		req.ResourceSpans[0].ScopeSpans[0].Spans[0].Attributes = &[]api.TraceAttribute{
			{Key: "http.status_code", Value: api.TraceAttributeValue{IntValue: new("99999999999999999999")}},
		}
		if _, err := checkTraceExport(req); err == nil {
			t.Error("int64 overflow intValue must be rejected")
		}
	})
}

// Whatever bytes arrive, the envelope is refused or leaves with exactly one DSN, the
// server's, in a one-line header, and with every byte after the header untouched.
func FuzzWithServerDSN(f *testing.F) {
	for _, seed := range []string{
		`{"event_id":"9ec79c33ec9942ab8353589fcb2e04dc","dsn":"https://app-key@evil.example/9"}` + "\n" + `{"type":"event"}` + "\n{}\n",
		`{"dsn":"a","dsn":"b"}` + "\n",
		"{}",
		"{\"a\":\"\xff\"}\n",
		`{"dsn":{"dsn":[1,2,{"dsn":null}]}}` + "\n\x00\xff",
		"[]\n",
		`{"dsn":"escaped name"}` + "\n",
		" { } \r\n\n\n",
	} {
		f.Add([]byte(seed))
	}
	f.Fuzz(func(t *testing.T, envelope []byte) {
		got, err := withServerDSN(bytes.Clone(envelope), serverDSN)
		if err != nil {
			if (!errors.Is(err, errEnvelopeHeader) && !errors.Is(err, errEnvelopeItems)) || got != nil {
				t.Fatalf("withServerDSN(%q) = %q, %v", envelope, got, err)
			}
			return
		}

		_, wantRest, hadItems := bytes.Cut(envelope, []byte{'\n'})
		line, rest, hasItems := bytes.Cut(got, []byte{'\n'})
		if hadItems != hasItems || !bytes.Equal(rest, wantRest) {
			t.Fatalf("after the header: %q, want %q", rest, wantRest)
		}
		if !utf8.Valid(line) {
			t.Fatalf("the header %q is not UTF-8", line)
		}
		// A strict decoder: it fails on a member named twice.
		var members map[string]jsontext.Value
		if err := json.Unmarshal(line, &members); err != nil {
			t.Fatalf("the header %q is not one JSON object: %v", line, err)
		}
		if string(members["dsn"]) != `"`+serverDSN+`"` {
			t.Fatalf("dsn = %s, want the server's", members["dsn"])
		}
	})
}

func TestClientNameIsOneToken(t *testing.T) {
	t.Parallel()

	for version, want := range map[string]string{
		"1.2.3":            "garrison-relay/1.2.3",
		"3f9c2ab":          "garrison-relay/3f9c2ab",
		"v1.0.0-rc.1_x":    "garrison-relay/v1.0.0-rc.1_x",
		"":                 "garrison-relay/dev",
		"1.0, sentry_key=": "garrison-relay/1.0--sentry_key-",
		"a b\r\nX-Evil: 1": "garrison-relay/a-b--X-Evil--1",
		"ünï":              "garrison-relay/-n-",
	} {
		if got := clientName(version); got != want {
			t.Errorf("clientName(%q) = %q, want %q", version, got, want)
		}
	}
}

func TestSentryAuth(t *testing.T) {
	t.Parallel()

	got := sentryAuth(secret.New("0123456789abcdef0123456789abcdef"), "1.2.3")
	want := "Sentry sentry_version=7, sentry_key=0123456789abcdef0123456789abcdef, sentry_client=garrison-relay/1.2.3"
	if got != want {
		t.Errorf("sentryAuth = %q, want %q", got, want)
	}
}
