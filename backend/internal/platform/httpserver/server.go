// Package httpserver holds the HTTP plumbing shared by every feature: the server
// lifecycle, the middleware, request validation and the problem responses.
package httpserver

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"time"

	"golang.org/x/sync/errgroup"
)

// MaxHeaderBytes is how large the request line and the headers of one request may be
// together. net/http answers a larger request itself, with a plain-text 431 that no
// middleware can replace and the API contract does not know. So the limit is above what
// the contract lets a request line be: a parameter that is too long then reaches the
// validator and is refused like every other violation, as invalid_request. A test walks
// the spec, takes the longest request line of each operation (every character as four
// percent-encoded bytes, about 78 KiB today) plus room for the headers, and fails
// unless twice that fits. The limit is no larger than that needs: net/http's default is
// 1 MiB.
const MaxHeaderBytes = 256 << 10

// Options configures Run.
type Options struct {
	// Addr is the listen address.
	Addr string
	// Handler serves the requests.
	Handler http.Handler
	// Logger receives lifecycle messages and net/http's internal errors.
	Logger *slog.Logger
	// RequestTimeout is the per-request deadline; the write timeout derives from it.
	RequestTimeout time.Duration
	// ShutdownTimeout is how long in-flight requests get to finish.
	ShutdownTimeout time.Duration
	// OnShutdown runs when shutdown starts, before connections are drained.
	OnShutdown func()
	// Ready, when set, is called once the listener is open, with its address.
	Ready func(addr net.Addr)
}

func newServer(ctx context.Context, opts Options) *http.Server {
	// HTTP/2 without TLS (h2c) lets a gateway multiplex requests over few connections.
	protocols := new(http.Protocols)
	protocols.SetHTTP1(true)
	protocols.SetUnencryptedHTTP2(true)

	requestTimeout := max(opts.RequestTimeout, 15*time.Second)

	return &http.Server{
		Handler:   opts.Handler,
		Protocols: protocols,
		HTTP2: &http.HTTP2Config{
			MaxConcurrentStreams: 128,
			SendPingTimeout:      30 * time.Second,
			PingTimeout:          10 * time.Second,
			WriteByteTimeout:     15 * time.Second,
		},
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       requestTimeout,
		WriteTimeout:      requestTimeout + 5*time.Second,
		IdleTimeout:       2 * time.Minute,
		MaxHeaderBytes:    MaxHeaderBytes,
		ErrorLog:          slog.NewLogLogger(opts.Logger.Handler(), slog.LevelWarn),
		// Requests keep running during shutdown: their context is not the signal context.
		BaseContext: func(net.Listener) context.Context { return context.WithoutCancel(ctx) },
	}
}

// Run serves until ctx is cancelled, then drains in-flight requests.
// It returns nil after a clean shutdown.
func Run(ctx context.Context, opts Options) error {
	server := newServer(ctx, opts)

	var listenConfig net.ListenConfig
	listener, err := listenConfig.Listen(ctx, "tcp", opts.Addr)
	if err != nil {
		return fmt.Errorf("httpserver: listen: %w", err)
	}

	grp, grpCtx := errgroup.WithContext(ctx)
	grp.Go(func() error {
		err := server.Serve(listener)
		if err == nil {
			return errors.New("httpserver: serve stopped unexpectedly")
		}
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return fmt.Errorf("httpserver: serve: %w", err)
	})
	grp.Go(func() error {
		<-grpCtx.Done()
		if ctx.Err() == nil {
			// Serve failed on its own; nothing to shut down.
			return nil
		}
		opts.Logger.InfoContext(ctx, "http server shutting down")
		if opts.OnShutdown != nil {
			opts.OnShutdown()
		}
		shutdownCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), opts.ShutdownTimeout)
		defer cancel()
		if err := server.Shutdown(shutdownCtx); err != nil {
			return fmt.Errorf("httpserver: shutdown: %w", errors.Join(err, server.Close()))
		}
		return nil
	})

	opts.Logger.InfoContext(ctx, "http server listening", slog.String("addr", listener.Addr().String()))
	if opts.Ready != nil {
		opts.Ready(listener.Addr())
	}
	return grp.Wait()
}
