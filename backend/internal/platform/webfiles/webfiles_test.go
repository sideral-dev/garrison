package webfiles

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"encoding/json/jsontext"
	"encoding/json/v2"
	"errors"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"testing/iotest"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
)

// testTime is the modification time tests give files whose time matters.
var testTime = time.Date(2026, 3, 4, 5, 6, 7, 0, time.UTC)

const (
	indexHTML = "<!doctype html><title>garrison</title>"
	// outside is the content of a file next to the web folder. No answer may hold it.
	outside = "outside-the-web-folder"
)

// built are the files of the fixture, named as a `flutter build web --web-content-hash`
// names them. A value is the file's content.
var built = map[string]string{
	"index.html":                             indexHTML,
	"flutter_bootstrap.js":                   "bootstrap();",
	"flutter.js":                             "loader();",
	"flutter.js.map":                         `{"version":3}`,
	"main.dart.2ba07ee4.wasm":                "\x00asm wasm bytes",
	"main.dart.7d4fe116.mjs":                 "export const wasm = 1;",
	"main.dart.fa2de473.js":                  "main();",
	"main.dart.fa2de473.js.map":              `{"version":3,"file":"main.dart.js"}`,
	"assets/AssetManifest.bin.504b97a8.json": `"manifest"`,
	"assets/FontManifest.79c7db37.json":      `[]`,
	"assets/NOTICES.65a06263":                "notices",
	"assets/fonts/MaterialIcons-Regular.otf": "otf",
	"canvaskit/canvaskit.wasm":               "\x00asm canvaskit",
	"canvaskit/canvaskit.js":                 "canvaskit();",
	"canvaskit/chromium/canvaskit.js":        "chromium();",
	"fallback-fonts/notosans/NotoSans.woff2": "woff2",
	"manifest.json":                          `{"name":"garrison"}`,
	"version.json":                           `{"version":"0.1.0"}`,
	"favicon.png":                            "\x89PNG",
	"icons/Icon-192.png":                     "\x89PNG 192",
	"looks-like.html.bin":                    "<html><script>alert(1)</script></html>",
	// Names that belong to the API. Files never answer for them.
	"v1/me":   "a file where the API lives",
	"healthz": "a file named like a probe",
	"readyz":  "a file named like a probe",
}

// compressed are the files of the fixture that have a .gz copy next to them.
var compressed = []string{"index.html", "flutter_bootstrap.js", "main.dart.2ba07ee4.wasm", "main.dart.fa2de473.js"}

func gzipped(tb testing.TB, content string) []byte {
	tb.Helper()
	var buffer bytes.Buffer
	writer := gzip.NewWriter(&buffer)
	if _, err := writer.Write([]byte(content)); err != nil {
		tb.Fatalf("gzip: %v", err)
	}
	if err := writer.Close(); err != nil {
		tb.Fatalf("gzip: %v", err)
	}
	return buffer.Bytes()
}

func writeFile(tb testing.TB, name string, content []byte) {
	tb.Helper()
	if err := os.MkdirAll(filepath.Dir(name), 0o755); err != nil {
		tb.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(name, content, 0o644); err != nil {
		tb.Fatalf("write: %v", err)
	}
}

// webFolder writes the fixture and returns the folder of the web build. Next to it, not
// inside, lies secret.txt.
func webFolder(tb testing.TB) string {
	tb.Helper()
	parent := tb.TempDir()
	dir := filepath.Join(parent, "web")
	for name, content := range built {
		writeFile(tb, filepath.Join(dir, filepath.FromSlash(name)), []byte(content))
	}
	for _, name := range compressed {
		writeFile(tb, filepath.Join(dir, name+".gz"), gzipped(tb, built[name]))
	}
	writeFile(tb, filepath.Join(parent, "secret.txt"), []byte(outside))
	return dir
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
	Level string `json:"level"`
	Msg   string `json:"msg"`
	File  string `json:"file"`
	Error string `json:"error"`
}

func logLines(t *testing.T, logs *lockedBuffer) []logged {
	t.Helper()
	var lines []logged
	decoder := jsontext.NewDecoder(strings.NewReader(logs.String()))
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

func open(tb testing.TB, dir string, https bool) (*Handler, *lockedBuffer) {
	tb.Helper()
	logs := &lockedBuffer{}
	handler, err := Open(dir, Options{Logger: slog.New(slog.NewJSONHandler(logs, nil)), HTTPS: https})
	if err != nil {
		tb.Fatalf("Open: %v", err)
	}
	tb.Cleanup(func() {
		if err := handler.Close(); err != nil {
			tb.Errorf("Close: %v", err)
		}
	})
	return handler, logs
}

type option func(*http.Request)

func with(name, value string) option {
	return func(r *http.Request) { r.Header.Set(name, value) }
}

// get sends a request whose path reaches the handler exactly as written.
func get(tb testing.TB, handler http.Handler, method, target string, options ...option) *httptest.ResponseRecorder {
	tb.Helper()
	request := httptest.NewRequestWithContext(tb.Context(), method, "/", http.NoBody)
	path, query, _ := strings.Cut(target, "?")
	request.URL.Path, request.URL.RawQuery = path, query
	for _, option := range options {
		option(request)
	}
	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, request)
	return recorder
}

func TestOpenNeedsAWebBuild(t *testing.T) {
	t.Parallel()

	empty := t.TempDir()
	indexIsAFolder := t.TempDir()
	if err := os.Mkdir(filepath.Join(indexIsAFolder, "index.html"), 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	aFile := filepath.Join(t.TempDir(), "file")
	writeFile(t, aFile, []byte("x"))

	for name, tt := range map[string]struct{ dir, wantInErr string }{
		"a folder that is not there":   {dir: filepath.Join(empty, "missing"), wantInErr: "open WEB_DIR"},
		"a file":                       {dir: aFile, wantInErr: "open WEB_DIR"},
		"a folder without index.html":  {dir: empty, wantInErr: "has no index.html"},
		"index.html that is a folder":  {dir: indexIsAFolder, wantInErr: "has no index.html"},
		"a folder with only a sibling": {dir: filepath.Dir(aFile), wantInErr: "has no index.html"},
	} {
		handler, err := Open(tt.dir, Options{Logger: slog.New(slog.DiscardHandler)})
		if err == nil || handler != nil {
			t.Errorf("%s: Open succeeded", name)
			continue
		}
		for _, want := range []string{"WEB_DIR", tt.dir, tt.wantInErr} {
			if !strings.Contains(err.Error(), want) {
				t.Errorf("%s: the error %q does not say %q", name, err, want)
			}
		}
	}

	if handler, _ := open(t, webFolder(t), false); handler == nil {
		t.Error("Open of a web build returned no handler")
	}
}

func TestFilesAndTheAppsRoutes(t *testing.T) {
	t.Parallel()
	handler, logs := open(t, webFolder(t), false)

	tests := []struct {
		path       string
		wantStatus int
		wantBody   string
		wantType   string
	}{
		{path: "/", wantStatus: http.StatusOK, wantBody: indexHTML, wantType: "text/html; charset=utf-8"},
		{path: "/index.html", wantStatus: http.StatusOK, wantBody: indexHTML, wantType: "text/html; charset=utf-8"},
		{path: "/flutter_bootstrap.js", wantStatus: http.StatusOK, wantBody: built["flutter_bootstrap.js"], wantType: "text/javascript; charset=utf-8"},
		{path: "/main.dart.7d4fe116.mjs", wantStatus: http.StatusOK, wantBody: built["main.dart.7d4fe116.mjs"], wantType: "text/javascript; charset=utf-8"},
		{path: "/main.dart.2ba07ee4.wasm", wantStatus: http.StatusOK, wantBody: built["main.dart.2ba07ee4.wasm"], wantType: "application/wasm"},
		{path: "/canvaskit/canvaskit.wasm", wantStatus: http.StatusOK, wantBody: built["canvaskit/canvaskit.wasm"], wantType: "application/wasm"},
		{path: "/main.dart.fa2de473.js.map", wantStatus: http.StatusOK, wantBody: built["main.dart.fa2de473.js.map"], wantType: "application/json"},
		{path: "/assets/AssetManifest.bin.504b97a8.json", wantStatus: http.StatusOK, wantBody: `"manifest"`, wantType: "application/json"},
		{path: "/assets/NOTICES.65a06263", wantStatus: http.StatusOK, wantBody: "notices", wantType: "application/octet-stream"},
		{path: "/assets/fonts/MaterialIcons-Regular.otf", wantStatus: http.StatusOK, wantBody: "otf", wantType: "font/otf"},
		{path: "/fallback-fonts/notosans/NotoSans.woff2", wantStatus: http.StatusOK, wantBody: "woff2", wantType: "font/woff2"},
		{path: "/favicon.png", wantStatus: http.StatusOK, wantBody: built["favicon.png"], wantType: "image/png"},
		{path: "/icons/Icon-192.png", wantStatus: http.StatusOK, wantBody: built["icons/Icon-192.png"], wantType: "image/png"},
		{path: "/manifest.json", wantStatus: http.StatusOK, wantBody: built["manifest.json"], wantType: "application/json"},
		// The compressed copy is a file like any other when it is asked for by name.
		{path: "/index.html.gz", wantStatus: http.StatusOK, wantBody: string(gzipped(t, indexHTML)), wantType: "application/gzip"},
		// A file whose bytes look like a page is not sent as one.
		{path: "/looks-like.html.bin", wantStatus: http.StatusOK, wantBody: built["looks-like.html.bin"], wantType: "application/octet-stream"},
		// A query does not change which file is meant.
		{path: "/flutter.js?v=123", wantStatus: http.StatusOK, wantBody: built["flutter.js"], wantType: "text/javascript; charset=utf-8"},
		// Paths that are no file and have no extension are routes of the app.
		{path: "/boards", wantStatus: http.StatusOK, wantBody: indexHTML, wantType: "text/html; charset=utf-8"},
		{path: "/boards/42/cards/7", wantStatus: http.StatusOK, wantBody: indexHTML, wantType: "text/html; charset=utf-8"},
		{path: "/sign-in/", wantStatus: http.StatusOK, wantBody: indexHTML, wantType: "text/html; charset=utf-8"},
		{path: "/server?next=%2Fboards", wantStatus: http.StatusOK, wantBody: indexHTML, wantType: "text/html; charset=utf-8"},
		// So is a folder: its files are never listed.
		{path: "/assets", wantStatus: http.StatusOK, wantBody: indexHTML, wantType: "text/html; charset=utf-8"},
		{path: "/assets/", wantStatus: http.StatusOK, wantBody: indexHTML, wantType: "text/html; charset=utf-8"},
		{path: "/canvaskit/chromium", wantStatus: http.StatusOK, wantBody: indexHTML, wantType: "text/html; charset=utf-8"},
		// A file used as a folder.
		{path: "/flutter.js/x", wantStatus: http.StatusOK, wantBody: indexHTML, wantType: "text/html; charset=utf-8"},
		{path: "//flutter.js", wantStatus: http.StatusOK, wantBody: built["flutter.js"], wantType: "text/javascript; charset=utf-8"},
		{path: "/./flutter.js", wantStatus: http.StatusOK, wantBody: built["flutter.js"], wantType: "text/javascript; charset=utf-8"},
		// A path with an extension that names no file is missing, not a page.
		{path: "/main.dart.js", wantStatus: http.StatusNotFound, wantBody: "Not Found\n", wantType: "text/plain; charset=utf-8"},
		{path: "/missing.wasm", wantStatus: http.StatusNotFound, wantBody: "Not Found\n", wantType: "text/plain; charset=utf-8"},
		{path: "/assets/missing.png", wantStatus: http.StatusNotFound, wantBody: "Not Found\n", wantType: "text/plain; charset=utf-8"},
		{path: "/boards/42.json", wantStatus: http.StatusNotFound, wantBody: "Not Found\n", wantType: "text/plain; charset=utf-8"},
		{path: "/flutter.js/x.js", wantStatus: http.StatusNotFound, wantBody: "Not Found\n", wantType: "text/plain; charset=utf-8"},
		{path: "/.env", wantStatus: http.StatusNotFound, wantBody: "Not Found\n", wantType: "text/plain; charset=utf-8"},
		{path: "/" + strings.Repeat("a", 5000) + ".js", wantStatus: http.StatusNotFound, wantBody: "Not Found\n", wantType: "text/plain; charset=utf-8"},
	}

	for _, tt := range tests {
		res := get(t, handler, http.MethodGet, tt.path)
		if res.Code != tt.wantStatus || res.Body.String() != tt.wantBody {
			t.Errorf("GET %.60s = %d %q, want %d %q", tt.path, res.Code, res.Body.String(), tt.wantStatus, tt.wantBody)
		}
		if got := res.Header().Get("Content-Type"); got != tt.wantType {
			t.Errorf("GET %.60s: Content-Type = %q, want %q", tt.path, got, tt.wantType)
		}

		head := get(t, handler, http.MethodHead, tt.path)
		if head.Code != tt.wantStatus || head.Header().Get("Content-Type") != tt.wantType {
			t.Errorf("HEAD %.60s = %d %q, want %d %q", tt.path, head.Code, head.Header().Get("Content-Type"), tt.wantStatus, tt.wantType)
		}
		if tt.wantStatus == http.StatusOK && head.Body.Len() != 0 {
			t.Errorf("HEAD %.60s has a body", tt.path)
		}
	}
	// Serving files and missing ones writes no log line: these are not API requests.
	if logs.String() != "" {
		t.Errorf("unexpected log lines: %s", logs.String())
	}
}

func TestOnlyGetAndHead(t *testing.T) {
	t.Parallel()
	handler, _ := open(t, webFolder(t), false)

	for _, method := range []string{http.MethodPost, http.MethodPut, http.MethodPatch, http.MethodDelete, http.MethodOptions, http.MethodTrace, "PROPFIND"} {
		for _, path := range []string{"/", "/flutter.js", "/boards"} {
			res := get(t, handler, method, path)
			if res.Code != http.StatusMethodNotAllowed || res.Header().Get("Allow") != "GET, HEAD" {
				t.Errorf("%s %s = %d (Allow %q), want 405 and Allow: GET, HEAD", method, path, res.Code, res.Header().Get("Allow"))
			}
			if strings.Contains(res.Body.String(), "loader") || strings.Contains(res.Body.String(), "garrison") {
				t.Errorf("%s %s answered with a file: %q", method, path, res.Body.String())
			}
		}
	}
}

func TestNothingOutsideTheFolderIsRead(t *testing.T) {
	t.Parallel()
	dir := webFolder(t)
	secret := filepath.Join(filepath.Dir(dir), "secret.txt")

	// Links a careless or hostile build could contain.
	for link, destination := range map[string]string{
		"leak.txt":          "../secret.txt",
		"absolute.txt":      secret,
		"up":                "..",
		"assets/parent.txt": "../../secret.txt",
		"root":              "/",
		"chain.txt":         "leak.txt",
		"inside.js":         "flutter.js",
		"icons/inside.txt":  "../assets/NOTICES.65a06263",
	} {
		if err := os.Symlink(destination, filepath.Join(dir, filepath.FromSlash(link))); err != nil {
			t.Fatalf("symlink: %v", err)
		}
	}
	handler, logs := open(t, dir, false)

	// A link that stays inside the folder is a file of the build.
	if res := get(t, handler, http.MethodGet, "/inside.js"); res.Code != http.StatusOK || res.Body.String() != built["flutter.js"] {
		t.Errorf("a link inside the folder: %d %q", res.Code, res.Body.String())
	}
	if res := get(t, handler, http.MethodGet, "/icons/inside.txt"); res.Code != http.StatusOK || res.Body.String() != "notices" {
		t.Errorf("a link inside the folder that passes through ..: %d %q", res.Code, res.Body.String())
	}
	if logs.String() != "" {
		t.Errorf("unexpected log lines: %s", logs.String())
	}

	attacks := []string{
		// Dot segments, plain and as net/http decodes them from %2e and %2f.
		"/../secret.txt",
		"/../../secret.txt",
		"/assets/../../secret.txt",
		"/assets/../../../../../../../../etc/passwd",
		"/..",
		"/../",
		"/./../secret.txt",
		"/assets/..",
		"//../secret.txt",
		"/..//secret.txt",
		`/..\secret.txt`,
		`/assets\..\..\secret.txt`,
		"/\x00/../secret.txt",
		"/secret.txt\x00.js",
		"/flutter.js\x00",
		// Absolute paths.
		secret,
		"/" + secret,
		"//" + secret,
		"/etc/passwd",
		"//etc/passwd",
		"/etc/hosts.txt",
		// Links that point out of the folder.
		"/leak.txt",
		"/absolute.txt",
		"/chain.txt",
		"/assets/parent.txt",
		"/up/secret.txt",
		"/up",
		"/up/",
		"/up/web/index.html",
		"/root/etc/passwd",
		"/root/etc/hosts.txt",
		"/root" + secret,
	}
	for _, path := range attacks {
		for _, method := range []string{http.MethodGet, http.MethodHead} {
			res := get(t, handler, method, path, with("Accept-Encoding", "gzip"))
			body := res.Body.String()
			if strings.Contains(body, outside) || strings.Contains(body, "root:") || strings.Contains(body, "localhost") {
				t.Errorf("%s %q read a file outside the folder: %d %q", method, path, res.Code, body)
			}
			// Nothing but the app's page, or "not found", may come back.
			page := res.Code == http.StatusOK && (method == http.MethodHead || body == indexHTML || bytes.Equal(res.Body.Bytes(), gzipped(t, indexHTML)))
			if !page && res.Code != http.StatusNotFound {
				t.Errorf("%s %q = %d %q, want 404 or the app's page", method, path, res.Code, body)
			}
			if strings.Contains(path, "..") && res.Code != http.StatusNotFound {
				t.Errorf("%s %q = %d, want 404 for a path with a .. segment", method, path, res.Code)
			}
		}
	}

	// A link that points out is a fault of the folder, so it is logged, by its name in
	// the folder. No line quotes what lies outside.
	lines := logLines(t, logs)
	if len(lines) == 0 {
		t.Fatal("a link that points out of the folder must be logged")
	}
	for _, line := range lines {
		if line.Level != "ERROR" || line.Msg != "reading a web file failed" || line.Error == "" {
			t.Errorf("log line = %+v", line)
		}
		knownLink := strings.HasPrefix(line.File, "leak.txt") ||
			strings.HasPrefix(line.File, "absolute.txt") ||
			strings.HasPrefix(line.File, "chain.txt") ||
			strings.HasPrefix(line.File, "assets/parent.txt") ||
			line.File == "up" || line.File == ""
		if !knownLink {
			t.Errorf("log line names %q, which is no link of the folder", line.File)
		}
	}
	if strings.Contains(logs.String(), outside) || strings.Contains(logs.String(), "passwd") {
		t.Errorf("the log quotes what lies outside the folder or a request path: %s", logs.String())
	}
}

// The same attacks over a real connection: the path arrives as a client wrote it,
// percent-encoded or not, without a client library tidying it first.
func TestNothingOutsideTheFolderIsReadOverTheWire(t *testing.T) {
	t.Parallel()
	dir := webFolder(t)
	if err := os.Symlink("../secret.txt", filepath.Join(dir, "leak.txt")); err != nil {
		t.Fatalf("symlink: %v", err)
	}
	handler, _ := open(t, dir, false)
	never := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusTeapot) })
	server := httptest.NewServer(Split(handler, never))
	t.Cleanup(server.Close)

	for _, target := range []string{
		"/../secret.txt",
		"/%2e%2e/secret.txt",
		"/%2E%2E%2Fsecret.txt",
		"/..%2fsecret.txt",
		"/assets/..%2f..%2fsecret.txt",
		"/assets%2f..%2f..%2fsecret.txt",
		"/%2e%2e%2f%2e%2e%2fsecret.txt",
		"/..%5csecret.txt",
		"/%252e%252e/secret.txt",
		"/leak.txt",
		"/assets/../leak.txt",
		"/secret.txt%00.js",
		"//" + strings.TrimPrefix(filepath.Join(filepath.Dir(dir), "secret.txt"), "/"),
		"/v1/..%2fleak.txt",
	} {
		var dialer net.Dialer
		conn, err := dialer.DialContext(t.Context(), "tcp", server.Listener.Addr().String())
		if err != nil {
			t.Fatalf("dial: %v", err)
		}
		if err := conn.SetDeadline(clock.System{}.Now().Add(10 * time.Second)); err != nil {
			t.Fatalf("deadline: %v", err)
		}
		if _, err := io.WriteString(conn, "GET "+target+" HTTP/1.1\r\nHost: garrison.test\r\nConnection: close\r\n\r\n"); err != nil {
			t.Fatalf("write: %v", err)
		}
		response, err := http.ReadResponse(bufio.NewReader(conn), nil)
		if err != nil {
			t.Fatalf("GET %s: %v", target, err)
		}
		body, err := io.ReadAll(response.Body)
		if err := errors.Join(err, response.Body.Close(), conn.Close()); err != nil {
			t.Fatalf("GET %s: %v", target, err)
		}
		if strings.Contains(string(body), outside) {
			t.Errorf("GET %s read the file outside the folder: %d %q", target, response.StatusCode, body)
		}
		if response.StatusCode != http.StatusNotFound && response.StatusCode != http.StatusTeapot && response.StatusCode != http.StatusBadRequest {
			t.Errorf("GET %s = %d %q, want 404 (or the API's answer)", target, response.StatusCode, body)
		}
	}
}

func TestHeadersOfEveryAnswer(t *testing.T) {
	t.Parallel()

	want := map[string]string{
		"Content-Security-Policy":      "frame-ancestors 'none'",
		"Cross-Origin-Opener-Policy":   "same-origin",
		"Cross-Origin-Embedder-Policy": "require-corp",
		"Cross-Origin-Resource-Policy": "same-origin",
		"X-Content-Type-Options":       "nosniff",
		"Referrer-Policy":              "no-referrer",
	}
	const hsts = "max-age=63072000; includeSubDomains"

	for _, https := range []bool{false, true} {
		handler, _ := open(t, webFolder(t), https)
		etag := get(t, handler, http.MethodGet, "/flutter.js").Header().Get("ETag")

		for name, res := range map[string]*httptest.ResponseRecorder{
			"a file":                      get(t, handler, http.MethodGet, "/flutter.js"),
			"a file named by its content": get(t, handler, http.MethodGet, "/main.dart.2ba07ee4.wasm"),
			"a compressed file":           get(t, handler, http.MethodGet, "/index.html", with("Accept-Encoding", "gzip")),
			"the page":                    get(t, handler, http.MethodGet, "/"),
			"a route":                     get(t, handler, http.MethodGet, "/boards/42"),
			"HEAD":                        get(t, handler, http.MethodHead, "/flutter.js"),
			"not modified":                get(t, handler, http.MethodGet, "/flutter.js", with("If-None-Match", etag)),
			"a range":                     get(t, handler, http.MethodGet, "/flutter.js", with("Range", "bytes=0-2")),
			"missing":                     get(t, handler, http.MethodGet, "/missing.js"),
			"traversal":                   get(t, handler, http.MethodGet, "/../secret.txt"),
			"another method":              get(t, handler, http.MethodPost, "/"),
		} {
			for header, value := range want {
				if got := res.Header().Values(header); len(got) != 1 || got[0] != value {
					t.Errorf("https=%t, %s: %s = %q, want %q", https, name, header, got, value)
				}
			}
			if got := res.Header().Get("Strict-Transport-Security"); (https && got != hsts) || (!https && got != "") {
				t.Errorf("https=%t, %s: Strict-Transport-Security = %q", https, name, got)
			}
			// Not the API's headers: the page must be cacheable and able to load its scripts.
			if got := res.Header().Get("Cache-Control"); got == "" || got == "no-store" {
				t.Errorf("https=%t, %s: Cache-Control = %q", https, name, got)
			}
			if got := res.Header().Get("Content-Security-Policy"); strings.Contains(got, "default-src") {
				t.Errorf("https=%t, %s: the policy for resources belongs to index.html, got %q", https, name, got)
			}
		}
	}
}

func TestCacheControlFollowsTheFileName(t *testing.T) {
	t.Parallel()
	handler, _ := open(t, webFolder(t), false)

	const immutable = "public, max-age=31536000, immutable"
	for path, want := range map[string]string{
		// Named by their content: the name changes when the bytes do.
		"/main.dart.2ba07ee4.wasm":                immutable,
		"/main.dart.7d4fe116.mjs":                 immutable,
		"/main.dart.fa2de473.js":                  immutable,
		"/main.dart.fa2de473.js.map":              immutable,
		"/assets/AssetManifest.bin.504b97a8.json": immutable,
		"/assets/FontManifest.79c7db37.json":      immutable,
		"/assets/NOTICES.65a06263":                immutable,
		// The same name after every build: checked with the server on each use.
		"/":                                "no-cache",
		"/index.html":                      "no-cache",
		"/boards/42":                       "no-cache",
		"/flutter_bootstrap.js":            "no-cache",
		"/flutter.js":                      "no-cache",
		"/flutter.js.map":                  "no-cache",
		"/canvaskit/canvaskit.wasm":        "no-cache",
		"/canvaskit/canvaskit.js":          "no-cache",
		"/canvaskit/chromium/canvaskit.js": "no-cache",
		"/fallback-fonts/notosans/NotoSans.woff2": "no-cache",
		"/assets/fonts/MaterialIcons-Regular.otf": "no-cache",
		"/manifest.json":         "no-cache",
		"/version.json":          "no-cache",
		"/favicon.png":           "no-cache",
		"/icons/Icon-192.png":    "no-cache",
		"/index.html.gz":         "no-cache",
		"/missing.2ba07ee4.wasm": "no-cache",
		// A missing file is a 404 nobody may keep, however its name looks.
		"/boards/cafe.2ba07ee4": "no-cache",
	} {
		for _, encoding := range []string{"", "gzip"} {
			res := get(t, handler, http.MethodGet, path, with("Accept-Encoding", encoding))
			if got := res.Header().Values("Cache-Control"); len(got) != 1 || got[0] != want {
				t.Errorf("GET %s (Accept-Encoding %q): Cache-Control = %q, want %q", path, encoding, got, want)
			}
		}
	}
}

func TestHashedName(t *testing.T) {
	t.Parallel()

	for name, want := range map[string]bool{
		"main.dart.2ba07ee4.wasm":                      true,
		"main.dart.7d4fe116.mjs":                       true,
		"main.dart.fa2de473.js":                        true,
		"main.dart.fa2de473.js.map":                    true,
		"main.dart.fa2de473.mjs.map":                   true,
		"main.dart.fa2de473.wasm.map":                  true,
		"assets/AssetManifest.bin.504b97a8.json":       true,
		"assets/FontManifest.79c7db37.json":            true,
		"assets/NOTICES.65a06263":                      true,
		"assets/shaders/ink_sparkle.0a1b2c3d.frag":     true,
		"assets/assets/fonts/Roboto-Bold.00000000.ttf": true,

		"index.html":                             false,
		"flutter_bootstrap.js":                   false,
		"flutter.js":                             false,
		"flutter.js.map":                         false,
		"main.dart.js":                           false,
		"main.dart.wasm":                         false,
		"canvaskit/canvaskit.wasm":               false,
		"canvaskit/skwasm_heavy.js.symbols":      false,
		"canvaskit/chromium/canvaskit.js":        false,
		"fallback-fonts/notosans/NotoSans.woff2": false,
		"manifest.json":                          false,
		"version.json":                           false,
		"favicon.png":                            false,
		"icons/Icon-maskable-512.png":            false,
		"assets/NOTICES":                         false,
		"assets/AssetManifest.bin.json":          false,
		// Not eight lower-case hexadecimal digits.
		"main.dart.2ba07ee.wasm":   false,
		"main.dart.2ba07ee4a.wasm": false,
		"main.dart.2BA07EE4.wasm":  false,
		"main.dart.2ba07eeg.wasm":  false,
		// The hash is not where the build puts it.
		"2ba07ee4.wasm":              false,
		"2ba07ee4":                   false,
		".2ba07ee4":                  false,
		".2ba07ee4.js":               false,
		"2ba07ee4.main.dart.wasm":    false,
		"main.2ba07ee4.dart.wasm":    false,
		"main.dart.2ba07ee4.wasm.gz": false,
		"main.dart.2ba07ee4.js.txt":  false,
		// A folder named like a hash names nothing.
		"assets.2ba07ee4/logo.png": false,
		"2ba07ee4/2ba07ee4/a.png":  false,
		"":                         false,
	} {
		if got := hashedName(name); got != want {
			t.Errorf("hashedName(%q) = %t, want %t", name, got, want)
		}
	}
}

func TestCompressedCopies(t *testing.T) {
	t.Parallel()
	handler, _ := open(t, webFolder(t), false)

	tests := []struct {
		name           string
		path           string
		acceptEncoding []string
		// wantOf is the fixture file whose content is expected.
		wantOf   string
		wantGzip bool
		wantVary bool
		wantType string
	}{
		{name: "a client that accepts gzip", path: "/main.dart.2ba07ee4.wasm", acceptEncoding: []string{"gzip, deflate, br"}, wantOf: "main.dart.2ba07ee4.wasm", wantGzip: true, wantVary: true, wantType: "application/wasm"},
		{name: "a script", path: "/main.dart.fa2de473.js", acceptEncoding: []string{"gzip"}, wantOf: "main.dart.fa2de473.js", wantGzip: true, wantVary: true, wantType: "text/javascript; charset=utf-8"},
		{name: "the page", path: "/", acceptEncoding: []string{"gzip"}, wantOf: "index.html", wantGzip: true, wantVary: true, wantType: "text/html; charset=utf-8"},
		{name: "a route of the app", path: "/boards/42", acceptEncoding: []string{"br;q=1.0, gzip;q=0.8, *;q=0.1"}, wantOf: "index.html", wantGzip: true, wantVary: true, wantType: "text/html; charset=utf-8"},
		{name: "two header lines", path: "/flutter_bootstrap.js", acceptEncoding: []string{"deflate", "GZIP"}, wantOf: "flutter_bootstrap.js", wantGzip: true, wantVary: true, wantType: "text/javascript; charset=utf-8"},
		{name: "any coding", path: "/index.html", acceptEncoding: []string{"*"}, wantOf: "index.html", wantGzip: true, wantVary: true, wantType: "text/html; charset=utf-8"},
		// Caches must know the answer depends on the header, also when it is not compressed.
		{name: "a client that sends no header", path: "/main.dart.2ba07ee4.wasm", wantOf: "main.dart.2ba07ee4.wasm", wantVary: true, wantType: "application/wasm"},
		{name: "a client that accepts other codings", path: "/index.html", acceptEncoding: []string{"br, zstd"}, wantOf: "index.html", wantVary: true, wantType: "text/html; charset=utf-8"},
		{name: "a client that refuses gzip", path: "/index.html", acceptEncoding: []string{"gzip;q=0, br"}, wantOf: "index.html", wantVary: true, wantType: "text/html; charset=utf-8"},
		{name: "a client that refuses gzip but takes anything", path: "/index.html", acceptEncoding: []string{"gzip;q=0, *"}, wantOf: "index.html", wantVary: true, wantType: "text/html; charset=utf-8"},
		{name: "identity only", path: "/index.html", acceptEncoding: []string{"identity"}, wantOf: "index.html", wantVary: true, wantType: "text/html; charset=utf-8"},
		// A file without a compressed copy is sent as it is and varies on nothing.
		{name: "no compressed copy", path: "/flutter.js", acceptEncoding: []string{"gzip"}, wantOf: "flutter.js", wantType: "text/javascript; charset=utf-8"},
		{name: "no compressed copy of a hashed file", path: "/main.dart.7d4fe116.mjs", acceptEncoding: []string{"gzip"}, wantOf: "main.dart.7d4fe116.mjs", wantType: "text/javascript; charset=utf-8"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			options := make([]option, 0, len(tt.acceptEncoding))
			for _, value := range tt.acceptEncoding {
				options = append(options, func(r *http.Request) { r.Header.Add("Accept-Encoding", value) })
			}
			res := get(t, handler, http.MethodGet, tt.path, options...)
			if res.Code != http.StatusOK {
				t.Fatalf("status = %d", res.Code)
			}

			wantEncoding, wantBody := "", []byte(built[tt.wantOf])
			if tt.wantGzip {
				wantEncoding, wantBody = "gzip", gzipped(t, built[tt.wantOf])
			}
			if got := res.Header().Get("Content-Encoding"); got != wantEncoding {
				t.Errorf("Content-Encoding = %q, want %q", got, wantEncoding)
			}
			if !bytes.Equal(res.Body.Bytes(), wantBody) {
				t.Errorf("body = %q, want %q", res.Body.Bytes(), wantBody)
			}
			if tt.wantGzip {
				reader, err := gzip.NewReader(res.Body)
				if err != nil {
					t.Fatalf("the body is not gzip: %v", err)
				}
				plain, err := io.ReadAll(reader)
				if err != nil || string(plain) != built[tt.wantOf] {
					t.Errorf("the body decompresses to %q, %v; want the file", plain, err)
				}
			}
			var wantVary []string
			if tt.wantVary {
				wantVary = []string{"Accept-Encoding"}
			}
			if got := res.Header().Values("Vary"); !slices.Equal(got, wantVary) {
				t.Errorf("Vary = %q, want %q", got, wantVary)
			}
			// The type is the file's, never application/gzip.
			if got := res.Header().Get("Content-Type"); got != tt.wantType {
				t.Errorf("Content-Type = %q, want %q", got, tt.wantType)
			}

			head := get(t, handler, http.MethodHead, tt.path, options...)
			if head.Header().Get("Content-Encoding") != wantEncoding || head.Body.Len() != 0 || !slices.Equal(head.Header().Values("Vary"), wantVary) {
				t.Errorf("HEAD: Content-Encoding %q, Vary %q, %d bytes", head.Header().Get("Content-Encoding"), head.Header().Values("Vary"), head.Body.Len())
			}
		})
	}
}

func TestAcceptsGzip(t *testing.T) {
	t.Parallel()

	for header, want := range map[string]bool{
		"gzip":                    true,
		"GZip":                    true,
		"x-gzip":                  true,
		"gzip, deflate, br, zstd": true,
		"br,gzip":                 true,
		" br ,  gzip ; q=0.5 ":    true,
		"gzip;q=1":                true,
		"gzip;q=1.000":            true,
		"gzip;q=0.001":            true,
		"gzip; Q=0.3":             true,
		"gzip;level=9;q=0.2":      true,
		"*":                       true,
		"br, *;q=0.1":             true,
		"":                        false,
		"identity":                false,
		"br":                      false,
		"deflate, zstd":           false,
		"gzip;q=0":                false,
		"gzip;q=0.000":            false,
		"gzip; q=0, *":            false,
		"*, gzip;q=0":             false,
		"*;q=0":                   false,
		"gzip;q=":                 false,
		"gzip;q=high":             false,
		"gzip;q=-1":               false,
		"gzip;q=2":                false,
		"gzipped":                 false,
		"not-gzip":                false,
		",,;;,":                   false,
	} {
		if got := acceptsGzip([]string{header}); got != want {
			t.Errorf("acceptsGzip(%q) = %t, want %t", header, got, want)
		}
	}
	if acceptsGzip(nil) {
		t.Error("no header accepts gzip")
	}
	if !acceptsGzip([]string{"br", "deflate", "gzip"}) {
		t.Error("gzip on a later header line was not seen")
	}
}

func TestConditionalRequests(t *testing.T) {
	t.Parallel()
	handler, _ := open(t, webFolder(t), false)

	for _, path := range []string{"/main.dart.2ba07ee4.wasm", "/index.html", "/boards", "/flutter.js"} {
		for _, encoding := range []string{"", "gzip"} {
			first := get(t, handler, http.MethodGet, path, with("Accept-Encoding", encoding))
			etag, modified := first.Header().Get("ETag"), first.Header().Get("Last-Modified")
			if !strings.HasPrefix(etag, `"`) || !strings.HasSuffix(etag, `"`) || len(etag) < 4 || modified == "" {
				t.Errorf("GET %s: ETag %q, Last-Modified %q; want both", path, etag, modified)
				continue
			}

			for name, option := range map[string]option{
				"If-None-Match":            with("If-None-Match", etag),
				"If-None-Match, a list":    with("If-None-Match", `"other", `+etag),
				"If-None-Match, weak":      with("If-None-Match", "W/"+etag),
				"If-None-Match, any":       with("If-None-Match", "*"),
				"If-Modified-Since":        with("If-Modified-Since", modified),
				"If-Modified-Since, later": with("If-Modified-Since", time.Date(2100, 1, 1, 0, 0, 0, 0, time.UTC).Format(http.TimeFormat)),
			} {
				res := get(t, handler, http.MethodGet, path, with("Accept-Encoding", encoding), option)
				if res.Code != http.StatusNotModified || res.Body.Len() != 0 {
					t.Errorf("GET %s (%s, Accept-Encoding %q) = %d with %d bytes, want 304 and no body", path, name, encoding, res.Code, res.Body.Len())
				}
				if got := res.Header().Get("ETag"); got != etag {
					t.Errorf("GET %s (%s): the 304 carries ETag %q, want %q", path, name, got, etag)
				}
				if got := res.Header().Get("Cache-Control"); got != first.Header().Get("Cache-Control") {
					t.Errorf("GET %s (%s): the 304 carries Cache-Control %q, want %q", path, name, got, first.Header().Get("Cache-Control"))
				}
			}
			for name, option := range map[string]option{
				"If-None-Match, another tag": with("If-None-Match", `"0-0"`),
				"If-Modified-Since, earlier": with("If-Modified-Since", time.Unix(1, 0).UTC().Format(http.TimeFormat)),
			} {
				res := get(t, handler, http.MethodGet, path, with("Accept-Encoding", encoding), option)
				if res.Code != http.StatusOK || !bytes.Equal(res.Body.Bytes(), first.Body.Bytes()) {
					t.Errorf("GET %s (%s) = %d, want the file again", path, name, res.Code)
				}
			}
		}
	}

	// The compressed copy is another representation: a tag of one never matches the other.
	plain := get(t, handler, http.MethodGet, "/index.html")
	packed := get(t, handler, http.MethodGet, "/index.html", with("Accept-Encoding", "gzip"))
	if plain.Header().Get("ETag") == packed.Header().Get("ETag") {
		t.Errorf("the file and its compressed copy share the ETag %s", plain.Header().Get("ETag"))
	}
	if res := get(t, handler, http.MethodGet, "/index.html", with("Accept-Encoding", "gzip"), with("If-None-Match", plain.Header().Get("ETag"))); res.Code != http.StatusOK {
		t.Errorf("the plain file's tag matched its compressed copy: %d", res.Code)
	}

	// Also when the copy happens to have the size and the time of the file.
	twins := webFolder(t)
	writeFile(t, filepath.Join(twins, "twin.js"), []byte("0123456789"))
	writeFile(t, filepath.Join(twins, "twin.js.gz"), []byte("abcdefghij"))
	for _, name := range []string{"twin.js", "twin.js.gz"} {
		if err := os.Chtimes(filepath.Join(twins, name), testTime, testTime); err != nil {
			t.Fatalf("chtimes: %v", err)
		}
	}
	twinHandler, _ := open(t, twins, false)
	twin := get(t, twinHandler, http.MethodGet, "/twin.js")
	twinCopy := get(t, twinHandler, http.MethodGet, "/twin.js", with("Accept-Encoding", "gzip"))
	if twin.Body.String() != "0123456789" || twinCopy.Body.String() != "abcdefghij" || twin.Header().Get("ETag") == twinCopy.Header().Get("ETag") {
		t.Errorf("a file and a copy of the same size and time: %q with %s, %q with %s; the tags must differ",
			twin.Body.String(), twin.Header().Get("ETag"), twinCopy.Body.String(), twinCopy.Header().Get("ETag"))
	}

	// A changed file has another tag.
	dir := webFolder(t)
	changing, _ := open(t, dir, false)
	before := get(t, changing, http.MethodGet, "/flutter.js").Header().Get("ETag")
	writeFile(t, filepath.Join(dir, "flutter.js"), []byte("loader(); // a new build"))
	after := get(t, changing, http.MethodGet, "/flutter.js", with("If-None-Match", before))
	if after.Code != http.StatusOK || after.Header().Get("ETag") == before || !strings.Contains(after.Body.String(), "a new build") {
		t.Errorf("after the file changed: %d, ETag %q (before %q), body %q", after.Code, after.Header().Get("ETag"), before, after.Body.String())
	}

	// Ranges, as a browser asks for when it resumes a download.
	ranged := get(t, handler, http.MethodGet, "/flutter.js", with("Range", "bytes=0-5"))
	if ranged.Code != http.StatusPartialContent || ranged.Body.String() != "loader" || ranged.Header().Get("Content-Range") != "bytes 0-5/9" {
		t.Errorf("a range = %d %q (Content-Range %q)", ranged.Code, ranged.Body.String(), ranged.Header().Get("Content-Range"))
	}
}

func TestAFailedReadIsLogged(t *testing.T) {
	t.Parallel()
	if os.Geteuid() == 0 {
		t.Skip("root reads files whatever their mode")
	}
	dir := webFolder(t)
	for _, name := range []string{"flutter.js", "flutter_bootstrap.js.gz"} {
		if err := os.Chmod(filepath.Join(dir, name), 0); err != nil {
			t.Fatalf("chmod: %v", err)
		}
	}
	handler, logs := open(t, dir, false)

	res := get(t, handler, http.MethodGet, "/flutter.js?token=in-the-query")
	if res.Code != http.StatusInternalServerError || res.Body.String() != "Internal Server Error\n" {
		t.Errorf("a file that cannot be read = %d %q, want 500", res.Code, res.Body.String())
	}
	if got := res.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Errorf("the 500 lacks the headers of every answer: nosniff = %q", got)
	}
	// The compressed copy cannot be read: no answer is worth more than the log line.
	packed := get(t, handler, http.MethodGet, "/flutter_bootstrap.js", with("Accept-Encoding", "gzip"))
	if packed.Code != http.StatusInternalServerError {
		t.Errorf("a compressed copy that cannot be read = %d, want 500", packed.Code)
	}

	lines := logLines(t, logs)
	if len(lines) != 2 {
		t.Fatalf("log lines = %+v, want one per failed read", lines)
	}
	for i, file := range []string{"flutter.js", "flutter_bootstrap.js.gz"} {
		line := lines[i]
		if line.Level != "ERROR" || line.Msg != "reading a web file failed" || line.File != file || line.Error != "permission denied" {
			t.Errorf("log line = %+v, want the failed read of %s", line, file)
		}
	}
	if strings.Contains(logs.String(), "in-the-query") || strings.Contains(logs.String(), dir) {
		t.Errorf("the log quotes the request or the folder's place: %s", logs.String())
	}
}

func TestTrackedReaderRemembersTheFirstFailure(t *testing.T) {
	t.Parallel()

	broken := errors.New("the disk is gone")
	tracked := &trackedReader{ReadSeeker: failingSeeker{Reader: iotest.ErrReader(broken)}}
	if _, err := tracked.Read(make([]byte, 8)); !errors.Is(err, broken) || !errors.Is(tracked.err, broken) {
		t.Errorf("Read: %v, remembered %v", err, tracked.err)
	}
	if _, err := tracked.Seek(0, io.SeekStart); err == nil || !errors.Is(tracked.err, broken) {
		t.Errorf("Seek: %v, remembered %v; the first failure must stay", err, tracked.err)
	}

	seekOnly := &trackedReader{ReadSeeker: failingSeeker{Reader: strings.NewReader("")}}
	if _, err := seekOnly.Seek(0, io.SeekEnd); err == nil || seekOnly.err == nil {
		t.Errorf("Seek: %v, remembered %v", err, seekOnly.err)
	}

	// The end of a file is no failure.
	whole := &trackedReader{ReadSeeker: strings.NewReader("abc")}
	if content, err := io.ReadAll(whole); err != nil || string(content) != "abc" || whole.err != nil {
		t.Errorf("ReadAll = %q, %v, remembered %v", content, err, whole.err)
	}
}

type failingSeeker struct{ io.Reader }

func (failingSeeker) Seek(int64, int) (int64, error) { return 0, errors.New("cannot seek") }

func TestIsAPIPath(t *testing.T) {
	t.Parallel()

	for path, want := range map[string]bool{
		"/v1":                 true,
		"/v1/":                true,
		"/v1/me":              true,
		"/v1/auth/oidc/start": true,
		"/v1/unknown.js":      true,
		"/healthz":            true,
		"/readyz":             true,
		// However it is written, a path that is the API's after cleaning is the API's.
		"//v1/me":           true,
		"/./v1/me":          true,
		"/x/../v1/me":       true,
		"/v1/../v1/me":      true,
		"/healthz/":         true,
		"//readyz":          true,
		"/":                 false,
		"":                  false,
		"/index.html":       false,
		"/v1.js":            false,
		"/v10/me":           false,
		"/v2/me":            false,
		"/V1/me":            false,
		"/boards/v1/me":     false,
		"/healthz.html":     false,
		"/healthz/more":     false,
		"/readyzz":          false,
		"/v1/../index.html": false,
	} {
		if got := IsAPIPath(path); got != want {
			t.Errorf("IsAPIPath(%q) = %t, want %t", path, got, want)
		}
	}

	// Every path of the contract, so an operation added outside /v1 cannot be forgotten here.
	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	if spec.Paths.Len() < 10 {
		t.Fatalf("the spec has %d paths; the walk is broken", spec.Paths.Len())
	}
	for path := range spec.Paths.Map() {
		if !IsAPIPath(path) {
			t.Errorf("%s is an operation of the API, but files would answer on it", path)
		}
	}
}

func TestSplitNeverLetsFilesAnswerForTheAPI(t *testing.T) {
	t.Parallel()
	files, _ := open(t, webFolder(t), false)
	const fromAPI = "the API answered"
	apiHandler := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusAccepted)
		if _, err := io.WriteString(w, fromAPI); err != nil {
			t.Errorf("write: %v", err)
		}
	})
	handler := Split(files, apiHandler)

	tests := []struct {
		method, path string
		wantAPI      bool
	}{
		// The fixture holds files named v1/me, healthz and readyz.
		{method: http.MethodGet, path: "/v1/me", wantAPI: true},
		{method: http.MethodHead, path: "/v1/me", wantAPI: true},
		{method: http.MethodGet, path: "/v1", wantAPI: true},
		{method: http.MethodGet, path: "/v1/", wantAPI: true},
		{method: http.MethodGet, path: "/v1/missing.js", wantAPI: true},
		{method: http.MethodGet, path: "/healthz", wantAPI: true},
		{method: http.MethodGet, path: "/readyz", wantAPI: true},
		{method: http.MethodGet, path: "//v1/me", wantAPI: true},
		{method: http.MethodGet, path: "/x/../v1/me", wantAPI: true},
		{method: http.MethodGet, path: "/assets/../healthz", wantAPI: true},
		// Requests that are not for reading a file.
		{method: http.MethodPost, path: "/", wantAPI: true},
		{method: http.MethodPost, path: "/index.html", wantAPI: true},
		{method: http.MethodPut, path: "/flutter.js", wantAPI: true},
		{method: http.MethodDelete, path: "/boards/42", wantAPI: true},
		{method: http.MethodOptions, path: "/", wantAPI: true},
		{method: http.MethodPatch, path: "/v1/me", wantAPI: true},
		{method: http.MethodPost, path: "/v1/diagnostics/traces", wantAPI: true},
		// Everything else is the web build's.
		{method: http.MethodGet, path: "/", wantAPI: false},
		{method: http.MethodHead, path: "/", wantAPI: false},
		{method: http.MethodGet, path: "/index.html", wantAPI: false},
		{method: http.MethodGet, path: "/flutter.js", wantAPI: false},
		{method: http.MethodGet, path: "/boards/42", wantAPI: false},
		{method: http.MethodGet, path: "/v1.js", wantAPI: false},
		{method: http.MethodGet, path: "/v2/me", wantAPI: false},
		{method: http.MethodGet, path: "/missing.js", wantAPI: false},
	}
	for _, tt := range tests {
		res := get(t, handler, tt.method, tt.path)
		gotAPI := res.Code == http.StatusAccepted && res.Body.String() == fromAPI
		if gotAPI != tt.wantAPI {
			t.Errorf("%s %s: answered by the API = %t (%d %q), want %t", tt.method, tt.path, gotAPI, res.Code, res.Body.String(), tt.wantAPI)
		}
		if strings.Contains(res.Body.String(), "a file where the API lives") || strings.Contains(res.Body.String(), "named like a probe") {
			t.Errorf("%s %s: a file answered on a path of the API", tt.method, tt.path)
		}
	}
}

func TestFileName(t *testing.T) {
	t.Parallel()

	for path, want := range map[string]string{
		"/":                   "index.html",
		"//":                  "index.html",
		"/.":                  "index.html",
		"/index.html":         "index.html",
		"/a/b.js":             "a/b.js",
		"//a///b.js":          "a/b.js",
		"/a/./b.js":           "a/b.js",
		"/a/":                 "a",
		"/a../b":              "a../b",
		"/.well-known/x.json": ".well-known/x.json",
	} {
		if got, ok := fileName(path); !ok || got != want {
			t.Errorf("fileName(%q) = %q, %t; want %q", path, got, ok, want)
		}
	}
	for _, path := range []string{"", "a.js", "*", "/..", "/../a", "/a/..", "/a/../b", "/a/../../b", `/a\b`, `/..\a`, "/a\x00", "\\", "/a/..\x00", "/...", "/..a/b", "/.env", "/.git/HEAD", "/dir/.DS_Store"} {
		if got, ok := fileName(path); ok {
			t.Errorf("fileName(%q) = %q; want it refused", path, got)
		}
	}
}

func TestHardenedHeadersHeadAndSymlinkLoop(t *testing.T) {
	t.Parallel()

	dir := webFolder(t)
	if err := os.WriteFile(filepath.Join(dir, "icon.svg"), []byte(`<svg xmlns="http://www.w3.org/2000/svg"/>`), 0o600); err != nil {
		t.Fatalf("write svg: %v", err)
	}
	if err := os.Symlink("loop.js", filepath.Join(dir, "loop.js")); err != nil {
		t.Fatalf("symlink loop: %v", err)
	}
	handler, _ := open(t, dir, true)

	// SVG gets its own strict CSP and Permissions-Policy.
	svg := get(t, handler, http.MethodGet, "/icon.svg")
	if svg.Code != http.StatusOK {
		t.Fatalf("GET /icon.svg = %d, want 200", svg.Code)
	}
	if got := svg.Header().Get("Content-Security-Policy"); !strings.Contains(got, "default-src 'none'") {
		t.Errorf("svg CSP = %q, want default-src 'none'", got)
	}
	if got := svg.Header().Get("Permissions-Policy"); got == "" {
		t.Error("Permissions-Policy header missing")
	}

	// HEAD 404 writes no body.
	head := get(t, handler, http.MethodHead, "/missing.js")
	if head.Code != http.StatusNotFound || head.Body.Len() != 0 {
		t.Errorf("HEAD /missing.js = %d body=%q, want 404 empty body", head.Code, head.Body.String())
	}

	// Symlink loop maps ELOOP to 404, not 500.
	loop := get(t, handler, http.MethodGet, "/loop.js")
	if loop.Code != http.StatusNotFound {
		t.Errorf("GET /loop.js = %d, want 404", loop.Code)
	}
}

// Any path gets an answer, none reads outside the folder, and a path is never both a
// path of the API and answered by a file.
func FuzzPaths(f *testing.F) {
	for _, seed := range []string{
		"/", "/index.html", "/../secret.txt", "/assets/../../secret.txt", "/leak.txt", "//etc/passwd", "/v1/me",
		"/x/../v1/me", `/..\secret.txt`, "/a\x00b", "/%2e%2e/secret.txt", "/main.dart.2ba07ee4.wasm", "/up/secret.txt",
	} {
		f.Add(seed)
	}
	dir := webFolder(f)
	for link, destination := range map[string]string{"leak.txt": "../secret.txt", "up": ".."} {
		if err := os.Symlink(destination, filepath.Join(dir, link)); err != nil {
			f.Fatalf("symlink: %v", err)
		}
	}
	files, _ := open(f, dir, false)
	apiHandler := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusAccepted) })
	handler := Split(files, apiHandler)

	f.Fuzz(func(t *testing.T, path string) {
		// The whole input is the path: get would take what follows a "?" for the query.
		request := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/", http.NoBody)
		request.URL.Path = path
		request.Header.Set("Accept-Encoding", "gzip")
		res := httptest.NewRecorder()
		handler.ServeHTTP(res, request)
		if strings.Contains(res.Body.String(), outside) {
			t.Fatalf("GET %q read the file outside the folder", path)
		}
		switch res.Code {
		case http.StatusOK, http.StatusNotFound:
			if IsAPIPath(path) {
				t.Fatalf("GET %q is a path of the API but a file answered: %d", path, res.Code)
			}
		case http.StatusAccepted:
			if !IsAPIPath(path) {
				t.Fatalf("GET %q is no path of the API but the API answered", path)
			}
		default:
			t.Fatalf("GET %q = %d", path, res.Code)
		}
	})
}
