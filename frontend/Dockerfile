# Build context: the repository root (`make -C frontend image`).
# Prerequisite: `make -C frontend build-web` writes frontend/build/web-release/.
# Images are fully qualified and pinned by tag and digest.

FROM --platform=$BUILDPLATFORM docker.io/library/golang:1.27.5-alpine3.25@sha256:116c17d8c68fa18fe4d06e6701246279c4640780f2b45d91282fa33b3bc8e3b1 AS build

WORKDIR /src/backend

# The Go tools keep no usage counters in the build.
RUN go telemetry off

COPY backend/go.mod backend/go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod \
    go mod download && go mod verify

COPY backend/ ./

ARG TARGETOS
ARG TARGETARCH
ARG VERSION=dev
ENV CGO_ENABLED=0 GOFLAGS=-mod=readonly
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} go build -trimpath -buildvcs=false \
      -ldflags="-s -w -X main.version=${VERSION}" \
      -o /out/web ./cmd/web

# Static distroless: no shell, no package manager, no libc. Runs as uid 65532.
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5

ARG VERSION=dev
ARG REVISION=""
ARG REPO_URL="https://github.com/sideral-dev/garrison"
LABEL org.opencontainers.image.title="garrison-web" \
      org.opencontainers.image.source="${REPO_URL}" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}"

COPY --from=build /out/web /web-server
COPY frontend/build/web-release/ /web/

USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/web-server"]
CMD ["serve"]
