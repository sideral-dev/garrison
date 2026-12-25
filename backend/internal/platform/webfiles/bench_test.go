package webfiles

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

// Benchmarks of answering with a file of the web build: what every load of the app pays
// for, some thirty times. `make bench` runs them; `make bench-compare` compares a change
// with its base.

// discardResponse is a response writer that keeps nothing but counts, so a benchmark
// measures the handler and not httptest.ResponseRecorder.
type discardResponse struct {
	header http.Header
	status int
	bytes  int
}

func (d *discardResponse) Header() http.Header { return d.header }

func (d *discardResponse) WriteHeader(status int) { d.status = status }

func (d *discardResponse) Write(data []byte) (int, error) {
	if d.status == 0 {
		d.status = http.StatusOK
	}
	d.bytes += len(data)
	return len(data), nil
}

// reset makes the writer ready for the next request.
func (d *discardResponse) reset() *discardResponse {
	clear(d.header)
	d.status, d.bytes = 0, 0
	return d
}

func BenchmarkServeFile(b *testing.B) {
	handler, _ := open(b, webFolder(b), true)
	etag := get(b, handler, http.MethodGet, "/main.dart.2ba07ee4.wasm").Header().Get("ETag")

	for _, tt := range []struct {
		name       string
		path       string
		header     map[string]string
		wantStatus int
		wantBytes  int
	}{
		{name: "a file", path: "/flutter.js", wantStatus: http.StatusOK, wantBytes: len(built["flutter.js"])},
		{
			name: "a compressed copy", path: "/main.dart.2ba07ee4.wasm", header: map[string]string{"Accept-Encoding": "gzip, deflate, br, zstd"},
			wantStatus: http.StatusOK, wantBytes: len(gzipped(b, built["main.dart.2ba07ee4.wasm"])),
		},
		{name: "a route of the app", path: "/boards/42/cards/7", wantStatus: http.StatusOK, wantBytes: len(indexHTML)},
		{name: "not modified", path: "/main.dart.2ba07ee4.wasm", header: map[string]string{"If-None-Match": etag}, wantStatus: http.StatusNotModified},
		{name: "missing", path: "/missing.js", wantStatus: http.StatusNotFound, wantBytes: len("Not Found\n")},
	} {
		b.Run(tt.name, func(b *testing.B) {
			request := httptest.NewRequestWithContext(b.Context(), http.MethodGet, tt.path, http.NoBody)
			for name, value := range tt.header {
				request.Header.Set(name, value)
			}
			response := &discardResponse{header: http.Header{}}
			for b.Loop() {
				handler.ServeHTTP(response.reset(), request)
			}
			if response.status != tt.wantStatus || response.bytes != tt.wantBytes {
				b.Fatalf("status %d with %d bytes, want %d with %d", response.status, response.bytes, tt.wantStatus, tt.wantBytes)
			}
		})
	}
}

// What a request for a file costs before the file handler sees it: telling it from a
// request to the API.
func BenchmarkSplit(b *testing.B) {
	reached := 0
	count := http.HandlerFunc(func(http.ResponseWriter, *http.Request) { reached++ })
	handler := Split(count, http.NotFoundHandler())
	request := httptest.NewRequestWithContext(b.Context(), http.MethodGet, "/assets/fonts/MaterialIcons-Regular.otf", http.NoBody)
	response := &discardResponse{header: http.Header{}}

	for b.Loop() {
		handler.ServeHTTP(response.reset(), request)
	}
	if reached != b.N {
		b.Fatalf("the file handler ran %d times in %d requests", reached, b.N)
	}
}
