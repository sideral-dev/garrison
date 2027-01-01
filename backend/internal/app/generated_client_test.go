package app_test

import (
	"errors"
	"net/http"
	"testing"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
)

type failingDoer struct{ err error }

func (d failingDoer) Do(*http.Request) (*http.Response, error) { return nil, d.err }

func TestGeneratedClientRequiresTransport(t *testing.T) {
	t.Parallel()
	const endpoint = "https://example.invalid"
	if _, err := api.NewClientWithResponses(endpoint); err == nil {
		t.Error("NewClientWithResponses without a transport succeeded, want an error")
	}
	expected := errors.New("test transport")
	client, err := api.NewClientWithResponses(endpoint, api.WithHTTPClient(failingDoer{expected}))
	if err != nil {
		t.Fatalf("NewClientWithResponses with supplied client: %v", err)
	}
	_, err = client.GetHealthWithResponse(t.Context())
	if !errors.Is(err, expected) {
		t.Errorf("GetHealthWithResponse error = %v, want injected transport error", err)
	}
}
