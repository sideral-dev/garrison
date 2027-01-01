// Command architecture enforces Garrison's outbound client policies during go vet.
package main

import (
	"fmt"
	"go/ast"
	"go/constant"
	"go/token"
	"go/types"
	"path/filepath"
	"strings"

	"golang.org/x/tools/go/analysis"
	"golang.org/x/tools/go/analysis/multichecker"
	"golang.org/x/tools/go/analysis/passes/inspect"
	"golang.org/x/tools/go/ast/inspector"
)

const internal = "github.com/sideral-dev/garrison/backend/internal/"

func main() {
	multichecker.Main(analyzers()...)
}

func analyzers() []*analysis.Analyzer {
	return []*analysis.Analyzer{
		{Name: "garrisontls", Doc: "require the shared outbound TLS policy", Requires: []*analysis.Analyzer{inspect.Analyzer}, Run: checkTLS},
		{Name: "garrisonhttp", Doc: "require configured HTTP client constructors", Requires: []*analysis.Analyzer{inspect.Analyzer}, Run: checkHTTP},
	}
}

// Both rules share the inspector's index. Resolve physical filenames even with //line directives.
func visit(pass *analysis.Pass, nodes []ast.Node, check func(inspector.Cursor, string)) error {
	index, ok := pass.ResultOf[inspect.Analyzer].(*inspector.Inspector)
	if !ok {
		return fmt.Errorf("missing inspector for %s", pass.Pkg.Path())
	}
	for cursor := range index.Root().Preorder(nodes...) {
		file := filepath.Base(pass.Fset.PositionFor(cursor.Node().Pos(), false).Filename)
		if !strings.HasSuffix(file, "_test.go") {
			check(cursor, file)
		}
	}
	return nil
}

func named(t types.Type, path, name string) bool {
	typ, ok := types.Unalias(t).(*types.Named)
	return ok && typ.Obj().Pkg() != nil && typ.Obj().Pkg().Path() == path && typ.Obj().Name() == name
}

// construction returns the value being initialized, excluding pointer declarations.
func construction(info *types.Info, node ast.Node) types.Type {
	switch n := node.(type) {
	case *ast.CompositeLit:
		// An elided element literal in []*T{{}} has pointer type.
		t := info.TypeOf(n)
		if ptr, ok := types.Unalias(t).(*types.Pointer); ok {
			return ptr.Elem()
		}
		return t
	case *ast.ValueSpec:
		if len(n.Values) == 0 && n.Type != nil {
			return info.TypeOf(n.Type)
		}
	case *ast.CallExpr:
		if id, ok := ast.Unparen(n.Fun).(*ast.Ident); ok && info.ObjectOf(id) == types.Universe.Lookup("new") && len(n.Args) == 1 {
			return info.TypeOf(n.Args[0])
		}
	}
	return nil
}

func checkHTTP(pass *analysis.Pass) (any, error) {
	return nil, visit(pass, []ast.Node{(*ast.CompositeLit)(nil), (*ast.CallExpr)(nil), (*ast.ValueSpec)(nil)}, func(cursor inspector.Cursor, file string) {
		n := cursor.Node()
		if !named(construction(pass.TypesInfo, n), "net/http", "Client") {
			return
		}
		if lit, ok := n.(*ast.CompositeLit); ok && approvedFactory(pass, cursor, file) && configuredClient(pass.TypesInfo, lit) {
			return
		}
		pass.Reportf(n.Pos(), "garrisonhttp: use an approved HTTP client constructor with Timeout, Transport and CheckRedirect")
	})
}

func approvedFactory(pass *analysis.Pass, cursor inspector.Cursor, file string) bool {
	for parent := range cursor.Enclosing((*ast.FuncDecl)(nil), (*ast.FuncLit)(nil)) {
		fn, ok := parent.Node().(*ast.FuncDecl)
		if !ok || fn.Recv != nil {
			return false
		}
		switch pass.Pkg.Path() + "/" + file + "." + fn.Name.Name {
		case internal + "platform/httpserver/probe.go.NewProbeClient",
			internal + "feature/auth/oidc.go.NewOIDCHTTPClient",
			internal + "feature/diagnostics/forward.go.newForwarder":
			return true
		}
		return false
	}
	return false
}

func configuredClient(info *types.Info, lit *ast.CompositeLit) bool {
	var timeout, transport, redirect bool
	for _, elt := range lit.Elts {
		kv, ok := elt.(*ast.KeyValueExpr)
		if !ok {
			return false
		}
		key, ok := kv.Key.(*ast.Ident)
		if !ok {
			return false
		}
		value := info.Types[kv.Value]
		switch key.Name {
		case "Timeout":
			timeout = value.Value == nil || constant.Sign(value.Value) > 0
		case "Transport":
			transport = !value.IsNil()
		case "CheckRedirect":
			redirect = !value.IsNil()
		}
	}
	return timeout && transport && redirect
}

func checkTLS(pass *analysis.Pass) (any, error) {
	nodes := []ast.Node{
		(*ast.CompositeLit)(nil), (*ast.CallExpr)(nil), (*ast.ValueSpec)(nil),
		(*ast.AssignStmt)(nil), (*ast.UnaryExpr)(nil), (*ast.IncDecStmt)(nil), (*ast.RangeStmt)(nil),
	}
	return nil, visit(pass, nodes, func(cursor inspector.Cursor, _ string) {
		node := cursor.Node()
		if pass.Pkg.Path() == internal+"platform/tlsconfig" {
			return
		}
		if named(construction(pass.TypesInfo, node), "crypto/tls", "Config") {
			pass.Reportf(node.Pos(), "garrisontls: construct TLS configurations through internal/platform/tlsconfig")
		}
		switch n := node.(type) {
		case *ast.AssignStmt:
			for _, lhs := range n.Lhs {
				checkField(pass, lhs)
			}
		case *ast.UnaryExpr:
			if n.Op == token.AND {
				checkField(pass, n.X)
			}
		case *ast.IncDecStmt:
			checkField(pass, n.X)
		case *ast.RangeStmt:
			checkField(pass, n.Key)
			checkField(pass, n.Value)
		}
	})
}

func checkField(pass *analysis.Pass, expr ast.Expr) {
	sel, ok := ast.Unparen(expr).(*ast.SelectorExpr)
	if !ok {
		return
	}
	selection := pass.TypesInfo.Selections[sel]
	if selection == nil {
		return
	}
	field := selection.Obj()
	pkg := field.Pkg()
	if pkg == nil || pkg.Path() != "crypto/tls" {
		return
	}
	switch field.Name() {
	case "MinVersion", "CurvePreferences", "InsecureSkipVerify":
		// Compare the declaring field, including selections through embedded pointers.
		config := pkg.Scope().Lookup("Config")
		if config == nil {
			return
		}
		target, _, _ := types.LookupFieldOrMethod(config.Type(), false, pkg, field.Name())
		if field == target {
			pass.Reportf(sel.Pos(), "garrisontls: keep tls.Config.%s under internal/platform/tlsconfig control", field.Name())
		}
	}
}
