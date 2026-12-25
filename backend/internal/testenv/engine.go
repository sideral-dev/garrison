package testenv

import (
	"context"
	"fmt"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/moby/moby/api/types/container"
	"github.com/testcontainers/testcontainers-go"
	tclog "github.com/testcontainers/testcontainers-go/log"
)

// selfDestructSeconds is how long a test container lives at most. It is far longer than
// any test run and only matters when a test process is killed before it can clean up.
const selfDestructSeconds = "1800"

var (
	running   []testcontainers.Container
	runningMu sync.Mutex
	mainUsed  bool
)

// Run is the TestMain of every package that has integration tests:
//
//	func TestMain(m *testing.M) { testenv.Run(m) }
//
// It removes the containers the tests started. Cleanup is done here, by the test process
// itself, instead of by testcontainers' reaper: the reaper needs the engine socket mounted
// into a helper container, and where that socket lives differs between Docker, rootless
// Docker, Podman and the VMs they run in on macOS.
func Run(m *testing.M) {
	// Read by testcontainers when the first container starts.
	if _, set := os.LookupEnv("TESTCONTAINERS_RYUK_DISABLED"); !set { //nolint:forbidigo // test infrastructure, not service configuration
		if err := os.Setenv("TESTCONTAINERS_RYUK_DISABLED", "true"); err != nil { //nolint:forbidigo // test infrastructure, not service configuration
			fmt.Fprintf(os.Stderr, "testenv: %v\n", err)
			os.Exit(1)
		}
	}
	// Quiet on success: container start failures are reported by the test that needs them.
	tclog.SetDefault(tclog.NewNoopLogger())

	runningMu.Lock()
	mainUsed = true
	runningMu.Unlock()

	code := m.Run()
	terminateAll()
	os.Exit(code)
}

// requireRun fails the test when the package forgot to call Run from TestMain,
// because its containers would then never be removed.
func requireRun(tb testing.TB) {
	tb.Helper()
	runningMu.Lock()
	defer runningMu.Unlock()
	if !mainUsed {
		tb.Fatal("testenv: add `func TestMain(m *testing.M) { testenv.Run(m) }` to this test package")
	}
}

// track remembers a container so Run can remove it.
func track(c testcontainers.Container) {
	runningMu.Lock()
	defer runningMu.Unlock()
	running = append(running, c)
}

func terminateAll() {
	runningMu.Lock()
	defer runningMu.Unlock()
	for _, c := range running {
		if err := testcontainers.TerminateContainer(c, testcontainers.StopTimeout(time.Second)); err != nil {
			fmt.Fprintf(os.Stderr, "testenv: removing a test container failed: %v\n", err)
		}
	}
	running = nil
}

// selfDestruct makes a container remove itself after selfDestructSeconds, even when the
// test process was killed. entrypoint is the image's own entrypoint.
func selfDestruct(entrypoint ...string) testcontainers.CustomizeRequestOption {
	wrapped := append([]string{"timeout", selfDestructSeconds}, entrypoint...)
	return func(req *testcontainers.GenericContainerRequest) error {
		if err := testcontainers.WithEntrypoint(wrapped...)(req); err != nil {
			return err
		}
		return testcontainers.WithHostConfigModifier(func(hostConfig *container.HostConfig) {
			hostConfig.AutoRemove = true
		})(req)
	}
}

// startContext bounds how long starting a container may take.
func startContext() (context.Context, context.CancelFunc) {
	return context.WithTimeout(context.Background(), 2*time.Minute)
}
