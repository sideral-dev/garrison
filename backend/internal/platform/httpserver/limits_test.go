package httpserver_test

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/getkin/kin-openapi/openapi3"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
)

// fourBytes is a character that takes four bytes in UTF-8, and so twelve in a request
// line, where each byte is percent-encoded. The API fuzzer pads its strings with such.
const fourBytes = "\U000907ab"

// serveValidated runs a real server, as the service does, whose handler is the request
// validator in front of a handler that answers 204. It returns the server's base URL.
func serveValidated(t *testing.T) string {
	t.Helper()
	ctx, stop := context.WithCancel(t.Context())
	ready := make(chan net.Addr, 1)
	runDone := make(chan struct{})
	var runErr error
	var wg sync.WaitGroup
	wg.Go(func() {
		defer close(runDone)
		runErr = httpserver.Run(ctx, httpserver.Options{
			Addr:            "127.0.0.1:0",
			Handler:         validator(t),
			Logger:          discardLogger(),
			RequestTimeout:  5 * time.Second,
			ShutdownTimeout: 5 * time.Second,
			Ready:           func(addr net.Addr) { ready <- addr },
		})
	})
	t.Cleanup(func() {
		stop()
		wg.Wait()
		if runErr != nil {
			t.Errorf("Run: %v", runErr)
		}
	})
	select {
	case addr := <-ready:
		return "http://" + addr.String()
	case <-runDone:
		t.Fatalf("Run: %v", runErr)
		return ""
	}
}

// net/http answers a request whose line and headers are over its limit by itself, with
// a plain-text 431 the contract does not know. Every request the contract allows, and
// every one that breaks it by a parameter that is too long, must stay under that limit
// and get the validator's answer. The first case is the request the API fuzzer found.
func TestALongRequestLineIsAnsweredByTheValidator(t *testing.T) {
	t.Parallel()
	base := serveValidated(t)
	client := &http.Client{Timeout: 30 * time.Second, Transport: &http.Transport{DisableKeepAlives: true}}

	tests := []struct {
		name       string
		query      url.Values
		wantStatus int
		wantFields []string
	}{
		{
			name: "every parameter one character over, in four-byte characters",
			query: url.Values{
				"state":             {"W"},
				"error":             {strings.Repeat(fourBytes, 257)},
				"code":              {strings.Repeat(fourBytes, 4097)},
				"error_description": {strings.Repeat(fourBytes, 2049)},
			},
			wantStatus: http.StatusBadRequest,
			wantFields: []string{"error", "code", "error_description"},
		},
		{
			name: "every parameter as long as the contract allows, in four-byte characters",
			query: url.Values{
				"state":             {strings.Repeat(fourBytes, 128)},
				"error":             {strings.Repeat(fourBytes, 256)},
				"code":              {strings.Repeat(fourBytes, 4096)},
				"error_description": {strings.Repeat(fourBytes, 2048)},
			},
			wantStatus: http.StatusNoContent,
		},
		{
			name:       "one parameter ten times over",
			query:      url.Values{"state": {"W"}, "error_description": {strings.Repeat(fourBytes, 20480)}},
			wantStatus: http.StatusBadRequest,
			wantFields: []string{"error_description"},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			target := base + "/v1/auth/oidc/callback?" + tt.query.Encode()
			if len(target) < 64<<10 {
				t.Fatalf("the request line has %d bytes: too short to tell a limit of the server from the validator", len(target))
			}
			request, err := http.NewRequestWithContext(t.Context(), http.MethodGet, target, http.NoBody)
			if err != nil {
				t.Fatalf("build request: %v", err)
			}
			response, err := client.Do(request)
			if err != nil {
				t.Fatalf("a request line of %d bytes: %v", len(target), err)
			}
			body, err := io.ReadAll(response.Body)
			if err := errors.Join(err, response.Body.Close()); err != nil {
				t.Fatalf("read: %v", err)
			}
			if response.StatusCode != tt.wantStatus {
				t.Fatalf("a request line of %d bytes = %d %q (%s), want %d from the validator",
					len(target), response.StatusCode, body, response.Header.Get("Content-Type"), tt.wantStatus)
			}
			if tt.wantStatus == http.StatusNoContent {
				return
			}
			if got := response.Header.Get("Content-Type"); got != "application/problem+json" {
				t.Errorf("Content-Type = %q, want application/problem+json", got)
			}
			for _, field := range tt.wantFields {
				if want := `{"code":"max_length","field":"` + field + `"}`; !strings.Contains(string(body), want) {
					t.Errorf("the answer does not name %s as too long: %s", field, body)
				}
			}
		})
	}
}

// longestValue returns how many characters the longest value of a parameter has that
// its schema allows.
func longestValue(schema *openapi3.Schema) (characters int, bounded bool) {
	switch {
	case len(schema.Enum) > 0:
		for _, value := range schema.Enum {
			characters = max(characters, len(fmt.Sprint(value)))
		}
		return characters, true
	case schema.Type.Is(openapi3.TypeString) && schema.MaxLength != nil:
		return int(min(*schema.MaxLength, 1<<40)), true
	case schema.Type.Is(openapi3.TypeBoolean):
		return len("false"), true
	case schema.Type.Is(openapi3.TypeInteger):
		// As long as its bounds are written out, or as the longest 64-bit integer.
		characters = len("-9223372036854775808")
		if schema.Min != nil && schema.Max != nil {
			characters = max(len(strconv.FormatFloat(*schema.Min, 'f', 0, 64)), len(strconv.FormatFloat(*schema.Max, 'f', 0, 64)))
		}
		return characters, true
	}
	return 0, false
}

func TestLongestValue(t *testing.T) {
	t.Parallel()

	types := func(name string) *openapi3.Types { return &openapi3.Types{name} }
	for name, tt := range map[string]struct {
		schema      *openapi3.Schema
		want        int
		wantBounded bool
	}{
		"a string with a limit":       {schema: &openapi3.Schema{Type: types("string"), MaxLength: new(uint64(2048))}, want: 2048, wantBounded: true},
		"a string without a limit":    {schema: &openapi3.Schema{Type: types("string")}},
		"an enum":                     {schema: &openapi3.Schema{Type: types("string"), Enum: []any{"cookie", "token"}}, want: 6, wantBounded: true},
		"a boolean":                   {schema: &openapi3.Schema{Type: types("boolean")}, want: 5, wantBounded: true},
		"a port":                      {schema: &openapi3.Schema{Type: types("integer"), Min: new(1024.0), Max: new(65535.0)}, want: 5, wantBounded: true},
		"an integer below zero":       {schema: &openapi3.Schema{Type: types("integer"), Min: new(-1000.0), Max: new(10.0)}, want: 5, wantBounded: true},
		"an integer with one bound":   {schema: &openapi3.Schema{Type: types("integer"), Min: new(0.0)}, want: 20, wantBounded: true},
		"an integer without bounds":   {schema: &openapi3.Schema{Type: types("integer")}, want: 20, wantBounded: true},
		"a number, which has no test": {schema: &openapi3.Schema{Type: types("number")}},
		"an array, which has no test": {schema: &openapi3.Schema{Type: types("array")}},
	} {
		if got, bounded := longestValue(tt.schema); got != tt.want || bounded != tt.wantBounded {
			t.Errorf("%s: longestValue = %d, %t; want %d, %t", name, got, bounded, tt.want, tt.wantBounded)
		}
	}

	// The integer parameter of the contract is read from the spec as such.
	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	start := spec.Paths.Find("/v1/auth/oidc/start")
	if start == nil || start.Get == nil {
		t.Fatal("the spec has no GET /v1/auth/oidc/start")
	}
	port := start.Get.Parameters.GetByInAndName("query", "loopbackPort")
	if port == nil {
		t.Fatal("GET /v1/auth/oidc/start has no loopbackPort")
	}
	if got, bounded := longestValue(port.Schema.Value); got != len("65535") || !bounded {
		t.Errorf("loopbackPort: longestValue = %d, %t; want 5, true", got, bounded)
	}
}

// The limit on a request's line and headers must be far above what the contract lets
// them be, for every operation: otherwise net/http, not the API, answers a request the
// contract allows, or one that is only a little over it. This walks the spec, so an
// operation that gains a long parameter fails here, not one fuzzer run in four.
func TestEveryOperationFitsTheHeaderLimit(t *testing.T) {
	t.Parallel()

	const (
		// A character costs at most four bytes of UTF-8, each one percent-encoded.
		bytesPerCharacter = 12
		// Room for the headers of a request (Authorization, Cookie, User-Agent) and for
		// what a generator of invalid requests adds beyond one character per parameter.
		allowance = 32 << 10
		// How many times over the largest request of an operation must fit. The size is
		// already the worst case, so this is room to notice growth, not a safety factor.
		margin = 2
	)

	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	checked, largest := 0, 0
	for path, item := range spec.Paths.Map() {
		for method, operation := range item.Operations() {
			checked++
			size := len(method) + len(path) + len(" ? HTTP/1.1\r\n")
			for _, parameter := range slices.Concat(item.Parameters, operation.Parameters) {
				name := parameter.Value.Name
				if parameter.Value.Schema == nil || parameter.Value.Schema.Value == nil {
					t.Errorf("%s %s: parameter %s has no schema", method, path, name)
					continue
				}
				characters, bounded := longestValue(parameter.Value.Schema.Value)
				if !bounded {
					t.Errorf("%s %s: the test cannot tell how long parameter %s may be: give it a maxLength or an enum, or teach longestValue its type",
						method, path, name)
					continue
				}
				// One character over the limit is still a request the validator must answer.
				size += len(name) + len("=&") + bytesPerCharacter*(characters+1)
			}
			largest = max(largest, size)
			if need := margin * (size + allowance); need > httpserver.MaxHeaderBytes {
				t.Errorf("%s %s: its parameters can make a request line of %d bytes; with headers and a margin of %d that needs %d, over MaxHeaderBytes (%d). Lower a maxLength or raise the limit.",
					method, path, size, margin, need, httpserver.MaxHeaderBytes)
			}
		}
	}
	if checked < 10 || largest < 64<<10 {
		t.Fatalf("%d operations checked, the largest request line %d bytes: the spec walk is broken", checked, largest)
	}
}
