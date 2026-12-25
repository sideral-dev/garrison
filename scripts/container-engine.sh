#!/bin/sh
# Prints the container engine to use: docker or podman.
# Override with CONTAINER_ENGINE=docker|podman.
set -eu

if [ -n "${CONTAINER_ENGINE:-}" ]; then
  echo "$CONTAINER_ENGINE"
  exit 0
fi

for engine in docker podman; do
  if command -v "$engine" >/dev/null 2>&1 && "$engine" info >/dev/null 2>&1; then
    echo "$engine"
    exit 0
  fi
done

echo "no running container engine: start docker or podman (podman machine start)" >&2
exit 1
