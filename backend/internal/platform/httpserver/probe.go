package httpserver

import (
	"net/http"
	"time"
)

// NewProbeClient returns an HTTP client for container health probes: explicit
// timeout, no proxy from the environment, and no redirects followed.
func NewProbeClient(timeout time.Duration) *http.Client {
	return &http.Client{
		Timeout:   timeout,
		Transport: &http.Transport{Proxy: nil},
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
}
