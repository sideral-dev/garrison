package httpserver_test

import (
	"io"
	"maps"
	"net/http"
	"slices"
	"strings"
	"testing"

	"github.com/getkin/kin-openapi/openapi3"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
)

// traceExport is an OTLP/HTTP JSON export request as the app sends it.
const traceExport = `{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"garrison-web"}}]},` +
	`"scopeSpans":[{"scope":{"name":"garrison"},"spans":[{"traceId":"4bf92f3577b34da6a3ce929d0e0e4736","spanId":"00f067aa0ba902b7",` +
	`"name":"GET /v1/me","kind":3,"startTimeUnixNano":"1767225600000000000","endTimeUnixNano":"1767225600050000000",` +
	`"attributes":[{"key":"http.response.status_code","value":{"intValue":"200"}}],"status":{"code":0}}]}]}]}`

func validator(tb testing.TB) http.Handler {
	tb.Helper()
	spec, err := api.GetSpec()
	if err != nil {
		tb.Fatalf("load spec: %v", err)
	}
	passed := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) })
	return httpserver.ValidateRequests(spec, httpserver.NewProblems(discardLogger()))(passed)
}

// Any body gets an answer from the validator: passed on, or refused with a client error.
func FuzzValidateRequests(f *testing.F) {
	for _, seed := range []string{
		`{"username":"alice","password":"hunter2-pw","sessionMode":"cookie"}`,
		`{"username":"alice","username":"bob","password":"x","sessionMode":"cookie"}`,
		"{\"username\":\"alice\",\"password\":\"\xff\",\"sessionMode\":\"cookie\"}",
		`{"username":"alice","password":"\ud800","sessionMode":"cookie"}`,
		`{"username":1,"extra":[{}],"sessionMode":null}`,
		`{"password":"`,
	} {
		f.Add(seed)
	}
	handler := validator(f)
	f.Fuzz(func(t *testing.T, body string) {
		r := newRequest(t, http.MethodPost, "/v1/auth/login", strings.NewReader(body))
		r.Header.Set("Content-Type", "application/json")
		if res := serve(handler, r); res.Code != http.StatusNoContent && res.Code != http.StatusBadRequest {
			t.Fatalf("status = %d for %q: %s", res.Code, body, res.Body.String())
		}
	})
}

// A `format` in a request is enforced only when the validator knows it. This fails when
// the spec uses one in a request that nothing checks; teach it in checkFormats.
func TestEveryRequestFormatIsChecked(t *testing.T) {
	t.Parallel()
	validator(t) // registers the formats that checkFormats adds

	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	hints := map[string]bool{"password": true} // tells clients to mask input; nothing to check

	for path, item := range spec.Paths.Map() {
		for method, operation := range item.Operations() {
			var schemas []*openapi3.SchemaRef
			for _, parameter := range slices.Concat(item.Parameters, operation.Parameters) {
				schemas = append(schemas, parameter.Value.Schema)
			}
			if operation.RequestBody != nil {
				for _, media := range operation.RequestBody.Value.Content {
					schemas = append(schemas, media.Schema)
				}
			}
			for _, schema := range schemas {
				for _, format := range stringFormats(schema, map[*openapi3.Schema]bool{}) {
					if _, checked := openapi3.SchemaStringFormats[format]; !checked && !hints[format] {
						t.Errorf("%s %s: format %q is not checked by the request validator", method, path, format)
					}
				}
			}
		}
	}
}

// stringFormats lists the formats of every string in a schema, nested ones included.
func stringFormats(ref *openapi3.SchemaRef, seen map[*openapi3.Schema]bool) []string {
	if ref == nil || ref.Value == nil || seen[ref.Value] {
		return nil
	}
	schema := ref.Value
	seen[schema] = true

	var formats []string
	if schema.Type.Is(openapi3.TypeString) && schema.Format != "" {
		formats = append(formats, schema.Format)
	}
	nested := slices.Concat(openapi3.SchemaRefs{schema.Items, schema.AdditionalProperties.Schema},
		schema.AllOf, schema.AnyOf, schema.OneOf)
	for _, child := range slices.AppendSeq(nested, maps.Values(schema.Properties)) {
		formats = append(formats, stringFormats(child, seen)...)
	}
	return formats
}

func TestValidateRequests(t *testing.T) {
	t.Parallel()

	const secretValue = "hunter2-pw"

	type fieldError struct{ field, code string }
	tests := []struct {
		name        string
		method      string
		target      string
		contentType string
		body        string
		wantStatus  int
		wantCode    api.ErrorCode
		wantFields  []fieldError
	}{
		{
			name:        "valid body passes",
			method:      http.MethodPost,
			target:      "/v1/auth/login",
			contentType: "application/json",
			body:        `{"username":"alice","password":"` + secretValue + `","sessionMode":"cookie"}`,
			wantStatus:  http.StatusNoContent,
		},
		{
			name:        "charset parameter is accepted",
			method:      http.MethodPost,
			target:      "/v1/auth/login",
			contentType: "application/json; charset=utf-8",
			body:        `{"username":"alice","password":"x","sessionMode":"token"}`,
			wantStatus:  http.StatusNoContent,
		},
		{
			name:        "every broken rule is reported with its field",
			method:      http.MethodPost,
			target:      "/v1/auth/signup",
			contentType: "application/json",
			body:        `{"username":"a","password":"` + secretValue + `","sessionMode":"x","extra":1}`,
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields: []fieldError{
				{"/username", "min_length"},
				{"/password", "min_length"},
				{"/sessionMode", "enum"},
				{"/extra", "unknown_property"},
			},
		},
		{
			name:        "missing property",
			method:      http.MethodPost,
			target:      "/v1/auth/login",
			contentType: "application/json",
			body:        `{"username":"alice","sessionMode":"cookie"}`,
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields:  []fieldError{{"/password", "required"}},
		},
		{
			name:        "malformed json",
			method:      http.MethodPost,
			target:      "/v1/auth/login",
			contentType: "application/json",
			body:        `{"password":"` + secretValue,
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields:  []fieldError{{"body", "malformed"}},
		},
		{
			name:        "invalid UTF-8",
			method:      http.MethodPost,
			target:      "/v1/auth/login",
			contentType: "application/json",
			body:        `{"username":"alice","password":"` + secretValue + "\xff" + `","sessionMode":"cookie"}`,
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields:  []fieldError{{"body", "malformed"}},
		},
		{
			name:        "an escaped lone surrogate",
			method:      http.MethodPost,
			target:      "/v1/auth/login",
			contentType: "application/json",
			body:        `{"username":"alice","password":"` + secretValue + `\ud800","sessionMode":"cookie"}`,
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields:  []fieldError{{"body", "malformed"}},
		},
		{
			name:        "a member named twice",
			method:      http.MethodPost,
			target:      "/v1/auth/login",
			contentType: "application/json",
			body:        `{"username":"alice","username":"bob","password":"` + secretValue + `","sessionMode":"cookie"}`,
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields:  []fieldError{{"body", "malformed"}},
		},
		{
			name:        "wrong content type",
			method:      http.MethodPost,
			target:      "/v1/auth/login",
			contentType: "text/plain",
			body:        secretValue,
			wantStatus:  http.StatusUnsupportedMediaType,
			wantCode:    api.ErrorCodeUnsupportedMediaType,
		},
		{
			name:       "missing body",
			method:     http.MethodPost,
			target:     "/v1/auth/login",
			wantStatus: http.StatusBadRequest,
			wantCode:   api.ErrorCodeInvalidRequest,
		},
		{
			name:       "missing required query parameter",
			method:     http.MethodGet,
			target:     "/v1/auth/oidc/start",
			wantStatus: http.StatusBadRequest,
			wantCode:   api.ErrorCodeInvalidRequest,
			wantFields: []fieldError{{"sessionMode", "required"}},
		},
		{
			name:       "invalid query parameters",
			method:     http.MethodGet,
			target:     "/v1/auth/oidc/start?sessionMode=bogus&codeChallenge=" + secretValue,
			wantStatus: http.StatusBadRequest,
			wantCode:   api.ErrorCodeInvalidRequest,
			wantFields: []fieldError{{"sessionMode", "enum"}},
		},
		{
			name:       "a query parameter that is not a URI",
			method:     http.MethodGet,
			target:     "/v1/auth/oidc/start?sessionMode=token&returnTo=not-a-uri&codeChallenge=" + strings.Repeat("a", 43),
			wantStatus: http.StatusBadRequest,
			wantCode:   api.ErrorCodeInvalidRequest,
			wantFields: []fieldError{{"returnTo", "format"}},
		},
		{
			name:       "an empty URI",
			method:     http.MethodGet,
			target:     "/v1/auth/oidc/start?sessionMode=token&returnTo=&codeChallenge=" + strings.Repeat("a", 43),
			wantStatus: http.StatusBadRequest,
			wantCode:   api.ErrorCodeInvalidRequest,
			wantFields: []fieldError{{"returnTo", "format"}},
		},
		{
			name:        "a trace export passes",
			method:      http.MethodPost,
			target:      "/v1/diagnostics/traces",
			contentType: "application/json",
			body:        traceExport,
			wantStatus:  http.StatusNoContent,
		},
		{
			name:        "a trace export with a member the contract does not name",
			method:      http.MethodPost,
			target:      "/v1/diagnostics/traces",
			contentType: "application/json",
			body:        strings.Replace(traceExport, `"kind":3`, `"kind":3,"events":[{"name":"`+secretValue+`"}]`, 1),
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields:  []fieldError{{"/resourceSpans/0/scopeSpans/0/spans/0/events", "unknown_property"}},
		},
		{
			name:        "a trace export without spans",
			method:      http.MethodPost,
			target:      "/v1/diagnostics/traces",
			contentType: "application/json",
			body:        `{"resourceSpans":[]}`,
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields:  []fieldError{{"/resourceSpans", "min_items"}},
		},
		{
			name:        "a trace export sent as an envelope",
			method:      http.MethodPost,
			target:      "/v1/diagnostics/traces",
			contentType: httpserver.EnvelopeMediaType,
			body:        traceExport,
			wantStatus:  http.StatusUnsupportedMediaType,
			wantCode:    api.ErrorCodeUnsupportedMediaType,
		},
		{
			name:        "an envelope passes",
			method:      http.MethodPost,
			target:      "/v1/diagnostics/errors",
			contentType: httpserver.EnvelopeMediaType,
			body:        "{\"event_id\":\"9ec79c33ec9942ab8353589fcb2e04dc\"}\n{\"type\":\"event\"}\n{}\n",
			wantStatus:  http.StatusNoContent,
		},
		{
			name:        "an envelope with bytes that are no text passes",
			method:      http.MethodPost,
			target:      "/v1/diagnostics/errors",
			contentType: "Application/X-Sentry-Envelope; charset=utf-8",
			body:        "{}\n{\"type\":\"attachment\",\"length\":3}\n\xff\x00\xfe\n",
			wantStatus:  http.StatusNoContent,
		},
		{
			name:        "an envelope sent as JSON",
			method:      http.MethodPost,
			target:      "/v1/diagnostics/errors",
			contentType: "application/json",
			body:        `{"event_id":"` + secretValue + `"}`,
			wantStatus:  http.StatusUnsupportedMediaType,
			wantCode:    api.ErrorCodeUnsupportedMediaType,
		},
		{
			name:       "an envelope without a content type",
			method:     http.MethodPost,
			target:     "/v1/diagnostics/errors",
			body:       "{}\n",
			wantStatus: http.StatusUnsupportedMediaType,
			wantCode:   api.ErrorCodeUnsupportedMediaType,
		},
		{
			name:        "an envelope longer than the contract allows",
			method:      http.MethodPost,
			target:      "/v1/diagnostics/errors",
			contentType: httpserver.EnvelopeMediaType,
			body:        "{}\n" + strings.Repeat("a", 256<<10),
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields:  []fieldError{{"body", "max_length"}},
		},
		{
			name:       "an envelope route without a body",
			method:     http.MethodPost,
			target:     "/v1/diagnostics/errors",
			wantStatus: http.StatusBadRequest,
			wantCode:   api.ErrorCodeInvalidRequest,
		},
		{
			name:        "an envelope sent to an operation that takes JSON",
			method:      http.MethodPost,
			target:      "/v1/auth/login",
			contentType: httpserver.EnvelopeMediaType,
			body:        secretValue,
			wantStatus:  http.StatusUnsupportedMediaType,
			wantCode:    api.ErrorCodeUnsupportedMediaType,
		},
		{
			name:        "a body that is not JSON on an operation that takes none",
			method:      http.MethodGet,
			target:      "/v1/me",
			contentType: httpserver.EnvelopeMediaType,
			body:        secretValue,
			wantStatus:  http.StatusUnsupportedMediaType,
			wantCode:    api.ErrorCodeUnsupportedMediaType,
		},
		{
			name:        "settings with nothing to change",
			method:      http.MethodPatch,
			target:      "/v1/me",
			contentType: "application/json",
			body:        `{}`,
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields:  []fieldError{{"body", "min_properties"}},
		},
		{
			name:        "a setting that is no boolean",
			method:      http.MethodPatch,
			target:      "/v1/me",
			contentType: "application/json",
			body:        `{"diagnosticsOptIn":"yes"}`,
			wantStatus:  http.StatusBadRequest,
			wantCode:    api.ErrorCodeInvalidRequest,
			wantFields:  []fieldError{{"/diagnosticsOptIn", "type"}},
		},
		{
			name:        "settings pass",
			method:      http.MethodPatch,
			target:      "/v1/me",
			contentType: "application/json",
			body:        `{"diagnosticsOptIn":true}`,
			wantStatus:  http.StatusNoContent,
		},
		{
			name:       "valid query parameters pass",
			method:     http.MethodGet,
			target:     "/v1/auth/oidc/start?sessionMode=token&codeChallenge=" + strings.Repeat("a", 43),
			wantStatus: http.StatusNoContent,
		},
	}

	handler := validator(t)
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			var body io.Reader
			if tt.body != "" {
				body = strings.NewReader(tt.body)
			}
			r := newRequest(t, tt.method, tt.target, body)
			if tt.contentType != "" {
				r.Header.Set("Content-Type", tt.contentType)
			}
			res := serve(handler, r)

			if res.Code != tt.wantStatus {
				t.Fatalf("status = %d, want %d", res.Code, tt.wantStatus)
			}
			if tt.wantCode == "" {
				return
			}

			if raw := res.Body.String(); strings.Contains(raw, secretValue) {
				t.Errorf("the response echoes the rejected value: %s", raw)
			}
			problem := decodeProblem(t, res)
			if problem.Code != tt.wantCode {
				t.Errorf("code = %q, want %q", problem.Code, tt.wantCode)
			}

			var got []fieldError
			if problem.Errors != nil {
				for _, fieldErr := range *problem.Errors {
					got = append(got, fieldError{fieldErr.Field, fieldErr.Code})
				}
			}
			for _, want := range tt.wantFields {
				if !slices.Contains(got, want) {
					t.Errorf("missing field error %+v in %+v", want, got)
				}
			}
		})
	}
}

// The envelope is the one body the validator does not read as JSON. Whatever it holds,
// the answer is "passed on" or a client error, never a failure of the validator.
func FuzzValidateEnvelopes(f *testing.F) {
	for _, seed := range []string{
		"{\"event_id\":\"9ec79c33ec9942ab8353589fcb2e04dc\"}\n{\"type\":\"event\"}\n{}\n",
		"{}",
		"\xff\xfe\x00",
		"not an envelope",
	} {
		f.Add(seed)
	}
	handler := validator(f)
	f.Fuzz(func(t *testing.T, body string) {
		r := newRequest(t, http.MethodPost, "/v1/diagnostics/errors", strings.NewReader(body))
		r.Header.Set("Content-Type", httpserver.EnvelopeMediaType)
		if res := serve(handler, r); res.Code != http.StatusNoContent && res.Code != http.StatusBadRequest {
			t.Fatalf("status = %d for %q: %s", res.Code, body, res.Body.String())
		}
	})
}

// A body over the limit of its route is refused as too large by the validator, which is
// the first to read it, for JSON and for an envelope alike.
func TestValidateRequestsReportsABodyOverTheLimit(t *testing.T) {
	t.Parallel()

	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	problems := httpserver.NewProblems(discardLogger())
	passed := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) })
	const limit = 1 << 10
	handler := httpserver.Chain(passed,
		httpserver.BodyLimit(1<<20, map[string]int64{
			"POST /v1/diagnostics/traces": limit,
			"POST /v1/diagnostics/errors": limit,
		}),
		httpserver.ValidateRequests(spec, problems),
	)
	mux := http.NewServeMux()
	for _, pattern := range []string{"POST /v1/diagnostics/traces", "POST /v1/diagnostics/errors", "POST /v1/auth/login"} {
		mux.Handle(pattern, handler)
	}

	padding := strings.Repeat(" ", limit)
	for _, tt := range []struct {
		name, target, contentType, body string
		wantStatus                      int
	}{
		{name: "traces under the limit", target: "/v1/diagnostics/traces", contentType: "application/json", body: traceExport, wantStatus: http.StatusNoContent},
		{name: "traces over the limit", target: "/v1/diagnostics/traces", contentType: "application/json", body: traceExport + padding, wantStatus: http.StatusRequestEntityTooLarge},
		{name: "an envelope under the limit", target: "/v1/diagnostics/errors", contentType: httpserver.EnvelopeMediaType, body: "{}\n", wantStatus: http.StatusNoContent},
		{name: "an envelope at the limit", target: "/v1/diagnostics/errors", contentType: httpserver.EnvelopeMediaType, body: "{}\n" + padding[:limit-3], wantStatus: http.StatusNoContent},
		{name: "an envelope over the limit", target: "/v1/diagnostics/errors", contentType: httpserver.EnvelopeMediaType, body: "{}\n" + padding, wantStatus: http.StatusRequestEntityTooLarge},
		{
			name:        "another route keeps the general limit",
			target:      "/v1/auth/login",
			contentType: "application/json",
			body:        `{"username":"alice","password":"x","sessionMode":"token"}` + padding,
			wantStatus:  http.StatusNoContent,
		},
	} {
		r := newRequest(t, http.MethodPost, tt.target, strings.NewReader(tt.body))
		r.Header.Set("Content-Type", tt.contentType)
		res := serve(mux, r)
		if res.Code != tt.wantStatus {
			t.Errorf("%s: status = %d, want %d", tt.name, res.Code, tt.wantStatus)
		}
		if tt.wantStatus == http.StatusRequestEntityTooLarge {
			if problem := decodeProblem(t, res); problem.Code != api.ErrorCodePayloadTooLarge {
				t.Errorf("%s: code = %q, want payload_too_large", tt.name, problem.Code)
			}
		}
	}
}

// The contract bounds an envelope in characters. When its route is read up to four
// bytes per character, a body that is cut off at that limit has too many characters for
// certain, and that is what the answer says. The second case is the body the API
// fuzzer found: one character over, in four-byte characters.
func TestAnEnvelopeOverItsReadLimitHasTooManyCharacters(t *testing.T) {
	t.Parallel()

	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	const maxLength = 262144 // of the envelope, in api/openapi.yaml
	passed := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) })
	serveWith := func(readLimit int64) http.Handler {
		mux := http.NewServeMux()
		mux.Handle("POST /v1/diagnostics/errors", httpserver.Chain(passed,
			httpserver.BodyLimit(1<<10, map[string]int64{"POST /v1/diagnostics/errors": readLimit}),
			httpserver.ValidateRequests(spec, httpserver.NewProblems(discardLogger())),
		))
		return mux
	}
	fourBytesEach, shortOfIt := serveWith(4*maxLength), serveWith(4*maxLength-1)

	for _, tt := range []struct {
		name       string
		handler    http.Handler
		body       string
		wantStatus int
		wantCode   api.ErrorCode
	}{
		{name: "as many characters as allowed, four bytes each", handler: fourBytesEach, body: strings.Repeat(fourBytes, maxLength), wantStatus: http.StatusNoContent},
		{name: "one character over, four bytes each", handler: fourBytesEach, body: strings.Repeat(fourBytes, maxLength+1), wantStatus: http.StatusBadRequest, wantCode: api.ErrorCodeInvalidRequest},
		{name: "one character over, one byte each", handler: fourBytesEach, body: strings.Repeat("a", maxLength+1), wantStatus: http.StatusBadRequest, wantCode: api.ErrorCodeInvalidRequest},
		{name: "far over the read limit", handler: fourBytesEach, body: strings.Repeat("a", 5*maxLength), wantStatus: http.StatusBadRequest, wantCode: api.ErrorCodeInvalidRequest},
		{name: "bytes that are no text, over the read limit", handler: fourBytesEach, body: strings.Repeat("\xff", 4*maxLength+1), wantStatus: http.StatusBadRequest, wantCode: api.ErrorCodeInvalidRequest},
		// A read limit under four bytes per character proves nothing about the count.
		{name: "over a read limit that is too low to count", handler: shortOfIt, body: strings.Repeat(fourBytes, maxLength), wantStatus: http.StatusRequestEntityTooLarge, wantCode: api.ErrorCodePayloadTooLarge},
	} {
		r := newRequest(t, http.MethodPost, "/v1/diagnostics/errors", strings.NewReader(tt.body))
		r.Header.Set("Content-Type", httpserver.EnvelopeMediaType)
		res := serve(tt.handler, r)
		if res.Code != tt.wantStatus {
			t.Errorf("%s: status = %d, want %d", tt.name, res.Code, tt.wantStatus)
			continue
		}
		if tt.wantCode == "" {
			continue
		}
		problem := decodeProblem(t, res)
		if problem.Code != tt.wantCode {
			t.Errorf("%s: code = %q, want %q", tt.name, problem.Code, tt.wantCode)
		}
		missingMaxLength := problem.Errors == nil || !slices.Contains(*problem.Errors, api.FieldError{Field: "body", Code: "max_length"})
		if tt.wantCode == api.ErrorCodeInvalidRequest && missingMaxLength {
			t.Errorf("%s: errors = %v, want body max_length", tt.name, problem.Errors)
		}
	}
}

// The limit after validation measures only a body the contract allows: one that breaks
// the contract is invalid, whatever its size.
func TestValidatedBodyLimit(t *testing.T) {
	t.Parallel()

	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	problems := httpserver.NewProblems(discardLogger())
	passed := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) })
	const limit = 1 << 10
	handler := httpserver.Chain(passed,
		httpserver.BodyLimit(1<<20, nil),
		httpserver.ValidateRequests(spec, problems),
		httpserver.ValidatedBodyLimit(map[string]int64{
			"POST /v1/diagnostics/traces": limit,
			"POST /v1/diagnostics/errors": limit,
		}, problems),
	)
	mux := http.NewServeMux()
	for _, pattern := range []string{"POST /v1/diagnostics/traces", "POST /v1/diagnostics/errors", "POST /v1/auth/login"} {
		mux.Handle(pattern, handler)
	}

	padding := strings.Repeat(" ", limit)
	unknownMember := strings.Replace(traceExport, `"kind":3`, `"kind":3,"events":[]`, 1)
	for _, tt := range []struct {
		name, target, contentType, body string
		// unknownLength sends the body without a Content-Length, as a chunked upload does.
		unknownLength bool
		wantStatus    int
	}{
		{name: "traces under the limit", target: "/v1/diagnostics/traces", contentType: "application/json", body: traceExport, wantStatus: http.StatusNoContent},
		{name: "traces at the limit", target: "/v1/diagnostics/traces", contentType: "application/json", body: traceExport + padding[:limit-len(traceExport)], wantStatus: http.StatusNoContent},
		{name: "traces over the limit", target: "/v1/diagnostics/traces", contentType: "application/json", body: traceExport + padding, wantStatus: http.StatusRequestEntityTooLarge},
		{name: "traces over the limit, of unknown length", target: "/v1/diagnostics/traces", contentType: "application/json", body: traceExport + padding, unknownLength: true, wantStatus: http.StatusRequestEntityTooLarge},
		{name: "traces under the limit, of unknown length", target: "/v1/diagnostics/traces", contentType: "application/json", body: traceExport, unknownLength: true, wantStatus: http.StatusNoContent},
		{name: "traces that break the contract, over the limit", target: "/v1/diagnostics/traces", contentType: "application/json", body: unknownMember + padding, wantStatus: http.StatusBadRequest},
		{name: "traces that are no JSON, over the limit", target: "/v1/diagnostics/traces", contentType: "application/json", body: padding + traceExport[:20], wantStatus: http.StatusBadRequest},
		{name: "an envelope under the limit", target: "/v1/diagnostics/errors", contentType: httpserver.EnvelopeMediaType, body: "{}\n", wantStatus: http.StatusNoContent},
		{name: "an envelope over the limit", target: "/v1/diagnostics/errors", contentType: httpserver.EnvelopeMediaType, body: "{}\n" + padding, wantStatus: http.StatusRequestEntityTooLarge},
		{name: "an envelope of the wrong type, over the limit", target: "/v1/diagnostics/errors", contentType: "application/json", body: "{}" + padding, wantStatus: http.StatusUnsupportedMediaType},
		{name: "a route without a limit", target: "/v1/auth/login", contentType: "application/json", body: `{"username":"alice","password":"x","sessionMode":"token"}` + padding, wantStatus: http.StatusNoContent},
	} {
		var body io.Reader = strings.NewReader(tt.body)
		if tt.unknownLength {
			body = io.MultiReader(body)
		}
		r := newRequest(t, http.MethodPost, tt.target, body)
		r.Header.Set("Content-Type", tt.contentType)
		if tt.unknownLength && r.ContentLength != -1 {
			t.Errorf("%s: the request has Content-Length %d, want it unknown", tt.name, r.ContentLength)
			continue
		}
		res := serve(mux, r)
		if res.Code != tt.wantStatus {
			t.Errorf("%s: status = %d, want %d", tt.name, res.Code, tt.wantStatus)
		}
		if tt.wantStatus == http.StatusRequestEntityTooLarge {
			if problem := decodeProblem(t, res); problem.Code != api.ErrorCodePayloadTooLarge {
				t.Errorf("%s: code = %q, want payload_too_large", tt.name, problem.Code)
			}
		}
	}
}
