package testenv

import (
	"bytes"
	"fmt"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/testcontainers/testcontainers-go"
	tcvalkey "github.com/testcontainers/testcontainers-go/modules/valkey"
	valkeygo "github.com/valkey-io/valkey-go"

	"github.com/sideral-dev/garrison/backend/db"
	"github.com/sideral-dev/garrison/backend/internal/platform/valkey"
)

// ValkeyImage is the same image and digest as in compose.yaml.
const ValkeyImage = "docker.io/valkey/valkey:9.2.2@sha256:1789cb9924bde095461d6d1f4543deefa5929aaff7808a86f4b8f0f275a60b91"

// valkeyDatabases is how many logical databases the test server has. Every test takes
// one, so a test binary can hold that many tests that use Valkey.
const valkeyDatabases = 4096

// sharedValkey starts one container per test binary on first use and returns its
// address. Run removes the container when the tests of the package are done.
var sharedValkey = sync.OnceValues(startValkey)

var (
	nextValkeyDB atomic.Int64
	valkeyDBs    sync.Map
)

const testInspectorACL = "\nuser test_inspector on >test_inspector ~* resetchannels -@all +ping +hello +client|setinfo +client|setname +select +scan\n"

func startValkey() (string, error) {
	ctx, cancel := startContext()
	defer cancel()

	acl := make([]byte, 0, len(db.BootstrapValkeyACL)+len(testInspectorACL))
	acl = append(acl, db.BootstrapValkeyACL...)
	acl = append(acl, testInspectorACL...)

	container, err := tcvalkey.Run(ctx, ValkeyImage,
		testcontainers.WithFiles(testcontainers.ContainerFile{
			Reader:            bytes.NewReader(acl),
			ContainerFilePath: "/etc/valkey/users.acl",
			FileMode:          0o644,
		}),
		testcontainers.WithCmd("valkey-server",
			"--aclfile", "/etc/valkey/users.acl",
			"--save", "",
			"--appendonly", "no",
			"--databases", strconv.Itoa(valkeyDatabases),
		),
		selfDestruct("docker-entrypoint.sh"),
	)
	if container != nil {
		track(container)
	}
	if err != nil {
		return "", fmt.Errorf("testenv: valkey: start container (is docker or podman running?): %w", err)
	}

	host, err := container.Host(ctx)
	if err != nil {
		return "", fmt.Errorf("testenv: valkey: host: %w", err)
	}
	port, err := container.MappedPort(ctx, "6379/tcp")
	if err != nil {
		return "", fmt.Errorf("testenv: valkey: port: %w", err)
	}
	return host + ":" + port.Port(), nil
}

// Valkey returns a client on a logical database that only this test or benchmark uses.
//
// It connects as the restricted ACL user from db/bootstrap/valkey.acl, exactly as in
// production, so a command or key outside the allowed set fails in tests too.
func Valkey(tb testing.TB) valkeygo.Client {
	tb.Helper()
	if testing.Short() {
		tb.Skip("integration test: needs a container engine; skipped by -short")
	}
	requireRun(tb)

	addr, err := sharedValkey()
	if err != nil {
		tb.Fatal(err)
	}

	database := nextValkeyDB.Add(1)
	if database >= valkeyDatabases {
		tb.Fatalf("testenv: more than %d tests use Valkey in one package; raise valkeyDatabases", valkeyDatabases)
	}

	client, err := valkey.Open(tb.Context(), fmt.Sprintf("redis://garrison:garrison@%s/%d", addr, database))
	if err != nil {
		tb.Fatalf("testenv: valkey: %v", err)
	}
	valkeyDBs.Store(tb, database)
	tb.Cleanup(func() {
		valkeyDBs.Delete(tb)
		client.Close()
	})
	return client
}

// ValkeyKeys lists keys matching pattern in the logical database assigned to tb by
// Valkey. It connects as a test-only ACL user so the application user never needs SCAN.
func ValkeyKeys(tb testing.TB, pattern string) []string {
	tb.Helper()
	addr, err := sharedValkey()
	if err != nil {
		tb.Fatal(err)
	}
	rawDB, ok := valkeyDBs.Load(tb)
	if !ok {
		tb.Fatal("testenv: ValkeyKeys called before Valkey(t)")
	}
	database, ok := rawDB.(int64)
	if !ok {
		tb.Fatal("testenv: unexpected logical database entry")
	}

	inspector, err := valkey.Open(tb.Context(), fmt.Sprintf("redis://test_inspector:test_inspector@%s/%d", addr, database))
	if err != nil {
		tb.Fatalf("testenv: valkey inspector: %v", err)
	}
	defer inspector.Close()

	var (
		cursor uint64
		keys   []string
	)
	for {
		entry, err := inspector.Do(tb.Context(), inspector.B().Scan().Cursor(cursor).Match(pattern).Count(1000).Build()).AsScanEntry()
		if err != nil {
			tb.Fatalf("testenv: valkey scan: %v", err)
		}
		keys = append(keys, entry.Elements...)
		cursor = entry.Cursor
		if cursor == 0 {
			return keys
		}
	}
}
