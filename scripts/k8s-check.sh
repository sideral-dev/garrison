#!/bin/sh
# Checks the Kubernetes example in deploy/k8s: schema validation (kubeconform), lint
# (kube-linter, all built-in checks minus the exclusions in deploy/k8s/.kube-linter.yaml), and the NSA and MITRE security frameworks
# (kubescape), and Trivy's misconfiguration checks. Quiet on success.
# Usage (from the Makefile): TRIVY_IMAGE=<image> scripts/k8s-check.sh "<container engine>"
set -eu

engine="${1:?container engine}"
trivy="${TRIVY_IMAGE:?TRIVY_IMAGE}"

root="$(cd "$(dirname "$0")/.." && pwd)"
bin="$root/.bin"
# Inside the repo (git-ignored), so a container engine in a VM (Lima, Podman machine) can mount it.
work=$(mktemp -d "$bin/k8s-check.XXXXXX")
trap 'rm -rf "$work"' EXIT
rendered="$work/k8s.yaml"
# renovate: datasource=github-releases depName=kubescape/regolibrary
KUBESCAPE_CONTROLS=v2.0.39

"$bin/kustomize" build "$root/deploy/k8s" >"$rendered"

"$bin/kubeconform" -strict -summary -kubernetes-version 1.37.0 \
  -schema-location default \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/949aa8790a8382b195262b7b0655f7c91989fb62/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
  "$rendered" >"$work/kubeconform.txt" 2>&1 \
  || { cat "$work/kubeconform.txt"; echo "k8s: schema validation failed"; exit 1; }

"$bin/kube-linter" lint --config "$root/deploy/k8s/.kube-linter.yaml" "$rendered" >"$work/kube-linter.txt" 2>&1 \
  || { cat "$work/kube-linter.txt"; echo "k8s: kube-linter failed (exceptions: deploy/k8s/.kube-linter.yaml)"; exit 1; }

# Controls library pinned, so a scan gives the same answer until the pin is bumped.
# Without KS_SKIP_UPDATE_CHECK kubescape reports every scan to its vendor.
KS_SKIP_UPDATE_CHECK=true "$bin/kubescape" scan framework nsa,mitre "$rendered" \
  --controls-version "$KUBESCAPE_CONTROLS" \
  --exceptions "$root/deploy/k8s/kubescape-exceptions.json" \
  --format json --output "$work/kubescape.json" >"$work/kubescape.log" 2>&1 \
  || { cat "$work/kubescape.log"; echo "k8s: kubescape did not run"; exit 1; }
# A finding with a reviewed exception is reported as "failed" with the sub-status
# "w/exceptions"; only findings without one fail the check.
failed=$(jq -r '.results[] | .resourceID as $resource | .controls[]?
  | select(.status.status == "failed" and (.status.subStatus // "") != "w/exceptions")
  | "  \(.controlID) \(.name): \($resource | sub("^path=[0-9]+/api="; ""))"' "$work/kubescape.json")
if [ -n "$failed" ]; then
  echo "$failed"
  echo "k8s: kubescape found failed controls. Fix the manifests (or, with operator approval, add a reviewed exception to deploy/k8s/kubescape-exceptions.json)."
  exit 1
fi

# Trivy reads the rendered objects, one file each (named <group>_<version>_<kind>_<name>.yaml).
mkdir "$work/objects"
"$bin/kustomize" build "$root/deploy/k8s" -o "$work/objects"

# Custom deploy/AGENTS.md invariants on the rendered Kubernetes objects.
if [ ! -f "$work/objects/v1_secret_garrison-api-migrate.yaml" ] \
  || ! grep -q 'DATABASE_MIGRATE_URL:' "$work/objects/v1_secret_garrison-api-migrate.yaml"; then
  echo "k8s: DATABASE_MIGRATE_URL must live in Secret/garrison-api-migrate"
  exit 1
fi
if grep -q 'DATABASE_MIGRATE_URL:' "$work/objects/v1_secret_garrison-api.yaml"; then
  echo "k8s: Secret/garrison-api must not contain DATABASE_MIGRATE_URL (keep migration credentials in Secret/garrison-api-migrate)"
  exit 1
fi
for workload in "$work/objects"/apps_v1_deployment_*.yaml "$work/objects"/apps_v1_statefulset_*.yaml; do
  [ -f "$workload" ] || continue
  if grep -Eq 'emptyDir:[[:space:]]*\{\}' "$workload"; then
    echo "k8s: $(basename "$workload") has an unbounded emptyDir: {} (set sizeLimit)"
    exit 1
  fi
  # Every container and initContainer must declare ephemeral-storage in both requests and limits.
  missing=$(awk '
    /^[[:space:]]*(-[[:space:]]+)?image:/ { containers++ }
    /^[[:space:]]*ephemeral-storage:/ { eph++ }
    END { if (containers == 0 || eph < containers * 2) printf "found %d ephemeral-storage entries for %d containers (need at least %d)", eph, containers, containers * 2 }
  ' "$workload")
  if [ -n "$missing" ]; then
    echo "k8s: $(basename "$workload"): $missing"
    exit 1
  fi
done
# The two variables stop Trivy's version check, which carries a machine identifier.
"$engine" run --rm -e TRIVY_DISABLE_TELEMETRY=true -e TRIVY_SKIP_VERSION_CHECK=true -v "$work/objects:/objects:ro,z" -v "$root/deploy/k8s/.trivyignore.yaml:/trivyignore.yaml:ro,z" \
  -v "$root/deploy/k8s/trivy-data:/trivy-data:ro,z" \
  -v garrison-trivy-cache:/root/.cache/trivy "$trivy" \
  config --quiet --exit-code 1 --ignorefile /trivyignore.yaml --config-data /trivy-data /objects \
  >"$work/trivy.txt" 2>&1 \
  || { cat "$work/trivy.txt"; echo "k8s: Trivy found misconfigurations (reviewed exceptions: deploy/k8s/.trivyignore.yaml)"; exit 1; }

echo "k8s: $(grep -o '[0-9]* resources found' "$work/kubeconform.txt"), all checks passed"
