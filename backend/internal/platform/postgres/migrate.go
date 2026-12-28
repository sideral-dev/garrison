package postgres

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/stdlib"
	"github.com/pressly/goose/v3"
	"github.com/pressly/goose/v3/lock"
)

func parseMigrateConfig(url string) (*pgx.ConnConfig, error) {
	cfg, err := pgx.ParseConfig(url)
	if err != nil {
		// The parse error can echo parts of the URL, so it is not wrapped.
		return nil, errors.New("postgres: the migration connection URL is invalid")
	}
	cfg.ConnectTimeout = connectTimeout
	cfg.RuntimeParams["application_name"] = "garrison-migrate"
	// DDL waits for locks behind running queries and blocks everything queued after it.
	// Fail fast instead; the migration can be run again.
	cfg.RuntimeParams["lock_timeout"] = milliseconds(lockTimeout)
	// A migration that runs this long holds its locks this long. One that really needs
	// more time says so itself, with SET LOCAL statement_timeout.
	cfg.RuntimeParams["statement_timeout"] = milliseconds(migrationStatementTimeout)
	hardenTLS(&cfg.Config)
	return cfg, nil
}

// Migrate applies every pending migration in migrations and returns how many it applied.
//
// The URL must be the migration role's: it owns the schema. A Postgres advisory lock
// makes concurrent runs (two pods starting at once) wait for each other.
func Migrate(ctx context.Context, url string, migrations fs.FS, logger *slog.Logger) (int, error) {
	cfg, err := parseMigrateConfig(url)
	if err != nil {
		return 0, err
	}

	db := stdlib.OpenDB(*cfg)
	defer func() {
		if err := db.Close(); err != nil {
			logger.WarnContext(ctx, "closing the migration connection failed", slog.String("error", err.Error()))
		}
	}()
	pingCtx, cancel := context.WithTimeout(ctx, connectTimeout)
	defer cancel()
	if err := db.PingContext(pingCtx); err != nil {
		return 0, fmt.Errorf("postgres: not reachable: %w", err)
	}

	locker, err := lock.NewPostgresSessionLocker()
	if err != nil {
		return 0, fmt.Errorf("postgres: migration lock: %w", err)
	}
	provider, err := goose.NewProvider(goose.DialectPostgres, db, migrations,
		goose.WithTableName("migrations.goose_db_version"),
		goose.WithSessionLocker(locker),
		goose.WithDisableGlobalRegistry(true),
	)
	if err != nil {
		return 0, fmt.Errorf("postgres: load migrations: %w", err)
	}

	results, err := provider.Up(ctx)
	var failedFile string
	if partial, ok := errors.AsType[*goose.PartialError](err); ok {
		// Migrations before the failing one are committed and stay applied.
		results = partial.Applied
		if partial.Failed != nil {
			failedFile = partial.Failed.Source.Path
		}
	}
	for _, result := range results {
		logger.InfoContext(ctx, "migration applied",
			slog.String("file", result.Source.Path),
			slog.Float64("duration_ms", float64(result.Duration.Microseconds())/1000),
		)
	}
	if err != nil {
		if failedFile != "" {
			return len(results), fmt.Errorf("postgres: migrate %s: %w", failedFile, err)
		}
		return len(results), fmt.Errorf("postgres: migrate: %w", err)
	}
	return len(results), nil
}
