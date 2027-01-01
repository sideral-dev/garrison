package app_test

import (
	"go/ast"
	"go/build"
	"go/parser"
	"go/token"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"

	"github.com/google/go-cmp/cmp"
)

func repoRoot(t *testing.T) string {
	t.Helper()
	// backend/internal/app -> repo root is 3 levels up.
	root, err := filepath.Abs(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatalf("resolve repo root: %v", err)
	}
	return root
}

// walkBackendGo visits every non-generated, non-test Go file under backend/cmd and backend/internal.
func walkBackendGo(t *testing.T, fn func(relPath, source string, file *ast.File)) {
	t.Helper()
	backendDir := filepath.Join(repoRoot(t), "backend")
	fset := token.NewFileSet()
	for _, sub := range []string{"cmd", "internal"} {
		root := filepath.Join(backendDir, sub)
		err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, walkErr error) error {
			if walkErr != nil {
				return walkErr
			}
			rel, err := filepath.Rel(backendDir, path)
			if err != nil {
				return err
			}
			rel = filepath.ToSlash(rel)
			if entry.IsDir() {
				if rel == "internal/gen" || rel == "internal/testenv" {
					return filepath.SkipDir
				}
				return nil
			}
			if !strings.HasSuffix(rel, ".go") || strings.HasSuffix(rel, "_test.go") {
				return nil
			}
			raw, err := os.ReadFile(path)
			if err != nil {
				return err
			}
			parsed, err := parser.ParseFile(fset, path, raw, 0)
			if err != nil {
				return err
			}
			fn(rel, string(raw), parsed)
			return nil
		})
		if err != nil {
			t.Fatalf("walk %s: %v", sub, err)
		}
	}
}

// Rule (backend/AGENTS.md): Every Valkey ACL file carries the same minimal command allowlist
// for `user garrison` and never uses `+@all`, `~*`, or `&*`.
func TestValkeyACLsMatchAndHaveNoWildcards(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	files := []string{
		filepath.Join(root, "backend", "db", "bootstrap", "valkey.acl"),
		filepath.Join(root, "deploy", "k8s", "valkey", "secret.example.yaml"),
		filepath.Join(root, "scripts", "k8s-smoke.sh"),
	}
	garrisonRule := regexp.MustCompile(`user garrison on \S+ (.+)`)
	var baseline string
	for _, path := range files {
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatalf("read %s: %v", path, err)
		}
		text := string(raw)
		if !strings.Contains(text, "user probe on nopass -@all +ping") {
			t.Errorf("%s: Valkey ACL must define `user probe on nopass -@all +ping`", path)
		}
		match := garrisonRule.FindStringSubmatch(text)
		if match == nil {
			t.Fatalf("%s: missing `user garrison on ...` ACL line", path)
		}
		perms := strings.TrimSpace(match[1])
		for _, forbidden := range []string{"+@all", "~*", "&*", "+scan", "+mget"} {
			if strings.Contains(perms, forbidden) {
				t.Errorf("%s: Valkey ACL must not contain forbidden permission %q: %s", path, forbidden, perms)
			}
		}
		if !strings.Contains(perms, "resetchannels -@all") {
			t.Errorf("%s: Valkey ACL must start from `resetchannels -@all`: %s", path, perms)
		}
		if baseline == "" {
			baseline = perms
		} else if perms != baseline {
			t.Errorf("%s: Valkey ACL drifted from valkey.acl:\n got: %s\nwant: %s", path, perms, baseline)
		}
	}
}

var usersTableRef = regexp.MustCompile(`\b(?:from|join|update|delete\s+from)\s+(?:public\.)?users\b`)

func queryTouchesUsers(sql string) bool {
	return usersTableRef.MatchString(strings.ToLower(sql))
}

func TestQueryTouchesUsers(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name string
		sql  string
		want bool
	}{
		{name: "select from users", sql: "SELECT * FROM users WHERE id = $1", want: true},
		{name: "join users", sql: "SELECT * FROM oidc_identities JOIN users ON users.id = oidc_identities.user_id", want: true},
		{name: "insert select from users", sql: "INSERT INTO audit (id) SELECT id FROM public.users", want: true},
		{name: "update users", sql: "UPDATE users SET display_name = $1 WHERE id = $2", want: true},
		{name: "delete from users", sql: "DELETE FROM users WHERE id = $1", want: true},
		{name: "unrelated table", sql: "SELECT * FROM oidc_identities WHERE issuer = $1", want: false},
		{name: "substring table name", sql: "SELECT * FROM users_audit WHERE id = $1", want: false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			if got := queryTouchesUsers(tt.sql); got != tt.want {
				t.Errorf("queryTouchesUsers(%q) = %v, want %v", tt.sql, got, tt.want)
			}
		})
	}
}

// Rule (backend/AGENTS.md): Authenticated Postgres queries on `users` must enforce
// `disabled_at IS NULL` in SQL unless the caller explicitly checks `Disabled` in Go.
func TestSQLQueriesFilterDisabledUsers(t *testing.T) {
	t.Parallel()
	// Queries whose Go callers explicitly inspect User.Disabled (or that do not act on a signed-in user).
	allowCheckedInGo := []string{
		"HasAnyUsers",
		"LockBootstrapAdmin",
		"CreateUser",
		"GetUser",
		"GetUserByUsername",
		"GetUserByOIDCIdentity",
		"UpdateUserProfile",
		"SetUserPasswordHash",
		"CreateOIDCIdentity",
		"TouchOIDCIdentity",
	}
	queriesDir := filepath.Join(repoRoot(t), "backend", "db", "queries")
	entries, err := os.ReadDir(queriesDir)
	if err != nil {
		t.Fatalf("read queries dir: %v", err)
	}
	nameRe := regexp.MustCompile(`^--\s*name:\s*(\S+)`)
	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".sql") {
			continue
		}
		raw, err := os.ReadFile(filepath.Join(queriesDir, entry.Name()))
		if err != nil {
			t.Fatalf("read %s: %v", entry.Name(), err)
		}
		blocks := strings.Split(string(raw), "-- name:")
		for _, block := range blocks[1:] {
			full := "-- name:" + block
			match := nameRe.FindStringSubmatch(full)
			if match == nil {
				continue
			}
			name := match[1]
			lower := strings.ToLower(full)
			if !queryTouchesUsers(full) || slices.Contains(allowCheckedInGo, name) {
				continue
			}
			if !strings.Contains(lower, "disabled_at is null") {
				t.Errorf("%s (%s): query touching `users` must filter `disabled_at IS NULL` (or be reviewed in architecture_test.go)", entry.Name(), name)
			}
		}
	}
}

// The vet driver resolves these types in compiled packages. Keep the syntax
// fallback for files excluded by build constraints on this host.
func excludedFromBuild(t *testing.T, rel string) bool {
	t.Helper()
	dir, file := filepath.Split(filepath.Join(repoRoot(t), "backend", rel))
	matches, err := build.Default.MatchFile(dir, file)
	if err != nil {
		t.Fatalf("match build constraints for %s: %v", rel, err)
	}
	return !matches
}

// Rule (backend/AGENTS.md): Outbound HTTP clients must be built only in approved
// constructors with explicit Timeout or Transport configuration — never bare `http.Client{}`.
func TestNoBareHTTPClients(t *testing.T) {
	t.Parallel()
	allowed := []string{
		"internal/platform/httpserver/probe.go",
		"internal/feature/auth/oidc.go",
		"internal/feature/diagnostics/forward.go",
	}
	walkBackendGo(t, func(relPath, _ string, file *ast.File) {
		if !excludedFromBuild(t, relPath) {
			return
		}
		ast.Inspect(file, func(node ast.Node) bool {
			lit, ok := node.(*ast.CompositeLit)
			if !ok {
				return true
			}
			sel, ok := lit.Type.(*ast.SelectorExpr)
			if !ok {
				return true
			}
			ident, ok := sel.X.(*ast.Ident)
			if !ok || ident.Name != "http" || sel.Sel.Name != "Client" {
				return true
			}
			if !slices.Contains(allowed, relPath) {
				t.Errorf("%s: construct outbound http.Client only in an approved client helper, not directly", relPath)
				return false
			}
			if len(lit.Elts) == 0 {
				t.Errorf("%s: bare http.Client{} is forbidden; configure Timeout, Transport, and CheckRedirect explicitly", relPath)
				return true
			}
			var fields []string
			for _, elt := range lit.Elts {
				kv, ok := elt.(*ast.KeyValueExpr)
				if !ok {
					continue
				}
				if key, ok := kv.Key.(*ast.Ident); ok {
					fields = append(fields, key.Name)
				}
			}
			for _, required := range []string{"Timeout", "Transport", "CheckRedirect"} {
				if !slices.Contains(fields, required) {
					t.Errorf("%s: http.Client literal must explicitly set %s", relPath, required)
				}
			}
			return true
		})
	})
}

// Rule (backend/AGENTS.md): Postgres unique-violation handling (SQLSTATE 23505) must check
// pgErr.ConstraintName so unrelated unique constraints are never misclassified.
func TestUniqueViolationChecksConstraintName(t *testing.T) {
	t.Parallel()
	walkBackendGo(t, func(relPath, source string, _ *ast.File) {
		if strings.Contains(source, `"23505"`) && !strings.Contains(source, "ConstraintName") {
			t.Errorf("%s: checks SQLSTATE 23505 without inspecting pgErr.ConstraintName", relPath)
		}
	})
}

// walkBackendAllGo visits every non-generated Go file (including tests and testenv)
// under backend/cmd and backend/internal.
func walkBackendAllGo(t *testing.T, fn func(relPath, source string, file *ast.File)) {
	t.Helper()
	backendDir := filepath.Join(repoRoot(t), "backend")
	fset := token.NewFileSet()
	for _, sub := range []string{"cmd", "internal"} {
		root := filepath.Join(backendDir, sub)
		err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, walkErr error) error {
			if walkErr != nil {
				return walkErr
			}
			rel, err := filepath.Rel(backendDir, path)
			if err != nil {
				return err
			}
			rel = filepath.ToSlash(rel)
			if entry.IsDir() {
				if rel == "internal/gen" {
					return filepath.SkipDir
				}
				return nil
			}
			if !strings.HasSuffix(rel, ".go") {
				return nil
			}
			raw, err := os.ReadFile(path)
			if err != nil {
				return err
			}
			parsed, err := parser.ParseFile(fset, path, raw, 0)
			if err != nil {
				return err
			}
			fn(rel, string(raw), parsed)
			return nil
		})
		if err != nil {
			t.Fatalf("walk %s: %v", sub, err)
		}
	}
}

// Rule (backend/AGENTS.md): Hand-written Go files never use underscores in local import
// aliases (Google Go Style Decisions: #underscores / #import-renaming).
func TestNoUnderscoreImportAliases(t *testing.T) {
	t.Parallel()
	walkBackendAllGo(t, func(relPath, _ string, file *ast.File) {
		for _, imp := range file.Imports {
			if imp.Name == nil {
				continue
			}
			alias := imp.Name.Name
			if alias != "_" && strings.Contains(alias, "_") {
				t.Errorf("%s: import alias %q must not contain underscores", relPath, alias)
			}
		}
	})
}

// Rule (backend/AGENTS.md): Avoid manual error-channel wrangling (make(chan error...));
// coordinate concurrent work with golang.org/x/sync/errgroup or sync.WaitGroup instead.
func TestNoManualErrorChannels(t *testing.T) {
	t.Parallel()
	walkBackendAllGo(t, func(relPath, _ string, file *ast.File) {
		ast.Inspect(file, func(node ast.Node) bool {
			call, ok := node.(*ast.CallExpr)
			if !ok || len(call.Args) == 0 {
				return true
			}
			fun, ok := call.Fun.(*ast.Ident)
			if !ok || fun.Name != "make" {
				return true
			}
			ch, ok := call.Args[0].(*ast.ChanType)
			if !ok {
				return true
			}
			elem, ok := ch.Value.(*ast.Ident)
			if ok && elem.Name == "error" {
				t.Errorf("%s: avoid manual make(chan error); use errgroup.Group or sync.WaitGroup instead", relPath)
			}
			return true
		})
	})
}

// Rule (backend/AGENTS.md): OS socket deadlines (SetWriteDeadline / SetReadDeadline) compare
// against the kernel wall clock and must never derive from an injected fake clock.Clock.
func TestSocketDeadlinesUseSystemClock(t *testing.T) {
	t.Parallel()
	deadlineCall := regexp.MustCompile(`Set(?:Read|Write)Deadline\(([^)]+)\)`)
	walkBackendGo(t, func(relPath, source string, _ *ast.File) {
		for _, match := range deadlineCall.FindAllStringSubmatch(source, -1) {
			arg := strings.TrimSpace(match[1])
			if arg == "time.Time{}" || strings.HasPrefix(arg, "clock.System{}") {
				continue
			}
			t.Errorf("%s: %s must use clock.System{} or time.Time{}, not an injected domain clock", relPath, match[0])
		}
	})
}

// Rule (backend/AGENTS.md): Multi-key or read-modify-write Valkey invariants in feature
// packages run atomically in Lua rather than pipelined DoMulti calls.
func TestNoValkeyDoMultiInFeatures(t *testing.T) {
	t.Parallel()
	walkBackendGo(t, func(relPath, _ string, file *ast.File) {
		if !strings.HasPrefix(relPath, "internal/feature/") {
			return
		}
		ast.Inspect(file, func(node ast.Node) bool {
			call, ok := node.(*ast.CallExpr)
			if !ok {
				return true
			}
			sel, ok := call.Fun.(*ast.SelectorExpr)
			if ok && sel.Sel.Name == "DoMulti" {
				t.Errorf("%s: DoMulti is forbidden in feature packages; run multi-key Valkey invariants atomically in Lua", relPath)
			}
			return true
		})
	})
}

var sessionSecurityMutationRe = regexp.MustCompile(`(?i)update\s+(?:public\.)?users\b[\s\S]*\bset\b[\s\S]*\b(disabled_at|role|password_hash)\s*=`)

func queryMutatesSessionSecurity(sql string) bool {
	return sessionSecurityMutationRe.MatchString(sql)
}

func TestQueryMutatesSessionSecurity(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name string
		sql  string
		want bool
	}{
		{name: "disable user", sql: "UPDATE users SET disabled_at = @now WHERE id = @id", want: true},
		{name: "change role", sql: "UPDATE public.users SET role = @role, updated_at = @now WHERE id = @id", want: true},
		{name: "change password hash", sql: "UPDATE users SET password_hash = @hash WHERE id = @id", want: true},
		{name: "update display name", sql: "UPDATE users SET display_name = @name WHERE id = @id", want: false},
		{name: "update diagnostics opt in", sql: "UPDATE users SET diagnostics_opt_in = @opt WHERE id = @id", want: false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			if got := queryMutatesSessionSecurity(tt.sql); got != tt.want {
				t.Errorf("queryMutatesSessionSecurity(%q) = %v, want %v", tt.sql, got, tt.want)
			}
		})
	}
}

// Rule (backend/AGENTS.md): Disabling an account, changing its role, or changing its
// password must call auth.Sessions.RevokeAll(userID) and be tested to end active sessions.
func TestAccountMutationsRevokeSessions(t *testing.T) {
	t.Parallel()
	// Reviewed exceptions that do not require ending the caller's existing sessions.
	allowSQL := []string{
		// Transparent argon2id rehash during successful password login.
		"SetUserPasswordHash",
	}
	queriesDir := filepath.Join(repoRoot(t), "backend", "db", "queries")
	entries, err := os.ReadDir(queriesDir)
	if err != nil {
		t.Fatalf("read queries dir: %v", err)
	}
	nameRe := regexp.MustCompile(`^--\s*name:\s*(\S+)`)
	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".sql") {
			continue
		}
		raw, err := os.ReadFile(filepath.Join(queriesDir, entry.Name()))
		if err != nil {
			t.Fatalf("read %s: %v", entry.Name(), err)
		}
		blocks := strings.Split(string(raw), "-- name:")
		for _, block := range blocks[1:] {
			full := "-- name:" + block
			match := nameRe.FindStringSubmatch(full)
			if match == nil {
				continue
			}
			name := match[1]
			if queryMutatesSessionSecurity(full) && !slices.Contains(allowSQL, name) {
				t.Errorf("%s (%s): query mutates disabled_at, role, or password_hash; wire Sessions.RevokeAll with a test (or review in architecture_test.go)", entry.Name(), name)
			}
		}
	}

	guardedCalls := []string{"SetPasswordHash", "DisableUser", "SetUserRole", "UpdateUserRole", "ChangePassword"}
	walkBackendGo(t, func(relPath, _ string, file *ast.File) {
		if !strings.HasPrefix(relPath, "internal/feature/") {
			return
		}
		for _, decl := range file.Decls {
			fn, ok := decl.(*ast.FuncDecl)
			if !ok || fn.Body == nil {
				continue
			}
			// Transparent argon2id rehash during login keeps the new session alive.
			if relPath == "internal/feature/auth/service.go" && fn.Name.Name == "rehash" {
				continue
			}
			var callsMutation, callsRevokeAll bool
			ast.Inspect(fn.Body, func(node ast.Node) bool {
				call, ok := node.(*ast.CallExpr)
				if !ok {
					return true
				}
				sel, ok := call.Fun.(*ast.SelectorExpr)
				if !ok {
					return true
				}
				if slices.Contains(guardedCalls, sel.Sel.Name) {
					callsMutation = true
				}
				if sel.Sel.Name == "RevokeAll" {
					callsRevokeAll = true
				}
				return true
			})
			if callsMutation && !callsRevokeAll {
				t.Errorf("%s (%s): calls an account security mutation without calling RevokeAll in the same function", relPath, fn.Name.Name)
			}
		}
	})
}

// Rule (deploy/AGENTS.md): backend/db/bootstrap/roles.sql and deploy/k8s/postgres/configmap.yaml
// define the same Postgres roles, database grants, migrations schema, and default privileges.
func TestPostgresBootstrapScriptsMatch(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	rolesPath := filepath.Join(root, "backend", "db", "bootstrap", "roles.sql")
	configMapPath := filepath.Join(root, "deploy", "k8s", "postgres", "configmap.yaml")

	rolesRaw, err := os.ReadFile(rolesPath)
	if err != nil {
		t.Fatalf("read roles.sql: %v", err)
	}
	cmRaw, err := os.ReadFile(configMapPath)
	if err != nil {
		t.Fatalf("read configmap.yaml: %v", err)
	}

	heredocRe := regexp.MustCompile(`(?s)<<'SQL'\n(.*?)\n\s*SQL`)
	match := heredocRe.FindStringSubmatch(string(cmRaw))
	if match == nil {
		t.Fatalf("%s: could not find <<'SQL' heredoc", configMapPath)
	}

	rolesStmts := normalizeBootstrapSQL(string(rolesRaw))
	cmStmts := normalizeBootstrapSQL(match[1])
	if diff := cmp.Diff(rolesStmts, cmStmts); diff != "" {
		t.Errorf("Postgres bootstrap SQL drifted between roles.sql and k8s configmap.yaml (-roles.sql +k8s):\n%s", diff)
	}
}

func normalizeBootstrapSQL(raw string) []string {
	var cleaned strings.Builder
	for line := range strings.SplitSeq(raw, "\n") {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" || strings.HasPrefix(trimmed, "--") || strings.HasPrefix(trimmed, `\getenv`) || strings.HasPrefix(trimmed, `\connect`) {
			continue
		}
		cleaned.WriteString(trimmed)
		cleaned.WriteByte(' ')
	}
	passwordRe := regexp.MustCompile(`PASSWORD\s+(?:'[^']*'|:'[^']+')`)
	spaceRe := regexp.MustCompile(`\s+`)
	var stmts []string
	for part := range strings.SplitSeq(cleaned.String(), ";") {
		stmt := strings.TrimSpace(part)
		if stmt == "" {
			continue
		}
		stmt = passwordRe.ReplaceAllString(stmt, "PASSWORD <REDACTED>")
		stmt = spaceRe.ReplaceAllString(stmt, " ")
		stmts = append(stmts, stmt)
	}
	slices.Sort(stmts)
	return stmts
}

// Rule (backend/AGENTS.md): Outbound TLS configurations come only from
// internal/platform/tlsconfig (TLS 1.3 minimum, Go default post-quantum-first
// CurvePreferences), and deployment files never disable ML-KEM via GODEBUG.
func TestTLSConfigUsesSharedPolicy(t *testing.T) {
	t.Parallel()

	walkBackendGo(t, func(relPath, _ string, file *ast.File) {
		if strings.HasPrefix(relPath, "internal/platform/tlsconfig/") || !excludedFromBuild(t, relPath) {
			return
		}
		for _, problem := range tlsPolicyViolations(file) {
			t.Errorf("%s: %s", relPath, problem)
		}
	})

	root := repoRoot(t)
	deployFiles := []string{
		filepath.Join(root, "backend", "Dockerfile"),
		filepath.Join(root, "frontend", "Dockerfile"),
		filepath.Join(root, "compose.yaml"),
	}
	err := filepath.WalkDir(filepath.Join(root, "deploy", "k8s"), func(path string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if !entry.IsDir() && (strings.HasSuffix(path, ".yaml") || strings.HasSuffix(path, ".yml")) {
			deployFiles = append(deployFiles, path)
		}
		return nil
	})
	if err != nil {
		t.Fatalf("walk deploy/k8s: %v", err)
	}
	for _, path := range deployFiles {
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatalf("read %s: %v", path, err)
		}
		text := string(raw)
		for _, forbidden := range []string{"tlsmlkem=0", "tlssecpmlkem=0"} {
			if strings.Contains(text, forbidden) {
				t.Errorf("%s: must not disable post-quantum TLS key exchange with %q", path, forbidden)
			}
		}
	}
}

func tlsPolicyViolations(file *ast.File) []string {
	var problems []string
	ast.Inspect(file, func(node ast.Node) bool {
		switch typed := node.(type) {
		case *ast.CompositeLit:
			sel, ok := typed.Type.(*ast.SelectorExpr)
			if !ok {
				return true
			}
			ident, ok := sel.X.(*ast.Ident)
			if ok && ident.Name == "tls" && sel.Sel.Name == "Config" {
				problems = append(problems, "construct tls.Config only via internal/platform/tlsconfig")
			}
		case *ast.AssignStmt:
			for _, lhs := range typed.Lhs {
				sel, ok := lhs.(*ast.SelectorExpr)
				if ok && sel.Sel.Name == "CurvePreferences" {
					problems = append(problems, "do not override tls.Config.CurvePreferences outside internal/platform/tlsconfig")
				}
			}
		}
		return true
	})
	return problems
}

func TestTLSPolicyViolationsDetectsRegressions(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name string
		src  string
		want int
	}{
		{
			name: "hand-written tls.Config literal",
			src:  "package p\nimport \"crypto/tls\"\nfunc f() *tls.Config { return &tls.Config{MinVersion: tls.VersionTLS12} }\n",
			want: 1,
		},
		{
			name: "CurvePreferences override",
			src:  "package p\nimport \"crypto/tls\"\nfunc f(c *tls.Config) { c.CurvePreferences = []tls.CurveID{tls.X25519} }\n",
			want: 1,
		},
		{
			name: "clean shared helper call",
			src:  "package p\nfunc f() { _ = 1 }\n",
			want: 0,
		},
	}
	fset := token.NewFileSet()
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			parsed, err := parser.ParseFile(fset, "sample.go", tt.src, 0)
			if err != nil {
				t.Fatalf("parse: %v", err)
			}
			if got := len(tlsPolicyViolations(parsed)); got != tt.want {
				t.Errorf("tlsPolicyViolations count = %d, want %d", got, tt.want)
			}
		})
	}
}
