package diagnostics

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
	"log/slog"
	"math/big"
	"net"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"
)

func testCertPair(t *testing.T) (tls.Certificate, *x509.CertPool) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	if err != nil {
		t.Fatalf("generate key: %v", err)
	}
	now := time.Date(2026, 12, 26, 0, 0, 0, 0, time.UTC)
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "relay.test"},
		NotBefore:    now.Add(-time.Hour),
		NotAfter:     now.Add(24 * time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:     []string{"relay.test"},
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
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(certPEM) {
		t.Fatal("append cert to pool")
	}
	return pair, pool
}

func TestForwarderEnforcesTLS13AndPostQuantumKeyExchange(t *testing.T) {
	t.Parallel()

	cert, pool := testCertPair(t)
	refTime := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	t.Run("negotiates TLS 1.3 with X25519MLKEM768", func(t *testing.T) {
		t.Parallel()
		fwd := newForwarder(Settings{Timeout: 2 * time.Second}, slog.New(slog.DiscardHandler))
		defer fwd.close()

		if fwd.transport.TLSClientConfig == nil {
			t.Fatal("forwarder transport has nil TLSClientConfig; want TLS 1.3 policy")
		}
		if fwd.transport.TLSClientConfig.MinVersion != tls.VersionTLS13 {
			t.Fatalf("MinVersion = 0x%x, want TLS 1.3 (0x%x)", fwd.transport.TLSClientConfig.MinVersion, tls.VersionTLS13)
		}
		fwd.transport.TLSClientConfig.RootCAs = pool
		fwd.transport.TLSClientConfig.Time = func() time.Time { return refTime }
		fwd.transport.ForceAttemptHTTP2 = false

		var (
			wg         sync.WaitGroup
			mu         sync.Mutex
			negotiated tls.ConnectionState
		)
		fwd.transport.DialContext = func(ctx context.Context, _, _ string) (net.Conn, error) {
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
				if _, err := tlsSrv.Write([]byte("HTTP/1.1 204 No Content\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")); err != nil {
					t.Errorf("write response: %v", err)
				}
			})
			return cliConn, nil
		}

		err := fwd.post(t.Context(), "traces", "https://relay.test/v1/traces", "application/json", "", strings.NewReader("{}"), 2)
		fwd.close()
		wg.Wait()
		if err != nil {
			t.Fatalf("post over TLS 1.3: %v", err)
		}
		if negotiated.Version != tls.VersionTLS13 {
			t.Errorf("negotiated TLS version = 0x%x, want TLS 1.3 (0x%x)", negotiated.Version, tls.VersionTLS13)
		}
		if negotiated.CurveID != tls.X25519MLKEM768 {
			t.Errorf("negotiated CurveID = %v, want %v", negotiated.CurveID, tls.X25519MLKEM768)
		}
	})

	t.Run("rejects TLS 1.2-only server", func(t *testing.T) {
		t.Parallel()
		fwd := newForwarder(Settings{Timeout: 2 * time.Second}, slog.New(slog.DiscardHandler))
		defer fwd.close()

		if fwd.transport.TLSClientConfig == nil {
			t.Fatal("forwarder transport has nil TLSClientConfig; want TLS 1.3 policy")
		}
		fwd.transport.TLSClientConfig.RootCAs = pool
		fwd.transport.TLSClientConfig.Time = func() time.Time { return refTime }
		fwd.transport.ForceAttemptHTTP2 = false

		var wg sync.WaitGroup
		fwd.transport.DialContext = func(ctx context.Context, _, _ string) (net.Conn, error) {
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
				// Handshake is expected to fail because the client requires TLS 1.3.
				if err := tlsSrv.HandshakeContext(ctx); err == nil {
					t.Error("server completed TLS 1.2 handshake; want rejection")
				}
			})
			return cliConn, nil
		}

		err := fwd.post(t.Context(), "traces", "https://relay.test/v1/traces", "application/json", "", strings.NewReader("{}"), 2)
		fwd.close()
		wg.Wait()
		if err == nil {
			t.Fatal("post succeeded against a TLS 1.2-only server; want handshake failure")
		}
	})
}
