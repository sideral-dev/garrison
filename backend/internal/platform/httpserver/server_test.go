package httpserver_test

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"go.uber.org/goleak"

	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
)

func TestRunServesAndDrainsOnShutdown(t *testing.T) {
	// Not parallel: goleak looks at every goroutine of the process.
	defer goleak.VerifyNone(t, goleak.IgnoreCurrent())

	inFlight := make(chan struct{})
	release := make(chan struct{})
	released := false
	defer func() {
		if !released {
			close(release)
		}
	}()
	mux := http.NewServeMux()
	mux.HandleFunc("GET /fast", func(w http.ResponseWriter, _ *http.Request) {
		if _, err := w.Write([]byte("ok")); err != nil {
			t.Errorf("write /fast: %v", err)
		}
	})
	mux.HandleFunc("GET /slow", func(w http.ResponseWriter, r *http.Request) {
		close(inFlight)
		<-release
		// The request context must survive the shutdown signal.
		if r.Context().Err() != nil {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		if _, err := w.Write([]byte("finished")); err != nil {
			t.Errorf("write /slow: %v", err)
		}
	})

	ctx, stop := context.WithCancel(t.Context())
	defer stop()
	ready := make(chan net.Addr, 1)
	var drained atomic.Bool
	runDone := make(chan struct{})
	var runErr error
	var runWG sync.WaitGroup
	runWG.Go(func() {
		defer close(runDone)
		runErr = httpserver.Run(ctx, httpserver.Options{
			Addr:            "127.0.0.1:0",
			Handler:         mux,
			Logger:          discardLogger(),
			RequestTimeout:  5 * time.Second,
			ShutdownTimeout: 5 * time.Second,
			OnShutdown:      func() { drained.Store(true) },
			Ready:           func(addr net.Addr) { ready <- addr },
		})
	})

	base := "http://" + (<-ready).String()
	client := &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{DisableKeepAlives: true}}
	get := func(path string) (int, string) {
		request, err := http.NewRequestWithContext(t.Context(), http.MethodGet, base+path, http.NoBody)
		if err != nil {
			t.Errorf("build request: %v", err)
			return 0, ""
		}
		response, err := client.Do(request)
		if err != nil {
			t.Errorf("GET %s: %v", path, err)
			return 0, ""
		}
		body, err := io.ReadAll(response.Body)
		if err = errors.Join(err, response.Body.Close()); err != nil {
			t.Errorf("GET %s: read: %v", path, err)
		}
		return response.StatusCode, string(body)
	}

	if status, body := get("/fast"); status != http.StatusOK || body != "ok" {
		t.Fatalf("GET /fast = %d %q", status, body)
	}

	var slowBody string
	var slowWG sync.WaitGroup
	slowWG.Go(func() {
		_, slowBody = get("/slow")
	})
	<-inFlight

	stop() // SIGTERM
	select {
	case <-runDone:
		t.Fatalf("Run returned (%v) while a request was still in flight", runErr)
	case <-time.After(200 * time.Millisecond): // real time, to show that Run is still blocked
	}
	if !drained.Load() {
		t.Error("OnShutdown must run when shutdown starts")
	}

	released = true
	close(release)
	slowWG.Wait()
	if slowBody != "finished" {
		t.Errorf("the in-flight request got %q, want it to finish normally", slowBody)
	}
	runWG.Wait()
	if runErr != nil {
		t.Errorf("Run = %v, want nil after a clean shutdown", runErr)
	}
}

func TestRunFailsWhenTheAddressIsTaken(t *testing.T) {
	var listenConfig net.ListenConfig
	taken, err := listenConfig.Listen(t.Context(), "tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	t.Cleanup(func() {
		if err := taken.Close(); err != nil {
			t.Errorf("close listener: %v", err)
		}
	})

	err = httpserver.Run(t.Context(), httpserver.Options{
		Addr:            taken.Addr().String(),
		Handler:         http.NotFoundHandler(),
		Logger:          discardLogger(),
		RequestTimeout:  time.Second,
		ShutdownTimeout: time.Second,
	})
	if err == nil {
		t.Fatal("Run must fail when it cannot listen")
	}
}

func TestRunGivesUpOnRequestsThatOutliveTheShutdownTimeout(t *testing.T) {
	stuck := make(chan struct{})
	defer close(stuck)
	started := make(chan struct{})
	handler := http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
		close(started)
		<-stuck
	})

	ctx, stop := context.WithCancel(t.Context())
	defer stop()
	ready := make(chan net.Addr, 1)
	runDone := make(chan struct{})
	var runErr error
	var runWG sync.WaitGroup
	runWG.Go(func() {
		defer close(runDone)
		runErr = httpserver.Run(ctx, httpserver.Options{
			Addr:            "127.0.0.1:0",
			Handler:         handler,
			Logger:          discardLogger(),
			RequestTimeout:  time.Minute,
			ShutdownTimeout: 100 * time.Millisecond,
			Ready:           func(addr net.Addr) { ready <- addr },
		})
	})

	var addr string
	select {
	case a := <-ready:
		addr = a.String()
	case <-runDone:
		t.Fatalf("Run exited before Ready: %v", runErr)
	}

	var reqErr error
	var reqWG sync.WaitGroup
	reqWG.Go(func() {
		request, err := http.NewRequestWithContext(t.Context(), http.MethodGet, "http://"+addr+"/", http.NoBody)
		if err != nil {
			reqErr = err
			return
		}
		client := &http.Client{Transport: &http.Transport{DisableKeepAlives: true}}
		response, err := client.Do(request)
		if err == nil {
			err = response.Body.Close()
		}
		reqErr = err
	})
	<-started

	stop()
	runWG.Wait()
	if runErr == nil {
		t.Error("Run must report that the shutdown timed out")
	}
	reqWG.Wait()
	if reqErr == nil {
		t.Error("the stuck request must be cut off when the shutdown times out")
	}
}
