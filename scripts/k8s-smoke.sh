#!/bin/sh
# Deploys deploy/k8s to a throwaway kind cluster and checks that Postgres, Valkey and the
# API become ready with the hardening in place. The cluster and the generated secrets are
# deleted afterwards; other clusters are not touched. kubectl runs inside the kind node,
# so the host needs only kind (pinned in tools.mk) and the image from `make image`.
#
# User namespaces (`hostUsers: false`) need a container engine that can hand the node
# whole ranges of user IDs; a rootless Docker or Podman cannot. The script probes for
# them first. Without them it says so, removes `hostUsers` and checks everything else,
# unless K8S_SMOKE_REQUIRE_USERNS=1 (CI), where it fails instead.
# Usage (from the Makefile): scripts/k8s-smoke.sh "<container engine>"
set -eu

engine="${1:?container engine}"
root="$(cd "$(dirname "$0")/.." && pwd)"
bin="$root/.bin"
cluster="garrison-smoke"
node="$cluster-control-plane"
api_image="localhost/garrison-api:dev"
web_image="localhost/garrison-web:dev"
# The node image kind 0.33.0 was released with, pinned by digest.
node_image="docker.io/kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5"
work=$(mktemp -d)

if [ "$(basename "$engine")" = podman ]; then
  export KIND_EXPERIMENTAL_PROVIDER=podman
fi

cleanup() {
  "$bin/kind" delete cluster --name "$cluster" --kubeconfig "$work/kubeconfig" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

kubectl() { "$engine" exec -i "$node" kubectl "$@"; }

echo "k8s-smoke: creating cluster $cluster"
"$bin/kind" create cluster --name "$cluster" --image "$node_image" --kubeconfig "$work/kubeconfig" \
  --wait 120s >"$work/kind.log" 2>&1 || { cat "$work/kind.log"; exit 1; }
"$engine" save "$api_image" -o "$work/api-image.tar"
"$bin/kind" load image-archive "$work/api-image.tar" --name "$cluster" >/dev/null
"$engine" save "$web_image" -o "$work/web-image.tar"
"$bin/kind" load image-archive "$work/web-image.tar" --name "$cluster" >/dev/null

# --- Do user namespaces work here? ------------------------------------------------------
# kind bind-mounts paths under /sys inside the node container, which causes the Linux
# kernel's fs_fully_visible(sysfs) check to reject mounting sysfs in hostUsers: false
# pods (kubernetes-sigs/kind#3436). Mount an unmasked sysfs instance inside the node so
# user namespaces work when the container engine permits them.
"$engine" exec "$node" sh -c 'mkdir -p /mnt/sysfs && mount -t sysfs none /mnt/sysfs' >/dev/null 2>&1 || true
kubectl run userns-probe --image "$api_image" --image-pull-policy Never --restart Never \
  --overrides '{"spec":{"hostUsers":false}}' -- version >/dev/null
userns=no
for _ in $(seq 1 30); do
  case "$(kubectl get pod userns-probe -o jsonpath='{.status.phase}')" in
    Succeeded) userns=yes; break ;;
    Failed) break ;;
  esac
  sleep 2
done
if [ "$userns" = no ]; then
  reason=$(kubectl get events --field-selector involvedObject.name=userns-probe \
    -o jsonpath='{range .items[*]}{.message}{"\n"}{end}' | grep -m1 -i 'fail' || echo "probe pod did not finish")
  if [ "${K8S_SMOKE_REQUIRE_USERNS:-0}" = 1 ]; then
    echo "k8s-smoke: user namespaces do not work in this cluster: $reason"
    exit 1
  fi
  echo "k8s-smoke: NOT TESTED: hostUsers: false. User namespaces do not work in this cluster"
  echo "           (usually a rootless container engine): $reason"
  echo "           Continuing without hostUsers to check everything else."
fi
kubectl delete pod userns-probe --wait=false >/dev/null

# --- The example, with the local image and real random secrets --------------------------
random() { openssl rand -hex 24; }
app=$(random); migrate=$(random); superuser=$(random); valkey=$(random)
valkey_hash=$(printf '%s' "$valkey" | openssl dgst -sha256 -r | cut -d ' ' -f 1)

# No route (kind has no Gateway API) and no telemetry export (no collector here).
mkdir -p "$work/overlay"
cp -R "$root/deploy/k8s" "$work/base"
{
  cat <<EOF
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../base
images:
  - name: ghcr.io/sideral-dev/garrison/api
    newName: localhost/garrison-api
    newTag: dev
  - name: ghcr.io/sideral-dev/garrison/web
    newName: localhost/garrison-web
    newTag: dev
patches:
  - patch: |
      \$patch: delete
      apiVersion: gateway.networking.k8s.io/v1
      kind: HTTPRoute
      metadata:
        name: garrison-api
        namespace: garrison
  - patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata:
        name: garrison-api
        namespace: garrison
      spec:
        template:
          spec:
            initContainers:
              - name: migrate
                imagePullPolicy: Never
            containers:
              - name: api
                imagePullPolicy: Never
  - patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata:
        name: garrison-web
        namespace: garrison
      spec:
        template:
          spec:
            containers:
              - name: web
                imagePullPolicy: Never
  - patch: |
      apiVersion: v1
      kind: ConfigMap
      metadata:
        name: garrison-api
        namespace: garrison
      data:
        OTEL_SDK_DISABLED: "true"
        AUTH_OIDC_ENABLED: "false"
        ALLOW_INSECURE_DATASTORE_TLS: "true"
  - patch: |
      apiVersion: v1
      kind: Secret
      metadata:
        name: garrison-api
        namespace: garrison
      stringData:
        DATABASE_URL: postgres://garrison_app:$app@garrison-postgres:5432/garrison?sslmode=disable
        VALKEY_URL: redis://garrison:$valkey@garrison-valkey:6379/0
        OIDC_CLIENT_SECRET: unused-in-the-smoke-test
        AUTH_BOOTSTRAP_ADMIN_USERNAME: admin
        AUTH_BOOTSTRAP_ADMIN_PASSWORD: $(random)
  - patch: |
      apiVersion: v1
      kind: Secret
      metadata:
        name: garrison-api-migrate
        namespace: garrison
      stringData:
        DATABASE_MIGRATE_URL: postgres://garrison_migrate:$migrate@garrison-postgres:5432/garrison?sslmode=disable
  - patch: |
      apiVersion: v1
      kind: Secret
      metadata:
        name: garrison-postgres
        namespace: garrison
      stringData:
        POSTGRES_PASSWORD: $superuser
        GARRISON_MIGRATE_PASSWORD: $migrate
        GARRISON_APP_PASSWORD: $app
  - patch: |
      apiVersion: v1
      kind: Secret
      metadata:
        name: garrison-valkey
        namespace: garrison
      stringData:
        users.acl: |
          user default off
          user probe on nopass -@all +ping
          user garrison on #$valkey_hash ~garrison:* resetchannels -@all +ping +hello +client|setinfo +client|setname +select +get +set +getdel +del +unlink +zadd +zrem +zrange +zremrangebyscore +zcard +pexpire +pttl +incr +eval +evalsha
EOF
  if [ "$userns" = no ]; then
    for workload in Deployment/garrison-api Deployment/garrison-web StatefulSet/garrison-postgres StatefulSet/garrison-valkey; do
      cat <<EOF
  - target:
      kind: ${workload%/*}
      name: ${workload#*/}
    patch: |
      - op: remove
        path: /spec/template/spec/hostUsers
EOF
    done
  fi
} >"$work/overlay/kustomization.yaml"

"$bin/kustomize" build "$work/overlay" | kubectl apply -f - >/dev/null

echo "k8s-smoke: waiting for Postgres, Valkey, the API and the web server"
status=0
for workload in statefulset/garrison-postgres statefulset/garrison-valkey deployment/garrison-api deployment/garrison-web; do
  if ! kubectl -n garrison rollout status "$workload" --timeout=240s >/dev/null 2>&1; then
    echo "k8s-smoke: $workload did not become ready"
    status=1
  fi
done
if [ "$status" -ne 0 ]; then
  kubectl -n garrison get pods -o wide
  kubectl -n garrison get events --sort-by=.lastTimestamp | tail -20
  for pod in $(kubectl -n garrison get pods -o name); do
    echo "--- $pod"
    kubectl -n garrison logs "$pod" --all-containers --tail 15 2>&1 || true
  done
  exit 1
fi

# Both services answer through the Kubernetes API server's service proxy.
ready=$(kubectl get --raw "/api/v1/namespaces/garrison/services/garrison-api:http/proxy/readyz" 2>&1 || true)
case "$ready" in
  *'"status":"ok"'*) ;;
  *) echo "k8s-smoke: API /readyz answered: $ready"; exit 1 ;;
esac
web_health=$(kubectl get --raw "/api/v1/namespaces/garrison/services/garrison-web:http/proxy/healthz" 2>&1 || true)
case "$web_health" in
  *'"status":"ok"'*) ;;
  *) echo "k8s-smoke: web /healthz answered: $web_health"; exit 1 ;;
esac
web_index=$(kubectl get --raw "/api/v1/namespaces/garrison/services/garrison-web:http/proxy/" 2>&1 || true)
case "$web_index" in
  *'<!DOCTYPE html>'*|*'<!doctype html>'*) ;;
  *) echo "k8s-smoke: web / did not return index.html"; exit 1 ;;
esac

if [ "$userns" = yes ]; then
  users="user namespaces on"
else
  users="user namespaces NOT TESTED (see above)"
fi
echo "k8s-smoke: ok. Postgres, Valkey, two API replicas and two web replicas ready under Pod Security 'restricted', read-only root filesystems, no capabilities, network policies applied; $users. /readyz: $ready"
