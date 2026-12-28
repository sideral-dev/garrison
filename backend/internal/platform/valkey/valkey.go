// Package valkey opens the traced Valkey client and owns the key namespace.
package valkey

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/valkey-io/valkey-go"
	"github.com/valkey-io/valkey-go/valkeyotel"

	"github.com/sideral-dev/garrison/backend/internal/platform/tlsconfig"
)

// keyPrefix starts every key. The Valkey ACL user is limited to it.
const keyPrefix = "garrison:"

// Key builds a namespaced key: Key("session", id) is "garrison:session:<id>".
func Key(parts ...string) string {
	return keyPrefix + strings.Join(parts, ":")
}

func parseOptions(url string) (valkey.ClientOption, error) {
	opts, err := valkey.ParseURL(url)
	if err != nil {
		// The parse error can echo parts of the URL, so it is not wrapped.
		return valkey.ClientOption{}, errors.New("valkey: the connection URL is invalid")
	}
	opts.ClientName = "garrison-api"
	// Client-side caching is not used; without it no invalidation channel is needed.
	opts.DisableCache = true
	opts.Dialer.Timeout = 5 * time.Second
	opts.ConnWriteTimeout = 5 * time.Second
	tlsconfig.HardenClient(opts.TLSConfig)
	return opts, nil
}

// Open creates the client and verifies that Valkey answers. Call Close on the
// returned client when it is no longer used. The URL holds a password: never log it.
func Open(ctx context.Context, url string) (valkey.Client, error) {
	opts, err := parseOptions(url)
	if err != nil {
		return nil, err
	}

	client, err := valkeyotel.NewClient(opts)
	if err != nil {
		return nil, fmt.Errorf("valkey: not reachable: %w", err)
	}
	pingCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if err := Ping(pingCtx, client); err != nil {
		client.Close()
		return nil, fmt.Errorf("valkey: not reachable: %w", err)
	}
	return client, nil
}

// Ping checks that Valkey answers.
func Ping(ctx context.Context, client valkey.Client) error {
	return client.Do(ctx, client.B().Ping().Build()).Error()
}
