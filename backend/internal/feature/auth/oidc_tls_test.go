package auth

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"io"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func testOIDCCert(t *testing.T) (cert tls.Certificate, caPath string) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	if err != nil {
		t.Fatalf("generate key: %v", err)
	}
	now := time.Date(2026, 12, 26, 0, 0, 0, 0, time.UTC)
	tmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: "idp.example.test"},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.Add(24 * time.Hour),
		BasicConstraintsValid: true,
		IsCA:                  true,
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:              []string{"idp.example.test"},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatalf("create cert: %v", err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		t.Fatalf("marshal key: %v", err)
	}
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})
	pair, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		t.Fatalf("load key pair: %v", err)
	}
	caPath = filepath.Join(t.TempDir(), "ca.pem")
	if err := os.WriteFile(caPath, certPEM, 0o600); err != nil {
		t.Fatalf("write ca: %v", err)
	}
	return pair, caPath
}

func TestOIDCTransportEnforcesTLS13AndPostQuantumKeyExchange(t *testing.T) {
	t.Parallel()

	cert, caPath := testOIDCCert(t)
	refTime := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	t.Run("negotiates TLS 1.3 with X25519MLKEM768 using custom CA", func(t *testing.T) {
		t.Parallel()
		transport, err := newOIDCTransport(caPath)
		if err != nil {
			t.Fatalf("newOIDCTransport: %v", err)
		}
		defer transport.CloseIdleConnections()

		if transport.TLSClientConfig.MinVersion != tls.VersionTLS13 {
			t.Fatalf("MinVersion = 0x%x, want TLS 1.3 (0x%x)", transport.TLSClientConfig.MinVersion, tls.VersionTLS13)
		}
		if transport.TLSClientConfig.CurvePreferences != nil {
			t.Fatalf("CurvePreferences = %v, want nil", transport.TLSClientConfig.CurvePreferences)
		}
		transport.TLSClientConfig.Time = func() time.Time { return refTime }
		transport.ForceAttemptHTTP2 = false
		transport.Proxy = nil

		var (
			wg         sync.WaitGroup
			mu         sync.Mutex
			negotiated tls.ConnectionState
		)
		transport.DialContext = func(ctx context.Context, _, _ string) (net.Conn, error) {
			srvConn, cliConn := net.Pipe()
			wg.Go(func() {
				defer func() {
					if err := srvConn.Close(); err != nil {
						t.Errorf("close server pipe: %v", err)
					}
				}()
				tlsSrv := tls.Server(srvConn, &tls.Config{
					Certificates: []tls.Certificate{cert},
					MinVersion:   tls.VersionTLS13,
				})
				if err := tlsSrv.HandshakeContext(ctx); err != nil {
					t.Errorf("server handshake: %v", err)
					return
				}
				mu.Lock()
				negotiated = tlsSrv.ConnectionState()
				mu.Unlock()
				req, err := http.ReadRequest(bufio.NewReader(tlsSrv))
				if err != nil {
					t.Errorf("read request: %v", err)
					return
				}
				if _, err := io.Copy(io.Discard, req.Body); err != nil {
					t.Errorf("read request body: %v", err)
					return
				}
				if err := req.Body.Close(); err != nil {
					t.Errorf("close request body: %v", err)
					return
				}
				if _, err := tlsSrv.Write([]byte("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")); err != nil {
					t.Errorf("write response: %v", err)
				}
			})
			return cliConn, nil
		}

		req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, "https://idp.example.test/.well-known/openid-configuration", http.NoBody)
		if err != nil {
			t.Fatalf("NewRequestWithContext: %v", err)
		}
		resp, err := (&http.Client{Transport: transport, Timeout: 2 * time.Second}).Do(req)
		if err != nil {
			transport.CloseIdleConnections()
			wg.Wait()
			t.Fatalf("Do over TLS 1.3: %v", err)
		}
		if _, err := io.Copy(io.Discard, resp.Body); err != nil {
			t.Errorf("read body: %v", err)
		}
		if err := resp.Body.Close(); err != nil {
			t.Errorf("close body: %v", err)
		}
		transport.CloseIdleConnections()
		wg.Wait()
		if negotiated.Version != tls.VersionTLS13 {
			t.Errorf("Version = 0x%x, want TLS 1.3 (0x%x)", negotiated.Version, tls.VersionTLS13)
		}
		if negotiated.CurveID != tls.X25519MLKEM768 {
			t.Errorf("CurveID = %v, want %v", negotiated.CurveID, tls.X25519MLKEM768)
		}
	})

	t.Run("rejects TLS 1.2-only provider", func(t *testing.T) {
		t.Parallel()
		transport, err := newOIDCTransport(caPath)
		if err != nil {
			t.Fatalf("newOIDCTransport: %v", err)
		}
		defer transport.CloseIdleConnections()

		transport.TLSClientConfig.Time = func() time.Time { return refTime }
		transport.ForceAttemptHTTP2 = false
		transport.Proxy = nil

		var wg sync.WaitGroup
		transport.DialContext = func(ctx context.Context, _, _ string) (net.Conn, error) {
			srvConn, cliConn := net.Pipe()
			wg.Go(func() {
				defer func() {
					if err := srvConn.Close(); err != nil {
						t.Errorf("close server pipe: %v", err)
					}
				}()
				tlsSrv := tls.Server(srvConn, &tls.Config{
					Certificates: []tls.Certificate{cert},
					MinVersion:   tls.VersionTLS12,
					MaxVersion:   tls.VersionTLS12,
				})
				if err := tlsSrv.HandshakeContext(ctx); err == nil {
					t.Error("server completed TLS 1.2 handshake; want rejection")
				}
			})
			return cliConn, nil
		}

		req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, "https://idp.example.test/.well-known/openid-configuration", http.NoBody)
		if err != nil {
			t.Fatalf("NewRequestWithContext: %v", err)
		}
		resp, err := (&http.Client{Transport: transport, Timeout: 2 * time.Second}).Do(req)
		transport.CloseIdleConnections()
		wg.Wait()
		if err == nil {
			if closeErr := resp.Body.Close(); closeErr != nil {
				t.Errorf("close body: %v", closeErr)
			}
			t.Fatal("request succeeded against a TLS 1.2-only provider; want handshake failure")
		}
	})
}
