package app_test

import (
	"bytes"
	"compress/gzip"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/sideral-dev/garrison/backend/internal/app"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock/clocktest"
	"github.com/sideral-dev/garrison/backend/internal/platform/config"
	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

const webPage = "<!doctype html><title>garrison</title>"

// webBuild writes a small web build and returns its folder. It holds files named like
// paths of the API, which must never answer for them.
func webBuild(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	var packed bytes.Buffer
	writer := gzip.NewWriter(&packed)
	if _, err := writer.Write([]byte("\x00asm main")); err != nil {
		t.Fatalf("gzip: %v", err)
	}
	if err := writer.Close(); err != nil {
		t.Fatalf("gzip: %v", err)
	}
	for name, content := range map[string]string{
		"index.html":                 webPage,
		"flutter_bootstrap.js":       "bootstrap();",
		"main.dart.2ba07ee4.wasm":    "\x00asm main",
		"main.dart.2ba07ee4.wasm.gz": packed.String(),
		"v1/me":                      "a file where the API lives",
		"v1/auth/methods":            "a file where the API lives",
		"healthz":                    "a file named like a probe",
		"readyz":                     "a file named like a probe",
	} {
		path := filepath.Join(dir, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatalf("mkdir: %v", err)
		}
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatalf("write: %v", err)
		}
	}
	return dir
}

func TestTheAPIServesTheWebBuild(t *testing.T) {
	t.Parallel()
	h := start(t, map[string]string{"WEB_DIR": webBuild(t), "RATE_LIMIT_API": "4/1m"})

	// The page, a route of the app, a script and a hashed file.
	for path, want := range map[string]struct{ body, contentType, cache string }{
		"/":                        {body: webPage, contentType: "text/html; charset=utf-8", cache: "no-cache"},
		"/index.html":              {body: webPage, contentType: "text/html; charset=utf-8", cache: "no-cache"},
		"/boards/42":               {body: webPage, contentType: "text/html; charset=utf-8", cache: "no-cache"},
		"/flutter_bootstrap.js":    {body: "bootstrap();", contentType: "text/javascript; charset=utf-8", cache: "no-cache"},
		"/main.dart.2ba07ee4.wasm": {body: "\x00asm main", contentType: "application/wasm", cache: "public, max-age=31536000, immutable"},
	} {
		// Go's client asks for gzip and decompresses what it gets, as a browser does.
		r := h.call(http.MethodGet, path, nil)
		if r.status != http.StatusOK || string(r.body) != want.body {
			t.Errorf("GET %s = %d %q, want the file", path, r.status, r.body)
		}
		for name, value := range map[string]string{
			"Content-Type":                 want.contentType,
			"Cache-Control":                want.cache,
			"Content-Security-Policy":      "frame-ancestors 'none'",
			"Cross-Origin-Opener-Policy":   "same-origin",
			"Cross-Origin-Embedder-Policy": "require-corp",
			"Cross-Origin-Resource-Policy": "same-origin",
			"X-Content-Type-Options":       "nosniff",
			"Referrer-Policy":              "no-referrer",
			// A file is no API request: no trace, and no header that says so.
			"Trace-Id": "",
			// Plain http in this test.
			"Strict-Transport-Security": "",
			// The API's own headers would break the page.
			"X-Frame-Options": "",
		} {
			if got := r.header.Get(name); got != value {
				t.Errorf("GET %s: %s = %q, want %q", path, name, got, value)
			}
		}
	}
	missing := h.call(http.MethodGet, "/missing.js", nil)
	if missing.status != http.StatusNotFound || missing.header.Get("Content-Type") != "text/plain; charset=utf-8" || missing.header.Get("Trace-Id") != "" {
		t.Errorf("GET /missing.js = %d %q %q, want a plain 404", missing.status, missing.header.Get("Content-Type"), missing.body)
	}
	packed := h.call(http.MethodGet, "/main.dart.2ba07ee4.wasm", nil, header("Accept-Encoding", "gzip"))
	if packed.header.Get("Content-Encoding") != "gzip" || packed.header.Get("Vary") != "Accept-Encoding" || packed.header.Get("Content-Type") != "application/wasm" {
		t.Errorf("the compressed copy: %v", packed.header)
	}
	etag := packed.header.Get("ETag")
	if r := h.call(http.MethodGet, "/main.dart.2ba07ee4.wasm", nil, header("Accept-Encoding", "gzip"), header("If-None-Match", etag)); r.status != http.StatusNotModified || len(r.body) != 0 {
		t.Errorf("a conditional request = %d with %d bytes, want 304", r.status, len(r.body))
	}

	// None of this was logged, traced or counted against the rate limit of 4.
	for i := range 20 {
		if r := h.call(http.MethodGet, "/boards/"+string(rune('a'+i)), nil); r.status != http.StatusOK {
			t.Fatalf("file request %d = %d", i+1, r.status)
		}
	}
	for _, line := range h.requestLogs() {
		if line.Msg == "request" || line.Level == "ERROR" || line.Level == "WARN" {
			t.Errorf("a request for a file was logged: %+v", line)
		}
	}
	if strings.Contains(h.logs.String(), "boards") {
		t.Errorf("the log holds a path of the app: %s", h.logs.String())
	}

	// The API answers on its own paths, with its own headers, whatever the folder holds.
	for i := range 4 {
		methods := h.call(http.MethodGet, "/v1/auth/methods", nil)
		validAPI := methods.status == http.StatusOK &&
			strings.HasPrefix(methods.header.Get("Content-Type"), "application/json") &&
			methods.header.Get("Cache-Control") == "no-store" &&
			len(methods.header.Get("Trace-Id")) == 32 &&
			strings.Contains(methods.header.Get("Content-Security-Policy"), "default-src 'none'")
		if !validAPI {
			t.Fatalf("API request %d: GET /v1/auth/methods = %d %v %s", i+1, methods.status, methods.header, methods.body)
		}
	}
	// The API's limit still holds for the API, and only for it.
	h.expect(h.call(http.MethodGet, "/v1/auth/methods", nil), http.StatusTooManyRequests, api.ErrorCodeRateLimited)
	if r := h.call(http.MethodGet, "/", nil); r.status != http.StatusOK || string(r.body) != webPage {
		t.Errorf("the page while the API is rate limited = %d", r.status)
	}
	for path, want := range map[string]string{"/healthz": `{"status":"ok"}`, "/readyz": `"status":"ok"`} {
		if r := h.call(http.MethodGet, path, nil); r.status != http.StatusOK || !strings.Contains(string(r.body), want) {
			t.Errorf("GET %s = %d %s, want the probe", path, r.status, r.body)
		}
	}
	if got := len(slices.DeleteFunc(h.requestLogs(), func(line requestLog) bool { return line.Msg != "request" })); got != 5 {
		t.Errorf("the access log has %d lines, want one per API request (5)", got)
	}
}

func TestFilesNeverAnswerForTheAPI(t *testing.T) {
	t.Parallel()
	h := start(t, map[string]string{"WEB_DIR": webBuild(t)})

	h.expect(h.call(http.MethodGet, "/v1/me", nil), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)
	head, err := http.NewRequestWithContext(t.Context(), http.MethodHead, h.baseURL+"/v1/me", http.NoBody)
	if err != nil {
		t.Fatalf("build request: %v", err)
	}
	answered, err := h.http.Do(head)
	if err != nil {
		t.Fatalf("HEAD /v1/me: %v", err)
	}
	if err := answered.Body.Close(); err != nil {
		t.Fatalf("HEAD /v1/me: %v", err)
	}
	if answered.StatusCode != http.StatusUnauthorized || answered.Header.Get("Content-Type") != "application/problem+json" {
		t.Errorf("HEAD /v1/me = %d %q, want the API's 401", answered.StatusCode, answered.Header.Get("Content-Type"))
	}
	h.expect(h.call(http.MethodGet, "/v1/nope", nil), http.StatusNotFound, api.ErrorCodeNotFound)
	h.expect(h.call(http.MethodGet, "/v1/nope.js", nil), http.StatusNotFound, api.ErrorCodeNotFound)
	h.expect(h.call(http.MethodGet, "/v1", nil), http.StatusNotFound, api.ErrorCodeNotFound)
	h.expect(h.call(http.MethodDelete, "/v1/me", nil), http.StatusMethodNotAllowed, api.ErrorCodeMethodNotAllowed)
	// Only GET and HEAD read files. Anything else is a request to the API, which has no such route.
	for _, method := range []string{http.MethodPost, http.MethodPut, http.MethodPatch, http.MethodDelete} {
		for _, path := range []string{"/", "/index.html", "/boards/42", "/flutter_bootstrap.js"} {
			r := h.call(method, path, nil)
			if r.status != http.StatusNotFound || r.problem.Code != api.ErrorCodeNotFound || strings.Contains(string(r.body), "garrison</title>") {
				t.Errorf("%s %s = %d %q, want the API's 404", method, path, r.status, r.body)
			}
		}
	}

	session := h.login(adminUsername, adminPassword)
	me := h.call(http.MethodGet, "/v1/me", nil, bearer(*session.Token))
	if me.status != http.StatusOK || strings.Contains(string(me.body), "a file where the API lives") {
		t.Errorf("GET /v1/me = %d %s", me.status, me.body)
	}
	for _, path := range []string{"/v1/me", "/v1/auth/methods", "/healthz", "/readyz"} {
		if r := h.call(http.MethodGet, path, nil, bearer(*session.Token)); strings.Contains(string(r.body), "a file") {
			t.Errorf("GET %s was answered by a file: %s", path, r.body)
		}
	}
}

func TestWithoutAWebBuildThereIsOnlyTheAPI(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	for _, path := range []string{"/", "/index.html", "/boards/42"} {
		r := h.expect(h.call(http.MethodGet, path, nil), http.StatusNotFound, api.ErrorCodeNotFound)
		if len(r.header.Get("Trace-Id")) != 32 {
			t.Errorf("GET %s: no trace ID on the API's 404", path)
		}
	}
}

func TestTheWebBuildOverHTTPS(t *testing.T) {
	t.Parallel()
	h := start(t, map[string]string{"WEB_DIR": webBuild(t), "PUBLIC_BASE_URL": "https://garrison.example", "AUTH_OIDC_ENABLED": "false"})

	for _, path := range []string{"/", "/boards", "/main.dart.2ba07ee4.wasm", "/missing.js", "/v1/auth/methods"} {
		if got := h.call(http.MethodGet, path, nil).header.Get("Strict-Transport-Security"); got != "max-age=63072000; includeSubDomains" {
			t.Errorf("GET %s: Strict-Transport-Security = %q", path, got)
		}
	}
}

// The web app that the API serves signs in through OIDC and comes back to the API's own
// origin, which is in no CORS list because it needs none.
func TestOIDCReturnsToTheAPIsOwnOrigin(t *testing.T) {
	t.Parallel()
	h := start(t, map[string]string{"WEB_DIR": webBuild(t), "CORS_ALLOWED_ORIGINS": ""})
	returnTo := h.baseURL + "/boards?tab=mine"

	callback, landed := h.oidcSignIn(url.Values{"sessionMode": {"cookie"}, "returnTo": {returnTo}})
	if landed == nil || landed.String() != returnTo {
		t.Fatalf("the callback redirected to %v, want %s", landed, returnTo)
	}
	session := callback.cookie()
	if session == nil {
		t.Fatal("the callback must set the session cookie")
	}
	// Where the browser lands is the app, and the app's first request is the API's.
	if page := h.call(http.MethodGet, returnTo, nil, cookie(session)); page.status != http.StatusOK || string(page.body) != webPage {
		t.Errorf("GET %s = %d %q, want the page", returnTo, page.status, page.body)
	}
	h.expect(h.call(http.MethodGet, "/v1/me", nil, cookie(session)), http.StatusOK, "")
	// A state-changing request from the page's own origin passes the cross-origin check.
	h.expect(h.call(http.MethodPatch, "/v1/me", api.UpdateMeRequest{DiagnosticsOptIn: new(true)},
		cookie(session), header("Origin", h.baseURL), header("Sec-Fetch-Site", "same-origin")), http.StatusOK, "")

	// Other origins are still refused.
	for _, target := range []string{"https://evil.example/", h.baseURL + ".evil.example/", strings.Replace(h.baseURL, "http://", "https://", 1) + "/"} {
		r := h.call(http.MethodGet, "/v1/auth/oidc/start?"+url.Values{"sessionMode": {"cookie"}, "returnTo": {target}}.Encode(), nil)
		if r.status != http.StatusBadRequest || r.problem.Code != api.ErrorCodeInvalidRequest {
			t.Errorf("returnTo %s: got %d %q, want 400 invalid_request", target, r.status, r.problem.Code)
		}
	}
}

func TestStartUpFailsWithoutAWebBuild(t *testing.T) {
	t.Parallel()

	empty := t.TempDir()
	for name, dir := range map[string]string{
		"a folder without index.html": empty,
		"a folder that is not there":  filepath.Join(empty, "build", "web"),
	} {
		cfg, err := config.FromEnvironment(map[string]string{
			"PUBLIC_BASE_URL":       "http://localhost:8080",
			"DATABASE_URL":          "postgres://unused@127.0.0.1:5432/unused",
			"VALKEY_URL":            "redis://127.0.0.1:6379/0",
			"AUTH_PASSWORD_ENABLED": "true",
			"WEB_DIR":               dir,
		})
		if err != nil {
			t.Fatalf("configuration: %v", err)
		}
		application, err := app.New(t.Context(), app.Deps{
			Config:   cfg,
			Logger:   slog.New(slog.DiscardHandler),
			Clock:    clocktest.NewFake(testNow),
			Postgres: testenv.Postgres(t),
			Valkey:   testenv.Valkey(t),
		})
		if err == nil || application != nil {
			t.Errorf("%s: app.New succeeded", name)
			continue
		}
		for _, want := range []string{"WEB_DIR", dir} {
			if !strings.Contains(err.Error(), want) {
				t.Errorf("%s: the error %q does not say %q", name, err, want)
			}
		}
	}
}
