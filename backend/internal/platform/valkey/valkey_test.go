package valkey_test

import (
	"net"
	"strings"
	"testing"

	"github.com/sideral-dev/garrison/backend/internal/platform/valkey"
)

func TestKey(t *testing.T) {
	t.Parallel()

	if got := valkey.Key("session", "abc"); got != "garrison:session:abc" {
		t.Errorf("Key = %q, want garrison:session:abc", got)
	}
}

func TestOpenRedactsCredentialsOnFailure(t *testing.T) {
	t.Parallel()

	const password = "super-secret-valkey-pass"

	// Invalid URL syntax must never echo the password.
	if _, err := valkey.Open(t.Context(), "://user:"+password+"@bad host"); err == nil {
		t.Fatal("Open accepted an invalid URL")
	} else if strings.Contains(err.Error(), password) {
		t.Errorf("invalid URL error leaks password: %v", err)
	}

	// Open and immediately close a local listener so the port refuses connections immediately.
	var lc net.ListenConfig
	ln, err := lc.Listen(t.Context(), "tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	addr := ln.Addr().String()
	if err := ln.Close(); err != nil {
		t.Fatalf("close listener: %v", err)
	}

	if _, err := valkey.Open(t.Context(), "redis://app:"+password+"@"+addr+"/0"); err == nil {
		t.Fatal("Open succeeded against a closed port")
	} else if strings.Contains(err.Error(), password) {
		t.Errorf("unreachable error leaks password: %v", err)
	}
}
