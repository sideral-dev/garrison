package httpserver_test

import (
	"crypto/tls"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
)

func TestNewProbeClient(t *testing.T) {
	t.Parallel()

	client := httpserver.NewProbeClient(3 * time.Second)
	if client.Timeout != 3*time.Second {
		t.Errorf("Timeout = %v, want 3s", client.Timeout)
	}
	transport, ok := client.Transport.(*http.Transport)
	if !ok {
		t.Fatalf("Transport type = %T, want *http.Transport", client.Transport)
	}
	if transport.Proxy != nil {
		t.Error("expected Proxy to be nil")
	}
	if transport.TLSClientConfig == nil || transport.TLSClientConfig.MinVersion != tls.VersionTLS13 || transport.TLSClientConfig.CurvePreferences != nil {
		t.Errorf("TLSClientConfig = %+v, want MinVersion TLS 1.3 with nil CurvePreferences", transport.TLSClientConfig)
	}

	var hitTarget bool
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		hitTarget = true
		w.WriteHeader(http.StatusOK)
	}))
	t.Cleanup(target.Close)

	redirect := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, target.URL, http.StatusFound)
	}))
	t.Cleanup(redirect.Close)

	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, redirect.URL, http.NoBody)
	if err != nil {
		t.Fatalf("NewRequestWithContext: %v", err)
	}
	resp, err := client.Do(req)
	if err != nil {
		t.Fatalf("Do: %v", err)
	}
	if err := resp.Body.Close(); err != nil {
		t.Errorf("Close: %v", err)
	}
	if resp.StatusCode != http.StatusFound {
		t.Errorf("StatusCode = %d, want 302", resp.StatusCode)
	}
	if hitTarget {
		t.Error("probe client followed redirect")
	}
}
