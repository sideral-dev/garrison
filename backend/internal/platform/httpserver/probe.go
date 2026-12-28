package httpserver

import (
	"net/http"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/platform/tlsconfig"
)

// NewProbeClient returns an HTTP client for container health probes: explicit
// timeout, no proxy from the environment, shared TLS policy, and no redirects followed.
func NewProbeClient(timeout time.Duration) *http.Client {
	return &http.Client{
		Timeout: timeout,
		Transport: &http.Transport{
			Proxy:           nil,
			TLSClientConfig: tlsconfig.Client(),
		},
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
}
