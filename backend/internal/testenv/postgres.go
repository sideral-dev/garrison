// Package testenv starts the real services that integration tests run against.
// Nothing here is mocked: tests talk to Postgres and Valkey in containers.
//
// Tests that use it are skipped by `go test -short`.
package testenv

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"log/slog"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/testcontainers/testcontainers-go"
	tcpostgres "github.com/testcontainers/testcontainers-go/modules/postgres"

	"github.com/sideral-dev/garrison/backend/db"
	"github.com/sideral-dev/garrison/backend/internal/platform/postgres"
)

// PostgresImage is the same image and digest as in compose.yaml.
const PostgresImage = "docker.io/library/postgres:19.0@sha256:4ea94de574c17f0372722806c949757050fbb1cd7648410fe45d6bba275cc00e"

// templateDatabase is created by db/bootstrap/roles.sql and migrated once. Every test
// gets its own copy, which takes milliseconds.
const templateDatabase = "garrison"

type postgresServer struct {
	host string
	port string
}

func (s postgresServer) url(user, password, database string) string {
	return fmt.Sprintf("postgres://%s:%s@%s:%s/%s?sslmode=disable", user, password, s.host, s.port, database)
}

// sharedPostgres starts one container per test binary on first use and migrates the
// template database. Run removes the container when the tests of the package are done.
var sharedPostgres = sync.OnceValues(startPostgres)

func startPostgres() (postgresServer, error) {
	ctx, cancel := startContext()
	defer cancel()

	fail := func(step string, err error) (postgresServer, error) {
		return postgresServer{}, fmt.Errorf("testenv: postgres: %s: %w", step, err)
	}

	container, err := tcpostgres.Run(ctx, PostgresImage,
		tcpostgres.WithUsername("postgres"),
		tcpostgres.WithPassword("postgres"),
		tcpostgres.WithDatabase("postgres"),
		testcontainers.WithFiles(testcontainers.ContainerFile{
			Reader:            bytes.NewReader(db.BootstrapRoles),
			ContainerFilePath: "/docker-entrypoint-initdb.d/roles.sql",
			FileMode:          0o644,
		}),
		tcpostgres.BasicWaitStrategies(),
		selfDestruct("docker-entrypoint.sh"),
	)
	if container != nil {
		track(container)
	}
	if err != nil {
		return fail("start container (is docker or podman running?)", err)
	}

	host, err := container.Host(ctx)
	if err != nil {
		return fail("host", err)
	}
	port, err := container.MappedPort(ctx, "5432/tcp")
	if err != nil {
		return fail("port", err)
	}
	server := postgresServer{host: host, port: port.Port()}

	migrateURL := server.url("garrison_migrate", "garrison_migrate", templateDatabase)
	if _, err := postgres.Migrate(ctx, migrateURL, db.Migrations(), slog.New(slog.DiscardHandler)); err != nil {
		return fail("migrate", err)
	}
	return server, nil
}

// startedPostgres returns the shared server, starting it on first use. It skips the test
// under -short.
func startedPostgres(t *testing.T) postgresServer {
	t.Helper()
	if testing.Short() {
		t.Skip("integration test: needs a container engine; skipped by -short")
	}
	requireRun(t)

	server, err := sharedPostgres()
	if err != nil {
		t.Fatal(err)
	}
	return server
}

// Postgres returns a pool connected to a fresh, fully migrated database.
//
// The pool uses the application role, which cannot change the schema, exactly as in
// production. The database is private to the test and dropped when it ends.
func Postgres(t *testing.T) *pgxpool.Pool {
	t.Helper()
	server := startedPostgres(t)

	database := randomDatabaseName(t)
	adminExec(t, server, fmt.Sprintf("CREATE DATABASE %s TEMPLATE %s OWNER garrison_migrate", database, templateDatabase))
	t.Cleanup(func() {
		adminExec(t, server, fmt.Sprintf("DROP DATABASE IF EXISTS %s WITH (FORCE)", database))
	})

	pool, err := postgres.Open(t.Context(), postgres.Options{
		URL:             server.url("garrison_app", "garrison_app", database),
		MaxConns:        4,
		ApplicationName: "garrison-test",
	})
	if err != nil {
		t.Fatalf("testenv: open pool: %v", err)
	}
	t.Cleanup(pool.Close)
	return pool
}

// EmptyPostgresURL returns the migration role's URL of a fresh database with no tables,
// for tests of the migration runner itself. The database is dropped when the test ends.
func EmptyPostgresURL(t *testing.T) string {
	t.Helper()
	server := startedPostgres(t)

	database := randomDatabaseName(t)
	adminExec(t, server, fmt.Sprintf("CREATE DATABASE %s TEMPLATE template0 OWNER garrison_migrate", database))
	t.Cleanup(func() {
		adminExec(t, server, fmt.Sprintf("DROP DATABASE IF EXISTS %s WITH (FORCE)", database))
	})
	url := server.url("garrison_migrate", "garrison_migrate", database)
	conn, err := pgx.Connect(t.Context(), url)
	if err != nil {
		t.Fatalf("testenv: connect empty db: %v", err)
	}
	if _, err := conn.Exec(t.Context(), "CREATE SCHEMA migrations AUTHORIZATION garrison_migrate"); err != nil {
		if closeErr := conn.Close(t.Context()); closeErr != nil {
			t.Errorf("testenv: close empty db: %v", closeErr)
		}
		t.Fatalf("testenv: create migrations schema: %v", err)
	}
	if err := conn.Close(t.Context()); err != nil {
		t.Fatalf("testenv: close empty db: %v", err)
	}
	return url
}

func randomDatabaseName(t *testing.T) string {
	t.Helper()
	suffix := make([]byte, 8)
	if _, err := rand.Read(suffix); err != nil {
		t.Fatalf("testenv: random database name: %v", err)
	}
	return "test_" + hex.EncodeToString(suffix)
}

// adminExec runs one statement as the superuser. Creating a database from a template
// fails while anything is connected to the template, so concurrent callers take turns.
func adminExec(t *testing.T, server postgresServer, statement string) {
	t.Helper()
	adminMu.Lock()
	defer adminMu.Unlock()

	// t.Context() is already cancelled when cleanups run.
	ctx, cancel := context.WithTimeout(context.WithoutCancel(t.Context()), 30*time.Second)
	defer cancel()

	conn, err := pgx.Connect(ctx, server.url("postgres", "postgres", "postgres"))
	if err != nil {
		t.Fatalf("testenv: admin connect: %v", err)
	}
	defer func() {
		if err := conn.Close(ctx); err != nil {
			t.Errorf("testenv: admin close: %v", err)
		}
	}()
	if _, err := conn.Exec(ctx, statement); err != nil {
		t.Fatalf("testenv: %s: %v", statement, err)
	}
}

var adminMu sync.Mutex
