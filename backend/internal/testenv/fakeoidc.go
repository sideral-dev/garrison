package testenv

import (
	"cmp"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json/v2"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/go-jose/go-jose/v4"
	"github.com/go-jose/go-jose/v4/jwt"
)

// FakeOIDCUser is the person "signed in" at the fake provider.
type FakeOIDCUser struct {
	Subject           string
	Name              string
	PreferredUsername string
	Email             string
	EmailVerified     bool
}

// FakeOIDC is a small OIDC provider for tests: discovery, authorization code flow with
// PKCE, signed ID tokens and UserInfo. It behaves like a real provider, including
// rejecting a wrong client secret or PKCE verifier, so the client code under test is
// exercised for real. Knobs let a test make it misbehave.
//
// FakeOIDC is safe for concurrent use when fields are mutated through Set.
type FakeOIDC struct {
	// URL is the issuer.
	URL          string
	ClientID     string
	ClientSecret string

	mu sync.Mutex
	// User is who the provider says is signing in.
	User FakeOIDCUser
	// DenyConsent makes the authorization endpoint return access_denied.
	DenyConsent bool
	// WrongNonce puts another nonce in the ID token than the client asked for.
	WrongNonce bool
	// UserInfoSubject, when set, makes UserInfo answer for another subject.
	UserInfoSubject string

	t      *testing.T
	key    *rsa.PrivateKey
	codes  map[string]fakeGrant
	tokens map[string]FakeOIDCUser
}

type fakeGrant struct {
	redirectURI string
	nonce       string
	challenge   string
	user        FakeOIDCUser
}

// NewFakeOIDC starts a fake provider. It stops when the test ends.
func NewFakeOIDC(t *testing.T) *FakeOIDC {
	t.Helper()

	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatalf("testenv: fake OIDC key: %v", err)
	}
	fake := &FakeOIDC{ //nolint:gosec // the client secret below is a fixture of the fake provider
		ClientID:     "garrison-test",
		ClientSecret: "fake-oidc-client-secret",
		User: FakeOIDCUser{
			Subject:           "subject-alice",
			Name:              "Alice Example",
			PreferredUsername: "alice",
			Email:             "alice@example.com",
			EmailVerified:     true,
		},
		t:      t,
		key:    key,
		codes:  map[string]fakeGrant{},
		tokens: map[string]FakeOIDCUser{},
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /.well-known/openid-configuration", fake.discovery)
	mux.HandleFunc("GET /jwks", fake.jwks)
	mux.HandleFunc("GET /authorize", fake.authorize)
	mux.HandleFunc("POST /token", fake.token)
	mux.HandleFunc("GET /userinfo", fake.userinfo)

	server := httptest.NewServer(mux)
	t.Cleanup(server.Close)
	fake.URL = server.URL
	return fake
}

// Set changes the provider's behaviour under its lock.
func (f *FakeOIDC) Set(change func(*FakeOIDC)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	change(f)
}

func randomHex() (string, error) {
	raw := make([]byte, 16)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	return hex.EncodeToString(raw), nil
}

func (f *FakeOIDC) writeJSON(w http.ResponseWriter, status int, value any) {
	encoded, err := json.Marshal(value)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	if _, err := w.Write(encoded); err != nil {
		f.t.Errorf("testenv: fake OIDC: write response: %v", err)
	}
}

func (f *FakeOIDC) discovery(w http.ResponseWriter, _ *http.Request) {
	f.writeJSON(w, http.StatusOK, map[string]any{
		"issuer":                                f.URL,
		"authorization_endpoint":                f.URL + "/authorize",
		"token_endpoint":                        f.URL + "/token",
		"userinfo_endpoint":                     f.URL + "/userinfo",
		"jwks_uri":                              f.URL + "/jwks",
		"response_types_supported":              []string{"code"},
		"subject_types_supported":               []string{"public"},
		"id_token_signing_alg_values_supported": []string{"RS256"},
		"code_challenge_methods_supported":      []string{"S256"},
	})
}

func (f *FakeOIDC) jwks(w http.ResponseWriter, _ *http.Request) {
	f.writeJSON(w, http.StatusOK, jose.JSONWebKeySet{Keys: []jose.JSONWebKey{{
		Key: &f.key.PublicKey, KeyID: "fake-key", Algorithm: "RS256", Use: "sig",
	}}})
}

// authorize plays the part of the provider's sign-in page: the user is already signed
// in, so it redirects straight back with a code (or with access_denied).
func (f *FakeOIDC) authorize(w http.ResponseWriter, r *http.Request) {
	query := r.URL.Query()
	redirectURI, err := url.Parse(query.Get("redirect_uri"))
	if err != nil {
		http.Error(w, "invalid authorization request", http.StatusBadRequest)
		return
	}

	f.mu.Lock()
	defer f.mu.Unlock()

	invalidAuth := query.Get("client_id") != f.ClientID ||
		query.Get("response_type") != "code" ||
		query.Get("code_challenge_method") != "S256" ||
		query.Get("code_challenge") == "" ||
		query.Get("state") == ""
	if invalidAuth {
		http.Error(w, "invalid authorization request", http.StatusBadRequest)
		return
	}

	back := redirectURI.Query()
	back.Set("state", query.Get("state"))
	if f.DenyConsent {
		back.Set("error", "access_denied")
		back.Set("error_description", "the user said no")
	} else {
		code, err := randomHex()
		if err != nil {
			http.Error(w, "random source failed", http.StatusInternalServerError)
			return
		}
		f.codes[code] = fakeGrant{
			redirectURI: query.Get("redirect_uri"),
			nonce:       query.Get("nonce"),
			challenge:   query.Get("code_challenge"),
			user:        f.User,
		}
		back.Set("code", code)
	}
	redirectURI.RawQuery = back.Encode()
	// Redirecting to the client's redirect_uri is what an authorization endpoint does.
	http.Redirect(w, r, redirectURI.String(), http.StatusFound) //nolint:gosec // test double; see above
}

func (f *FakeOIDC) token(w http.ResponseWriter, r *http.Request) {
	if err := r.ParseForm(); err != nil {
		f.writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid_request"})
		return
	}
	clientID, clientSecret, basic := r.BasicAuth()
	if !basic {
		clientID, clientSecret = r.PostForm.Get("client_id"), r.PostForm.Get("client_secret")
	}
	if unescaped, err := url.QueryUnescape(clientSecret); err == nil {
		clientSecret = unescaped
	}

	f.mu.Lock()
	defer f.mu.Unlock()

	if clientID != f.ClientID || subtle.ConstantTimeCompare([]byte(clientSecret), []byte(f.ClientSecret)) != 1 {
		f.writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "invalid_client"})
		return
	}

	code := r.PostForm.Get("code")
	grant, found := f.codes[code]
	delete(f.codes, code) // single use
	digest := sha256.Sum256([]byte(r.PostForm.Get("code_verifier")))
	invalidGrant := !found ||
		r.PostForm.Get("grant_type") != "authorization_code" ||
		r.PostForm.Get("redirect_uri") != grant.redirectURI ||
		base64.RawURLEncoding.EncodeToString(digest[:]) != grant.challenge
	if invalidGrant {
		f.writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid_grant"})
		return
	}

	nonce := grant.nonce
	if f.WrongNonce {
		nonce = "not-the-nonce-you-sent"
	}
	signer, err := jose.NewSigner(
		jose.SigningKey{Algorithm: jose.RS256, Key: f.key},
		(&jose.SignerOptions{}).WithType("JWT").WithHeader("kid", "fake-key"),
	)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	now := time.Now() //nolint:forbidigo // the client under test checks the token against the real clock
	idToken, err := jwt.Signed(signer).Claims(map[string]any{
		"iss":   f.URL,
		"sub":   grant.user.Subject,
		"aud":   f.ClientID,
		"iat":   now.Unix(),
		"exp":   now.Add(5 * time.Minute).Unix(),
		"nonce": nonce,
	}).Serialize()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}

	accessToken, err := randomHex()
	if err != nil {
		http.Error(w, "random source failed", http.StatusInternalServerError)
		return
	}
	f.tokens[accessToken] = grant.user
	f.writeJSON(w, http.StatusOK, map[string]any{
		"access_token": accessToken,
		"token_type":   "Bearer",
		"expires_in":   300,
		"id_token":     idToken,
	})
}

func (f *FakeOIDC) userinfo(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()

	token, isBearer := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	user, found := f.tokens[token]
	if !isBearer || !found {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	f.writeJSON(w, http.StatusOK, map[string]any{
		"sub":                cmp.Or(f.UserInfoSubject, user.Subject),
		"name":               user.Name,
		"preferred_username": user.PreferredUsername,
		"email":              user.Email,
		"email_verified":     user.EmailVerified,
	})
}
