package postgres_test

import (
	"bytes"
	"io/fs"
	"log/slog"
	"strings"
	"sync"
	"testing"
	"testing/fstest"

	"github.com/jackc/pgx/v5"

	"github.com/sideral-dev/garrison/backend/db"
	"github.com/sideral-dev/garrison/backend/internal/platform/postgres"
	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

func TestMain(m *testing.M) { testenv.Run(m) }

func discardLogger() *slog.Logger { return slog.New(slog.DiscardHandler) }

func TestMigrateIsIdempotent(t *testing.T) {
	t.Parallel()
	url := testenv.EmptyPostgresURL(t)

	var logged bytes.Buffer
	applied, err := postgres.Migrate(t.Context(), url, db.Migrations(), slog.New(slog.NewJSONHandler(&logged, nil)))
	if err != nil {
		t.Fatalf("first Migrate: %v", err)
	}
	if applied == 0 {
		t.Fatal("the first run must apply at least one migration")
	}
	if got := strings.Count(logged.String(), "migration applied"); got != applied {
		t.Errorf("logged %d migrations, applied %d", got, applied)
	}

	again, err := postgres.Migrate(t.Context(), url, db.Migrations(), discardLogger())
	if err != nil || again != 0 {
		t.Errorf("second Migrate = %d, %v; want 0, nil", again, err)
	}

	conn, err := pgx.Connect(t.Context(), url)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer func() {
		if err := conn.Close(t.Context()); err != nil {
			t.Errorf("close: %v", err)
		}
	}()
	var tables int
	err = conn.QueryRow(t.Context(),
		"SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public' AND table_name IN ('users', 'oidc_identities')",
	).Scan(&tables)
	if err != nil || tables != 2 {
		t.Errorf("found %d of the 2 expected tables (%v)", tables, err)
	}
}

func TestMigrateConcurrentRunsTakeTurns(t *testing.T) {
	t.Parallel()
	url := testenv.EmptyPostgresURL(t)

	// Two pods starting at once both run the migration job.
	const runners = 4
	var (
		wg      sync.WaitGroup
		mu      sync.Mutex
		total   int
		failure error
	)
	for range runners {
		wg.Go(func() {
			applied, err := postgres.Migrate(t.Context(), url, db.Migrations(), discardLogger())
			mu.Lock()
			defer mu.Unlock()
			total += applied
			if err != nil {
				failure = err
			}
		})
	}
	wg.Wait()

	if failure != nil {
		t.Fatalf("a concurrent Migrate failed: %v", failure)
	}
	files, err := fs.Glob(db.Migrations(), "*.sql")
	if err != nil {
		t.Fatalf("list migrations: %v", err)
	}
	if total != len(files) {
		t.Errorf("the runners applied %d migrations in total, want each of the %d applied exactly once", total, len(files))
	}
}

func TestMigrateStopsOnABrokenMigration(t *testing.T) {
	t.Parallel()
	url := testenv.EmptyPostgresURL(t)

	broken := fstest.MapFS{
		"00001_ok.sql":     {Data: []byte("-- +goose Up\nCREATE TABLE ok (id int);\n")},
		"00002_broken.sql": {Data: []byte("-- +goose Up\nCREATE TABLE broken (id nonexistent_type);\n")},
	}
	applied, err := postgres.Migrate(t.Context(), url, broken, discardLogger())
	if err == nil {
		t.Fatal("a broken migration must fail the run")
	}
	if applied < 1 {
		t.Errorf("applied = %d, want the first migration to be reported", applied)
	}
}

func TestMigrationsRunWithLockAndStatementTimeouts(t *testing.T) {
	t.Parallel()
	url := testenv.EmptyPostgresURL(t)

	// The migration linter is told that the runner sets these; this proves it.
	recorder := fstest.MapFS{
		"00001_settings.sql": {Data: []byte(`-- +goose Up
CREATE TABLE migration_settings AS
SELECT current_setting('lock_timeout') AS lock_timeout,
       current_setting('statement_timeout') AS statement_timeout;
`)},
	}
	if _, err := postgres.Migrate(t.Context(), url, recorder, discardLogger()); err != nil {
		t.Fatalf("Migrate: %v", err)
	}

	conn, err := pgx.Connect(t.Context(), url)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer func() {
		if err := conn.Close(t.Context()); err != nil {
			t.Errorf("close: %v", err)
		}
	}()
	var lockTimeout, statementTimeout string
	err = conn.QueryRow(t.Context(), "SELECT lock_timeout, statement_timeout FROM migration_settings").Scan(&lockTimeout, &statementTimeout)
	if err != nil {
		t.Fatalf("read settings: %v", err)
	}
	if lockTimeout != "5s" || statementTimeout != "1min" {
		t.Errorf("migrations ran with lock_timeout=%s statement_timeout=%s, want 5s and 1min", lockTimeout, statementTimeout)
	}
}

func TestErrorsNeverContainThePassword(t *testing.T) {
	t.Parallel()

	const password = "s3cr3t-database-password"
	invalid := "postgres://user:" + password + "@host:notaport/db"
	unreachable := "postgres://user:" + password + "@127.0.0.1:1/db?sslmode=disable&connect_timeout=1"

	_, err := postgres.Open(t.Context(), postgres.Options{URL: invalid, MaxConns: 1})
	if err == nil || strings.Contains(err.Error(), password) {
		t.Errorf("Open with an invalid URL: %v", err)
	}
	_, err = postgres.Migrate(t.Context(), invalid, db.Migrations(), discardLogger())
	if err == nil || strings.Contains(err.Error(), password) {
		t.Errorf("Migrate with an invalid URL: %v", err)
	}
	_, err = postgres.Open(t.Context(), postgres.Options{URL: unreachable, MaxConns: 1})
	if err == nil || strings.Contains(err.Error(), password) {
		t.Errorf("Open on an unreachable server: %v", err)
	}
	_, err = postgres.Migrate(t.Context(), unreachable, db.Migrations(), discardLogger())
	if err == nil || strings.Contains(err.Error(), password) {
		t.Errorf("Migrate on an unreachable server: %v", err)
	}
}

func TestOpenAppliesServerSideLimits(t *testing.T) {
	t.Parallel()
	pool := testenv.Postgres(t)

	for setting, want := range map[string]string{
		"statement_timeout":                   "10s",
		"lock_timeout":                        "5s",
		"idle_in_transaction_session_timeout": "15s",
		"TimeZone":                            "UTC",
		"application_name":                    "garrison-test",
	} {
		var got string
		if err := pool.QueryRow(t.Context(), "SELECT current_setting($1)", setting).Scan(&got); err != nil {
			t.Errorf("read %s: %v", setting, err)
			continue
		}
		if got != want {
			t.Errorf("%s = %q, want %q", setting, got, want)
		}
	}
}
