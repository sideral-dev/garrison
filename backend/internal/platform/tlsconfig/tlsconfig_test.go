package tlsconfig_test

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"errors"
	"io"
	"math/big"
	"net"
	"sync"
	"testing"
	"time"

	"github.com/google/go-cmp/cmp"

	"github.com/sideral-dev/garrison/backend/internal/platform/tlsconfig"
)

var testRefTime = time.Date(2026, 12, 26, 12, 0, 0, 0, time.UTC)

// bufferedPipe returns a pair of in-memory net.Conns backed by buffered io.Pipes via
// async copy goroutines so simultaneous writes (such as TLS 1.3 HelloRetryRequest dummy
// ChangeCipherSpec records) do not deadlock like unbuffered net.Pipe does.
func bufferedPipe(t *testing.T) (server, client net.Conn) {
	t.Helper()
	a := newMemStream()
	b := newMemStream()
	c1 := &memConn{r: a, w: b}
	c2 := &memConn{r: b, w: a}
	t.Cleanup(func() {
		if err := c1.Close(); err != nil {
			t.Errorf("close c1: %v", err)
		}
		if err := c2.Close(); err != nil {
			t.Errorf("close c2: %v", err)
		}
	})
	return c1, c2
}

type memStream struct {
	mu     sync.Mutex
	cond   *sync.Cond
	buf    []byte
	closed bool
}

func newMemStream() *memStream {
	s := &memStream{}
	s.cond = sync.NewCond(&s.mu)
	return s
}

func (s *memStream) Read(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for len(s.buf) == 0 && !s.closed {
		s.cond.Wait()
	}
	if len(s.buf) == 0 {
		return 0, io.EOF
	}
	n := copy(p, s.buf)
	s.buf = s.buf[n:]
	return n, nil
}

func (s *memStream) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return 0, io.ErrClosedPipe
	}
	s.buf = append(s.buf, p...)
	s.cond.Broadcast()
	return len(p), nil
}

func (s *memStream) Close() error {
	s.mu.Lock()
	s.closed = true
	s.cond.Broadcast()
	s.mu.Unlock()
	return nil
}

type memConn struct {
	r, w *memStream
}

func (c *memConn) Read(p []byte) (int, error)  { return c.r.Read(p) }
func (c *memConn) Write(p []byte) (int, error) { return c.w.Write(p) }
func (c *memConn) Close() error {
	return errors.Join(c.r.Close(), c.w.Close())
}
func (c *memConn) LocalAddr() net.Addr              { return memAddr{} }
func (c *memConn) RemoteAddr() net.Addr             { return memAddr{} }
func (c *memConn) SetDeadline(time.Time) error      { return nil }
func (c *memConn) SetReadDeadline(time.Time) error  { return nil }
func (c *memConn) SetWriteDeadline(time.Time) error { return nil }

type memAddr struct{}

func (memAddr) Network() string { return "mem" }
func (memAddr) String() string  { return "mem" }

func selfSignedCert(t *testing.T, dnsName string) (tls.Certificate, *x509.CertPool) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	if err != nil {
		t.Fatalf("generate key: %v", err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: dnsName},
		NotBefore:    testRefTime.Add(-time.Hour),
		NotAfter:     testRefTime.Add(24 * time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:     []string{dnsName},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatalf("create certificate: %v", err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		t.Fatalf("marshal private key: %v", err)
	}
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})
	pair, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		t.Fatalf("load key pair: %v", err)
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(certPEM) {
		t.Fatal("append certificate to pool")
	}
	return pair, pool
}

func handshakePipe(t *testing.T, clientCfg, serverCfg *tls.Config) (tls.ConnectionState, error) {
	t.Helper()
	srvRaw, cliRaw := bufferedPipe(t)

	srv := tls.Server(srvRaw, serverCfg)
	cli := tls.Client(cliRaw, clientCfg)

	var wg sync.WaitGroup
	wg.Go(func() {
		// The server handshake may fail intentionally in negative tests; close its side
		// so the client never blocks waiting for a response.
		if err := srv.HandshakeContext(t.Context()); err != nil {
			if closeErr := srvRaw.Close(); closeErr != nil {
				t.Errorf("close failed server pipe: %v", closeErr)
			}
		}
	})

	err := cli.HandshakeContext(t.Context())
	if err != nil {
		if closeErr := cliRaw.Close(); closeErr != nil {
			t.Errorf("close failed client pipe: %v", closeErr)
		}
	}
	wg.Wait()
	return cli.ConnectionState(), err
}

func TestClientPolicy(t *testing.T) {
	t.Parallel()

	cfg := tlsconfig.Client()
	if cfg.MinVersion != tls.VersionTLS13 {
		t.Errorf("MinVersion = 0x%x, want TLS 1.3 (0x%x)", cfg.MinVersion, tls.VersionTLS13)
	}
	if cfg.CurvePreferences != nil {
		t.Errorf("CurvePreferences = %v, want nil (Go post-quantum default)", cfg.CurvePreferences)
	}
}

func TestHardenClientPreservesVerificationSettings(t *testing.T) {
	t.Parallel()

	// Nil input must be a safe no-op.
	tlsconfig.HardenClient(nil)

	_, pool := selfSignedCert(t, "db.example.test")
	verify := func([][]byte, [][]*x509.Certificate) error { return nil }
	cfg := &tls.Config{
		MinVersion:            tls.VersionTLS12,
		CurvePreferences:      []tls.CurveID{tls.CurveP256},
		ServerName:            "db.example.test",
		RootCAs:               pool,
		NextProtos:            []string{"postgresql"},
		VerifyPeerCertificate: verify,
	}

	tlsconfig.HardenClient(cfg)

	if cfg.MinVersion != tls.VersionTLS13 {
		t.Errorf("MinVersion = 0x%x, want TLS 1.3 (0x%x)", cfg.MinVersion, tls.VersionTLS13)
	}
	if cfg.CurvePreferences != nil {
		t.Errorf("CurvePreferences = %v, want nil", cfg.CurvePreferences)
	}
	if cfg.ServerName != "db.example.test" {
		t.Errorf("ServerName = %q, want db.example.test", cfg.ServerName)
	}
	if cfg.RootCAs != pool {
		t.Error("RootCAs was overwritten")
	}
	if diff := cmp.Diff([]string{"postgresql"}, cfg.NextProtos); diff != "" {
		t.Errorf("NextProtos mismatch (-want +got):\n%s", diff)
	}
	if cfg.VerifyPeerCertificate == nil {
		t.Error("VerifyPeerCertificate was cleared")
	}
}

func TestClientHandshakeNegotiation(t *testing.T) {
	t.Parallel()

	cert, pool := selfSignedCert(t, "api.example.test")

	t.Run("negotiates TLS 1.3 with X25519MLKEM768", func(t *testing.T) {
		t.Parallel()
		clientCfg := tlsconfig.Client()
		clientCfg.ServerName = "api.example.test"
		clientCfg.RootCAs = pool
		clientCfg.Time = func() time.Time { return testRefTime }

		var offeredCurves []tls.CurveID
		baseServerCfg := &tls.Config{
			Certificates: []tls.Certificate{cert},
			MinVersion:   tls.VersionTLS13,
		}
		serverCfg := &tls.Config{
			Certificates: []tls.Certificate{cert},
			MinVersion:   tls.VersionTLS13,
			GetConfigForClient: func(hello *tls.ClientHelloInfo) (*tls.Config, error) {
				offeredCurves = hello.SupportedCurves
				return baseServerCfg, nil
			},
		}

		state, err := handshakePipe(t, clientCfg, serverCfg)
		if err != nil {
			t.Fatalf("Handshake: %v", err)
		}
		if len(offeredCurves) == 0 || offeredCurves[0] != tls.X25519MLKEM768 {
			t.Errorf("first offered curve = %v, want %v", offeredCurves, tls.X25519MLKEM768)
		}
		if state.Version != tls.VersionTLS13 {
			t.Errorf("Version = 0x%x, want TLS 1.3 (0x%x)", state.Version, tls.VersionTLS13)
		}
		if state.CurveID != tls.X25519MLKEM768 {
			t.Errorf("CurveID = %v, want %v", state.CurveID, tls.X25519MLKEM768)
		}
	})

	t.Run("falls back to classical X25519 on a non-PQ TLS 1.3 server", func(t *testing.T) {
		t.Parallel()
		clientCfg := tlsconfig.Client()
		clientCfg.ServerName = "api.example.test"
		clientCfg.RootCAs = pool
		clientCfg.Time = func() time.Time { return testRefTime }

		serverCfg := &tls.Config{
			Certificates:     []tls.Certificate{cert},
			MinVersion:       tls.VersionTLS13,
			CurvePreferences: []tls.CurveID{tls.X25519},
		}

		state, err := handshakePipe(t, clientCfg, serverCfg)
		if err != nil {
			t.Fatalf("Handshake: %v", err)
		}
		if state.Version != tls.VersionTLS13 {
			t.Errorf("Version = 0x%x, want TLS 1.3 (0x%x)", state.Version, tls.VersionTLS13)
		}
		if state.CurveID != tls.X25519 {
			t.Errorf("CurveID = %v, want %v", state.CurveID, tls.X25519)
		}
	})

	t.Run("rejects TLS 1.2-only server", func(t *testing.T) {
		t.Parallel()
		clientCfg := tlsconfig.Client()
		clientCfg.ServerName = "api.example.test"
		clientCfg.RootCAs = pool
		clientCfg.Time = func() time.Time { return testRefTime }

		serverCfg := &tls.Config{
			Certificates: []tls.Certificate{cert},
			MinVersion:   tls.VersionTLS12,
			MaxVersion:   tls.VersionTLS12,
		}

		if _, err := handshakePipe(t, clientCfg, serverCfg); err == nil {
			t.Fatal("handshake succeeded against a TLS 1.2-only server; want error")
		}
	})
}
