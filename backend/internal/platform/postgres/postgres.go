// Package postgres opens the traced connection pool.
package postgres

import (
	"context"
	"errors"
	"fmt"
	"strconv"
	"time"

	"github.com/exaring/otelpgx"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/sideral-dev/garrison/backend/internal/platform/tlsconfig"
)

// Server-side limits applied to every connection of the application role.
const (
	statementTimeout         = 10 * time.Second
	lockTimeout              = 5 * time.Second
	idleInTransactionTimeout = 15 * time.Second
	connectTimeout           = 5 * time.Second
)

// migrationStatementTimeout bounds one statement of a migration.
const migrationStatementTimeout = time.Minute

// Options configures Open.
type Options struct {
	// URL is the Postgres connection URL. It holds a password: never log it.
	URL string
	// MaxConns is the upper bound of the pool.
	MaxConns int32
	// ApplicationName shows up in pg_stat_activity.
	ApplicationName string
}

func parsePoolConfig(opts Options) (*pgxpool.Config, error) {
	cfg, err := pgxpool.ParseConfig(opts.URL)
	if err != nil {
		// The parse error can echo parts of the URL, so it is not wrapped.
		return nil, errors.New("postgres: the connection URL is invalid")
	}

	cfg.MaxConns = opts.MaxConns
	cfg.MaxConnLifetime = 30 * time.Minute
	cfg.MaxConnLifetimeJitter = 5 * time.Minute
	cfg.MaxConnIdleTime = 5 * time.Minute
	cfg.ConnConfig.ConnectTimeout = connectTimeout
	cfg.ConnConfig.RuntimeParams["application_name"] = opts.ApplicationName
	cfg.ConnConfig.RuntimeParams["timezone"] = "UTC"
	cfg.ConnConfig.RuntimeParams["statement_timeout"] = milliseconds(statementTimeout)
	cfg.ConnConfig.RuntimeParams["lock_timeout"] = milliseconds(lockTimeout)
	cfg.ConnConfig.RuntimeParams["idle_in_transaction_session_timeout"] = milliseconds(idleInTransactionTimeout)
	// Statements are recorded on spans; their arguments never are.
	cfg.ConnConfig.Tracer = otelpgx.NewTracer()
	hardenTLS(&cfg.ConnConfig.Config)
	return cfg, nil
}

func hardenTLS(cfg *pgconn.Config) {
	tlsconfig.HardenClient(cfg.TLSConfig)
	for _, fallback := range cfg.Fallbacks {
		if fallback != nil {
			tlsconfig.HardenClient(fallback.TLSConfig)
		}
	}
}

// Open creates the pool and verifies that Postgres answers. Call Close on the
// returned pool when it is no longer used. Queries are traced and pool statistics
// are exported as metrics.
func Open(ctx context.Context, opts Options) (*pgxpool.Pool, error) {
	cfg, err := parsePoolConfig(opts)
	if err != nil {
		return nil, err
	}

	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, fmt.Errorf("postgres: create pool: %w", err)
	}
	if err := otelpgx.RecordStats(pool); err != nil {
		pool.Close()
		return nil, fmt.Errorf("postgres: pool metrics: %w", err)
	}

	pingCtx, cancel := context.WithTimeout(ctx, connectTimeout)
	defer cancel()
	if err := pool.Ping(pingCtx); err != nil {
		pool.Close()
		return nil, fmt.Errorf("postgres: not reachable: %w", err)
	}
	return pool, nil
}

func milliseconds(d time.Duration) string {
	return strconv.FormatInt(d.Milliseconds(), 10)
}
