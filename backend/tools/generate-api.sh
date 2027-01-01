#!/bin/sh
# oapi-codegen's client template silently supplies a bare http.Client. Require
# WithHTTPClient instead. Stop on template drift before replacing the output.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$1" -config oapi-codegen.yaml ../api/openapi.yaml >"$tmp/raw.go"
awk '
  /\/\/ create httpClient, if not already present/ { next }
  /^[[:space:]]*client.Client = &http.Client\{\}$/ {
    replaced++
    print "\t\treturn nil, errors.New(\"api: supply WithHTTPClient\")"
    next
  }
  { print }
  END {
    if (replaced != 1) {
      print "review oapi-codegen client defaults in tools/generate-api.sh" > "/dev/stderr"
      exit 1
    }
  }
' "$tmp/raw.go" >"$tmp/api.gen.go"
cat "$tmp/api.gen.go" >internal/gen/api/api.gen.go
