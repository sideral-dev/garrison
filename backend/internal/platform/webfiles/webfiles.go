// Package webfiles serves the release web build of the app from one folder, so the app
// and the API share an origin. Every file is opened through an os.Root: nothing outside
// the folder can be read, whatever the request path or a symbolic link says.
package webfiles

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"net/http"
	"os"
	"path"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
)

// indexFile is the app's page. A path that names no file gets it, so the app's own
// routes work when they are opened or reloaded.
const indexFile = "index.html"

// webWriteTimeout gives slow mobile links enough time to download multi-MB WebAssembly
// bundles without being cut off by the shorter API WriteTimeout.
const webWriteTimeout = 2 * time.Minute

// permissionsPolicy turns off browser features the app never uses.
const permissionsPolicy = "accelerometer=(), camera=(), geolocation=(), gyroscope=(), magnetometer=(), microphone=(), payment=(), usb=()"

// Cache-Control values. A file named by its content never changes under that name; every
// other file is revalidated on each use, so a new build is picked up at once.
const (
	cacheRevalidate = "no-cache"
	cacheImmutable  = "public, max-age=31536000, immutable"
)

// errNoFile says a name is not a regular file of the folder.
var errNoFile = errors.New("webfiles: no such file")

// Options configures Open.
type Options struct {
	// Logger receives failed reads. Requests for files are not logged otherwise.
	Logger *slog.Logger
	// HTTPS says the site is served over TLS; answers then carry Strict-Transport-Security.
	HTTPS bool
}

// Handler answers GET and HEAD requests with the files of one folder.
type Handler struct {
	root   *os.Root
	logger *slog.Logger
	https  bool
}

// Open returns a Handler on the web build in dir. Call Close when it is no longer used.
// It fails when dir is not a folder that holds index.html: a wrong WEB_DIR is found at
// start-up, not by the first visitor.
func Open(dir string, opts Options) (*Handler, error) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, fmt.Errorf("webfiles: open WEB_DIR: %w", err)
	}
	h := &Handler{root: root, logger: opts.Logger, https: opts.HTTPS}
	if _, err := h.regular(indexFile); err != nil {
		reason := fmt.Errorf("webfiles: WEB_DIR %q has no %s: it must be the folder that make -C frontend build-web writes (frontend/build/web)", dir, indexFile)
		if !errors.Is(err, errNoFile) {
			reason = fmt.Errorf("webfiles: read %s in WEB_DIR: %w", indexFile, err)
		}
		return nil, errors.Join(reason, root.Close())
	}
	return h, nil
}

// Close releases the folder.
func (h *Handler) Close() error {
	if err := h.root.Close(); err != nil {
		return fmt.Errorf("webfiles: close: %w", err)
	}
	return nil
}

// IsAPIPath reports whether a request path belongs to the API: everything under /v1 and
// the two probes. Files never answer on these paths, whatever the folder holds.
func IsAPIPath(requestPath string) bool {
	if !strings.HasPrefix(requestPath, "/") {
		requestPath = "/" + requestPath
	}
	cleaned := path.Clean(requestPath)
	return cleaned == "/v1" || strings.HasPrefix(cleaned, "/v1/") || cleaned == "/healthz" || cleaned == "/readyz"
}

// Split returns a handler that answers GET and HEAD requests outside the API's paths
// from files, and every other request from api.
func Split(files, api http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if (r.Method == http.MethodGet || r.Method == http.MethodHead) && !IsAPIPath(r.URL.Path) {
			files.ServeHTTP(w, r)
			return
		}
		api.ServeHTTP(w, r)
	})
}

// ServeHTTP answers with the file the path names, or with index.html when the path
// names no file and has no file extension. A path with an extension that names no file
// is a 404: a missing script or image must not come back as a page.
func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	header := w.Header()
	h.setHeaders(header)

	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		header.Set("Allow", "GET, HEAD")
		answer(w, r, http.StatusMethodNotAllowed)
		return
	}
	name, ok := fileName(r.URL.Path)
	if !ok {
		answer(w, r, http.StatusNotFound)
		return
	}
	file, info, err := h.openRegular(name)
	if errors.Is(err, errNoFile) {
		if path.Ext(name) != "" {
			answer(w, r, http.StatusNotFound)
			return
		}
		name = indexFile
		file, info, err = h.openRegular(name)
	}
	if err != nil {
		h.failed(w, r, name, err)
		return
	}

	// The build writes a compressed copy next to each file worth compressing.
	served, encoding := name, ""
	if !strings.HasSuffix(name, ".gz") {
		gzFile, gzInfo, gzErr := h.openRegular(name + ".gz")
		switch {
		case gzErr == nil:
			header.Add("Vary", "Accept-Encoding")
			if acceptsGzip(r.Header.Values("Accept-Encoding")) {
				if closeErr := file.Close(); closeErr != nil {
					h.logFailure(r, name, closeErr)
				}
				file, info, served, encoding = gzFile, gzInfo, name+".gz", "gzip"
			} else if closeErr := gzFile.Close(); closeErr != nil {
				h.logFailure(r, name+".gz", closeErr)
			}
		case !errors.Is(gzErr, errNoFile):
			if acceptsGzip(r.Header.Values("Accept-Encoding")) {
				if closeErr := file.Close(); closeErr != nil {
					h.logFailure(r, name, closeErr)
				}
				h.failed(w, r, name+".gz", gzErr)
				return
			}
			h.logFailure(r, name+".gz", gzErr)
		}
	}
	defer func() {
		if err := file.Close(); err != nil {
			h.logFailure(r, served, err)
		}
	}()

	// Extend the write deadline so slow links can download large WebAssembly files.
	// net.Conn deadlines compare against the OS wall clock, so clock.System is always used.
	// httptest.ResponseRecorder returns http.ErrNotSupported, which is ignored.
	if err := http.NewResponseController(w).SetWriteDeadline(clock.System{}.Now().Add(webWriteTimeout)); err != nil && !errors.Is(err, http.ErrNotSupported) {
		h.logFailure(r, served, err)
	}

	// The type is that of the file asked for, never guessed from its bytes.
	mediaType := contentType(name)
	header.Set("Content-Type", mediaType)
	if mediaType == "image/svg+xml" {
		header.Set("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'")
	}
	header.Set("ETag", entityTag(info, encoding))
	if encoding != "" {
		header.Set("Content-Encoding", encoding)
	}
	if hashedName(name) {
		header.Set("Cache-Control", cacheImmutable)
	}
	content := &trackedReader{ReadSeeker: file}
	// ServeContent answers HEAD, ranges and conditional requests (If-None-Match against
	// the ETag, If-Modified-Since against the file's time).
	http.ServeContent(w, r, "", info.ModTime(), content)
	if content.err != nil {
		h.logFailure(r, served, content.err)
	}
}

// setHeaders puts the headers of every answer in place, errors included.
func (h *Handler) setHeaders(header http.Header) {
	// The policy for what the page may load travels inside index.html, written by the
	// build. A <meta> tag cannot forbid framing, so that part is sent here.
	header.Set("Content-Security-Policy", "frame-ancestors 'none'")
	// Cross-origin isolation, which Flutter's multi-threaded WebAssembly renderer needs.
	header.Set("Cross-Origin-Opener-Policy", "same-origin")
	header.Set("Cross-Origin-Embedder-Policy", "require-corp")
	header.Set("Cross-Origin-Resource-Policy", "same-origin")
	header.Set("Permissions-Policy", permissionsPolicy)
	header.Set("X-Content-Type-Options", "nosniff")
	header.Set("Referrer-Policy", "no-referrer")
	header.Set("Cache-Control", cacheRevalidate)
	if h.https {
		header.Set("Strict-Transport-Security", httpserver.StrictTransportSecurity)
	}
}

// answer writes a status with its standard text as the body (header-only on HEAD).
func answer(w http.ResponseWriter, r *http.Request, status int) {
	header := w.Header()
	header.Set("Content-Type", "text/plain; charset=utf-8")
	text := http.StatusText(status) + "\n"
	header.Set("Content-Length", strconv.Itoa(len(text)))
	w.WriteHeader(status)
	if r.Method == http.MethodHead {
		return
	}
	// A failed write means the client went away; there is nobody left to tell.
	if _, err := io.WriteString(w, text); err != nil {
		return
	}
}

// fileName turns a request path into a name inside the folder. It refuses a path that
// tries to leave it or addresses a hidden dotfile (except .well-known); os.Root would
// also refuse escaping paths, but such a request needs no look-up.
func fileName(requestPath string) (name string, ok bool) {
	if !strings.HasPrefix(requestPath, "/") || strings.ContainsAny(requestPath, "\x00\\") {
		return "", false
	}
	for segment := range strings.SplitSeq(requestPath, "/") {
		if segment == ".." {
			return "", false
		}
		if strings.HasPrefix(segment, ".") && segment != "" && segment != "." && segment != ".well-known" {
			return "", false
		}
	}
	name = strings.TrimPrefix(path.Clean(requestPath), "/")
	if name == "" {
		return indexFile, true
	}
	return name, true
}

// regular returns the description of a regular file in the folder, following symbolic
// links that stay inside it.
func (h *Handler) regular(name string) (fs.FileInfo, error) {
	file, info, err := h.openRegular(name)
	if err != nil {
		return nil, err
	}
	return info, file.Close()
}

// openRegular opens a regular file and stats the opened descriptor so ETag, ModTime and
// body bytes always describe the same file (no Stat-to-Open TOCTOU).
func (h *Handler) openRegular(name string) (*os.File, fs.FileInfo, error) {
	file, err := h.root.Open(name)
	switch {
	case errors.Is(err, fs.ErrNotExist), errors.Is(err, syscall.ENOTDIR), errors.Is(err, syscall.ENAMETOOLONG), errors.Is(err, syscall.ELOOP):
		return nil, nil, errNoFile
	case err != nil:
		return nil, nil, err
	}
	info, err := file.Stat()
	if err != nil {
		return nil, nil, errors.Join(err, file.Close())
	}
	if !info.Mode().IsRegular() {
		return nil, nil, errors.Join(errNoFile, file.Close())
	}
	return file, info, nil
}

// failed answers a request whose file could not be read, and logs why. A refusal by the
// operating system (permissions, a broken disk) is the server's fault, a 500. A refusal
// by os.Root, a link that points out of the folder, is answered like a file that is not
// there: the visitor learns nothing about what lies outside.
func (h *Handler) failed(w http.ResponseWriter, r *http.Request, name string, err error) {
	h.logFailure(r, name, err)
	if _, system := errors.AsType[syscall.Errno](err); system {
		answer(w, r, http.StatusInternalServerError)
		return
	}
	answer(w, r, http.StatusNotFound)
}

// logFailure logs a failed read. The request path is user input and stays out of the
// log; the name is logged only when it is a name the folder itself holds.
func (h *Handler) logFailure(r *http.Request, name string, err error) {
	attrs := []slog.Attr{slog.String("error", cause(err).Error())}
	if _, statErr := h.root.Lstat(name); statErr == nil {
		attrs = append(attrs, slog.String("file", name))
	}
	h.logger.LogAttrs(r.Context(), slog.LevelError, "reading a web file failed", attrs...)
}

// cause strips the file name that os puts in front of its errors.
func cause(err error) error {
	if pathErr, ok := errors.AsType[*fs.PathError](err); ok {
		return pathErr.Err
	}
	return err
}

// trackedReader remembers the first error of reading or seeking a file, which
// http.ServeContent does not report.
type trackedReader struct {
	io.ReadSeeker

	err error
}

func (t *trackedReader) Read(p []byte) (int, error) {
	n, err := t.ReadSeeker.Read(p)
	if err != nil && !errors.Is(err, io.EOF) && t.err == nil {
		t.err = err
	}
	return n, err
}

func (t *trackedReader) Seek(offset int64, whence int) (int64, error) {
	position, err := t.ReadSeeker.Seek(offset, whence)
	if err != nil && t.err == nil {
		t.err = err
	}
	return position, err
}

// entityTag builds a strong ETag from the size and time of the file that is sent. The
// compressed copy is another representation and gets another tag.
func entityTag(info fs.FileInfo, encoding string) string {
	tag := strconv.FormatInt(info.Size(), 16) + "-" + strconv.FormatInt(info.ModTime().UnixNano(), 16)
	if encoding != "" {
		tag += "-" + encoding
	}
	return `"` + tag + `"`
}

// acceptsGzip reads Accept-Encoding (RFC 9110, section 12.5.3): gzip is accepted when it
// is listed with a quality above zero, or when "*" is and gzip is not listed.
func acceptsGzip(values []string) bool {
	wildcard := false
	for _, value := range values {
		for entry := range strings.SplitSeq(value, ",") {
			coding, parameters, _ := strings.Cut(entry, ";")
			coding = strings.ToLower(strings.TrimSpace(coding))
			if coding != "gzip" && coding != "x-gzip" && coding != "*" {
				continue
			}
			accepted := qualityAboveZero(parameters)
			if coding != "*" {
				return accepted
			}
			wildcard = accepted
		}
	}
	return wildcard
}

// qualityAboveZero reads the q parameter of one Accept-Encoding entry. No parameter
// means 1; one that cannot be read means the entry is not accepted.
func qualityAboveZero(parameters string) bool {
	for parameter := range strings.SplitSeq(parameters, ";") {
		name, value, found := strings.Cut(strings.TrimSpace(parameter), "=")
		if !found || !strings.EqualFold(strings.TrimSpace(name), "q") {
			continue
		}
		quality, err := strconv.ParseFloat(strings.TrimSpace(value), 64)
		return err == nil && quality > 0 && quality <= 1
	}
	return true
}

// hashLength is the length of the content hash in a file name: the first 8 hexadecimal
// digits of the file's SHA-256, as `flutter build web --web-content-hash` writes it.
const hashLength = 8

// hashedName reports whether the build named the file by its content:
// <stem>.<hash><extension>, where the extension is absent (NOTICES.65a06263), single
// (main.dart.2ba07ee4.wasm) or one of Flutter's source-map pairs (main.dart.fa2de473.js.map).
// Only the name is looked at. A file that merely looks like this is cached for a year.
func hashedName(name string) bool {
	parts := strings.Split(path.Base(name), ".")
	last := len(parts) - 1
	if parts[0] == "" {
		return false
	}
	switch {
	case last >= 1 && isHash(parts[last]):
		return true
	case last >= 2 && isHash(parts[last-1]):
		return true
	case last >= 3 && isHash(parts[last-2]) && parts[last] == "map":
		return slices.Contains([]string{"js", "mjs", "wasm"}, parts[last-1])
	}
	return false
}

func isHash(part string) bool {
	if len(part) != hashLength {
		return false
	}
	for _, c := range []byte(part) {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

// contentTypes maps the extensions of a Flutter web build to media types. The table is
// the server's own: the answer must not depend on what the host has in /etc/mime.types,
// and the image this runs in has no such file.
var contentTypes = map[string]string{
	".html":        "text/html; charset=utf-8",
	".js":          "text/javascript; charset=utf-8",
	".mjs":         "text/javascript; charset=utf-8",
	".css":         "text/css; charset=utf-8",
	".txt":         "text/plain; charset=utf-8",
	".json":        "application/json",
	".map":         "application/json",
	".webmanifest": "application/manifest+json",
	".wasm":        "application/wasm",
	".gz":          "application/gzip",
	".png":         "image/png",
	".jpg":         "image/jpeg",
	".jpeg":        "image/jpeg",
	".gif":         "image/gif",
	".webp":        "image/webp",
	".svg":         "image/svg+xml",
	".ico":         "image/x-icon",
	".ttf":         "font/ttf",
	".otf":         "font/otf",
	".woff":        "font/woff",
	".woff2":       "font/woff2",
}

// contentType returns the media type of a file by its extension. A file the table does
// not know is sent as bytes; with nosniff the browser does not guess either.
func contentType(name string) string {
	if mediaType, known := contentTypes[strings.ToLower(path.Ext(name))]; known {
		return mediaType
	}
	return "application/octet-stream"
}
