package testenv_test

import (
	"net/http"
	"net/url"
	"strings"
	"sync"
	"testing"

	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

func TestFakeOIDCTokenConcurrentSet(t *testing.T) {
	t.Parallel()

	fake := testenv.NewFakeOIDC(t)
	client := &http.Client{}

	var wg sync.WaitGroup
	wg.Go(func() {
		for range 20 {
			fake.Set(func(f *testenv.FakeOIDC) {
				f.ClientSecret = "rotated-secret"
			})
		}
	})
	wg.Go(func() {
		for range 20 {
			form := url.Values{
				"grant_type":    {"authorization_code"},
				"client_id":     {fake.ClientID},
				"client_secret": {"rotated-secret"},
				"code":          {"missing"},
			}
			req, err := http.NewRequestWithContext(t.Context(), http.MethodPost, fake.URL+"/token", strings.NewReader(form.Encode()))
			if err != nil {
				t.Errorf("build request: %v", err)
				return
			}
			req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
			res, err := client.Do(req)
			if err != nil {
				t.Errorf("POST /token: %v", err)
				return
			}
			if err := res.Body.Close(); err != nil {
				t.Errorf("close body: %v", err)
			}
		}
	})
	wg.Wait()
}
