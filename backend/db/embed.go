// Package db embeds the SQL that the binary and the tests need at run time.
package db

import (
	"embed"
	"io/fs"
)

//go:embed migrations/*.sql
var migrations embed.FS

// Migrations returns the goose migration files.
func Migrations() fs.FS {
	sub, err := fs.Sub(migrations, "migrations")
	if err != nil {
		// Unreachable: the directory is embedded above.
		panic(err)
	}
	return sub
}

// BootstrapRoles is the SQL that creates the database and its two roles on a new
// Postgres. The compose stack mounts the same file; integration tests load it from here.
//
//go:embed bootstrap/roles.sql
var BootstrapRoles []byte

// BootstrapValkeyACL is the Valkey ACL file: one user, limited to the garrison: key prefix.
// The compose stack mounts the same file; integration tests load it from here.
//
//go:embed bootstrap/valkey.acl
var BootstrapValkeyACL []byte
