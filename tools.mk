# Pinned developer tools. `make setup` installs them into ./.bin (git-ignored).
# Versions follow the repo policy: latest stable, at least 7 days old
# (scripts/latest-go-module.sh <module>). Renovate updates the pins.

BIN := $(abspath $(dir $(lastword $(MAKEFILE_LIST))).bin)
TOOLS :=

# Tools that run as containers. Fully qualified, pinned by tag and digest.
# GitHub Actions security linter.
ZIZMOR_IMAGE := ghcr.io/zizmorcore/zizmor:1.33.1@sha256:ecd3ffe6158de1322e05a044ed43749bee12b1dccb7e1a7859bc6ac4b2a1c516
# Vulnerability and misconfiguration scanner; also writes the image SBOM.
TRIVY_IMAGE := docker.io/aquasec/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36
# Load generator of `make load-test`.
K6_IMAGE := docker.io/grafana/k6:2.4.0@sha256:d41bb79cd8de5a7ad619b53570e3712633e8bff0937010a5c6c57a4747e7a276

# renovate: datasource=go depName=github.com/evilmartians/lefthook/v2
LEFTHOOK_VERSION := v2.3.3
# renovate: datasource=go depName=github.com/zricethezav/gitleaks/v8
GITLEAKS_VERSION := v8.30.1
# renovate: datasource=go depName=github.com/daveshanley/vacuum
VACUUM_VERSION := v0.43.2
# renovate: datasource=go depName=github.com/oasdiff/oasdiff
OASDIFF_VERSION := v1.45.0

# renovate: datasource=go depName=github.com/oapi-codegen/oapi-codegen/v2
OAPI_CODEGEN_VERSION := v2.9.0
# renovate: datasource=go depName=github.com/golangci/golangci-lint/v2
GOLANGCI_LINT_VERSION := v2.16.0
# renovate: datasource=go depName=gotest.tools/gotestsum
GOTESTSUM_VERSION := v1.13.0
# renovate: datasource=go depName=github.com/sqlc-dev/sqlc
SQLC_VERSION := v1.31.1
# nilaway has no tagged release; this is a commit on main. Renovate cannot follow it:
# bump by hand to a later main commit, at least 7 days old from the first push to main
# (`go list -m go.uber.org/nilaway@<commit>` prints its version string).
NILAWAY_VERSION := v0.0.0-20261213234709-e1d86f105b6d
# renovate: datasource=go depName=golang.org/x/vuln
GOVULNCHECK_VERSION := v1.11.0
# renovate: datasource=go depName=golang.org/x/tools
DEADCODE_VERSION := v0.54.0
# benchstat compares benchmark runs (`make -C backend bench-compare`). golang.org/x/perf
# has no tagged release; this is a commit on master. Renovate cannot follow it: bump by
# hand (`go list -m golang.org/x/perf@latest` prints the version string). It is a module
# of the Go team: no waiting period.
BENCHSTAT_VERSION := v0.0.0-20261209194708-331cfee220ce
# renovate: datasource=go depName=github.com/go-gremlins/gremlins
GREMLINS_VERSION := v0.9.0
# renovate: datasource=go depName=github.com/yannh/kubeconform
KUBECONFORM_VERSION := v0.8.0
# renovate: datasource=go depName=golang.stackrox.io/kube-linter
KUBE_LINTER_VERSION := v0.8.3
# renovate: datasource=go depName=sigs.k8s.io/kustomize/kustomize/v5
KUSTOMIZE_VERSION := v5.8.3
# renovate: datasource=go depName=github.com/rhysd/actionlint
ACTIONLINT_VERSION := v1.7.12
# renovate: datasource=go depName=sigs.k8s.io/kind
KIND_VERSION := v0.33.0
# Known vulnerabilities in the locked Dart and Flutter packages (frontend/pubspec.lock).
# renovate: datasource=go depName=github.com/google/osv-scanner/v2
OSV_SCANNER_VERSION := v2.8.0
# Modern Go idioms per Go version, for coding agents (skill: use-modern-go).
# renovate: datasource=go depName=github.com/JetBrains/go-modern-guidelines
GO_MODERN_GUIDELINES_VERSION := v0.1.1

# $(call go-tool,<binary>,<package path>,<version>)
# A marker file per version makes a pin change reinstall the tool.
define go-tool
$(BIN)/.$(1)-$(3):
	@mkdir -p $(BIN)
	@rm -f $(BIN)/.$(1)-v*
	@echo "installing $(1) $(3)"
	@GOBIN=$(BIN) GOFLAGS= GONOSUMDB= GOPRIVATE= go install $(2)@$(3)
	@touch $$@
TOOLS += $(BIN)/.$(1)-$(3)
endef

$(eval $(call go-tool,lefthook,github.com/evilmartians/lefthook/v2,$(LEFTHOOK_VERSION)))
$(eval $(call go-tool,gitleaks,github.com/zricethezav/gitleaks/v8,$(GITLEAKS_VERSION)))
$(eval $(call go-tool,vacuum,github.com/daveshanley/vacuum,$(VACUUM_VERSION)))
$(eval $(call go-tool,oasdiff,github.com/oasdiff/oasdiff,$(OASDIFF_VERSION)))
$(eval $(call go-tool,oapi-codegen,github.com/oapi-codegen/oapi-codegen/v2/cmd/oapi-codegen,$(OAPI_CODEGEN_VERSION)))
$(eval $(call go-tool,golangci-lint,github.com/golangci/golangci-lint/v2/cmd/golangci-lint,$(GOLANGCI_LINT_VERSION)))
$(eval $(call go-tool,gotestsum,gotest.tools/gotestsum,$(GOTESTSUM_VERSION)))
$(eval $(call go-tool,sqlc,github.com/sqlc-dev/sqlc/cmd/sqlc,$(SQLC_VERSION)))
$(eval $(call go-tool,nilaway,go.uber.org/nilaway/cmd/nilaway,$(NILAWAY_VERSION)))
$(eval $(call go-tool,govulncheck,golang.org/x/vuln/cmd/govulncheck,$(GOVULNCHECK_VERSION)))
$(eval $(call go-tool,deadcode,golang.org/x/tools/cmd/deadcode,$(DEADCODE_VERSION)))
$(eval $(call go-tool,benchstat,golang.org/x/perf/cmd/benchstat,$(BENCHSTAT_VERSION)))
$(eval $(call go-tool,gremlins,github.com/go-gremlins/gremlins/cmd/gremlins,$(GREMLINS_VERSION)))
$(eval $(call go-tool,kubeconform,github.com/yannh/kubeconform/cmd/kubeconform,$(KUBECONFORM_VERSION)))
$(eval $(call go-tool,kube-linter,golang.stackrox.io/kube-linter/cmd/kube-linter,$(KUBE_LINTER_VERSION)))
$(eval $(call go-tool,kustomize,sigs.k8s.io/kustomize/kustomize/v5,$(KUSTOMIZE_VERSION)))
$(eval $(call go-tool,actionlint,github.com/rhysd/actionlint/cmd/actionlint,$(ACTIONLINT_VERSION)))
$(eval $(call go-tool,kind,sigs.k8s.io/kind,$(KIND_VERSION)))
$(eval $(call go-tool,go-modern-guidelines,github.com/JetBrains/go-modern-guidelines,$(GO_MODERN_GUIDELINES_VERSION)))
$(eval $(call go-tool,osv-scanner,github.com/google/osv-scanner/v2/cmd/osv-scanner,$(OSV_SCANNER_VERSION)))

# squawk (migration linter) ships release binaries, not a Go module. The binary is
# refused unless its SHA-256 matches the pin for this platform.
# renovate: datasource=github-releases depName=sbdchd/squawk
SQUAWK_VERSION := v2.75.0
SQUAWK_SHA256_darwin-arm64 := 7bf59e81ba20e523cf31bfad4cb2664fec300456bf9014b35cba6d49e5d5c5aa
SQUAWK_SHA256_darwin-x64 := d688d4940b29f08a138ffe5a133e781593d790c2b5f8f301865ddbcc4c90fc2f
SQUAWK_SHA256_linux-arm64 := 75deab7c0b2982f6806fdde1ba03d7505d06d5c906e34793d985177351d48b77
SQUAWK_SHA256_linux-x64 := def514307e277cb4cd3a9de2c5c7b8eb1b600d02466afe45266b55737a2d6cc0

HOST_OS := $(shell uname -s | tr '[:upper:]' '[:lower:]')
HOST_ARCH := $(shell uname -m | sed -e 's/^x86_64$$/x64/' -e 's/^aarch64$$/arm64/')
SQUAWK_PLATFORM := $(HOST_OS)-$(HOST_ARCH)

$(BIN)/.squawk-$(SQUAWK_VERSION):
	@rm -f $(BIN)/.squawk-v*
	@echo "installing squawk $(SQUAWK_VERSION)"
	@test -n "$(SQUAWK_SHA256_$(SQUAWK_PLATFORM))" || { echo "squawk: no pinned checksum for $(SQUAWK_PLATFORM); add one to tools.mk"; exit 1; }
	@$(dir $(BIN))scripts/install-binary.sh squawk \
		https://github.com/sbdchd/squawk/releases/download/$(SQUAWK_VERSION)/squawk-$(SQUAWK_PLATFORM) \
		$(SQUAWK_SHA256_$(SQUAWK_PLATFORM))
	@touch $@
TOOLS += $(BIN)/.squawk-$(SQUAWK_VERSION)

# kubescape (Kubernetes security scanner) ships release binaries.
# renovate: datasource=github-releases depName=kubescape/kubescape
KUBESCAPE_VERSION := v4.0.21
KUBESCAPE_SHA256_darwin_arm64 := f18164756314d364247983b75c4dd2f38546350f83fb63807f09ee53b99800e7
KUBESCAPE_SHA256_darwin_amd64 := 27813435256a0efbdc1bba20317fa00f364860d85744a6c25ae456bf13ee07f1
KUBESCAPE_SHA256_linux_arm64 := 7a4c963e3b173380dca2788c0a24144cc8a793e731edc28b902bf26a3d98c649
KUBESCAPE_SHA256_linux_amd64 := 7a997a0d46ea37f83fa33d318e615721f569f3721b36a96f7f2c0254b6570fae
KUBESCAPE_PLATFORM := $(HOST_OS)_$(subst x64,amd64,$(HOST_ARCH))

$(BIN)/.kubescape-$(KUBESCAPE_VERSION):
	@rm -f $(BIN)/.kubescape-v*
	@echo "installing kubescape $(KUBESCAPE_VERSION)"
	@test -n "$(KUBESCAPE_SHA256_$(KUBESCAPE_PLATFORM))" || { echo "kubescape: no pinned checksum for $(KUBESCAPE_PLATFORM); add one to tools.mk"; exit 1; }
	@$(dir $(BIN))scripts/install-binary.sh kubescape \
		https://github.com/kubescape/kubescape/releases/download/$(KUBESCAPE_VERSION)/kubescape_$(patsubst v%,%,$(KUBESCAPE_VERSION))_$(KUBESCAPE_PLATFORM) \
		$(KUBESCAPE_SHA256_$(KUBESCAPE_PLATFORM))
	@touch $@
TOOLS += $(BIN)/.kubescape-$(KUBESCAPE_VERSION)

# Flutter SDK, with the Dart SDK it brings. Cloned at the release tag into .bin/flutter-sdk
# and refused unless the tag is this commit; `.bin/flutter` and `.bin/dart` link into it.
# renovate: datasource=github-tags depName=flutter/flutter
FLUTTER_VERSION := 3.50.3
FLUTTER_REVISION := 493b58a7f990b9f69491a0116208c713946ece77
FLUTTER := $(BIN)/flutter
DART := $(BIN)/dart
# The Flutter and Dart tools send no usage data from this repo. `flutter` reads the
# first variable, `dart` (and what it starts: pub, the skills CLI, the development
# service of `flutter test`) the second.
export FLUTTER_SUPPRESS_ANALYTICS := true
export DASH__SUPPRESS_ANALYTICS := true

$(BIN)/.flutter-$(FLUTTER_VERSION):
	@mkdir -p $(BIN)
	@rm -f $(BIN)/.flutter-[0-9]*
	@echo "installing flutter $(FLUTTER_VERSION)"
	@$(dir $(BIN))scripts/install-flutter.sh $(FLUTTER_VERSION) $(FLUTTER_REVISION)
	@touch $@
TOOLS += $(BIN)/.flutter-$(FLUTTER_VERSION)

# Chrome for Testing and the chromedriver of the same version, for the web end-to-end
# tests (`make e2e` installs them; they are not part of `make setup`). An archive is
# refused unless its SHA-256 matches the pin for this platform. Google publishes no
# checksums: on an update, download each archive and pin the output of `shasum -a 256`.
# renovate: datasource=custom.chrome-for-testing depName=chrome-for-testing
CHROME_VERSION := 159.0.8154.112
CHROME_SHA256_mac-arm64 := 5e17989f49537c43cc79c976d395f59fdae24d3e5c819922fd7ead662d9ad743
CHROME_SHA256_mac-x64 := 01d22a50096e9d46979845ec0b71ae54c2bc13334a474575ef7c7bd3f6c3a2dd
CHROME_SHA256_linux64 := 6b10f4a9d82f26bff4c2ad4884f3ff955245de7cd8c9ec0745eee485fdd2f4eb
CHROME_SHA256_linux-arm64 := e843c235a8544e90d5db31d8113d49b3cffc40e57e3701280791a455c2994b5d
CHROMEDRIVER_SHA256_mac-arm64 := 6f062480a6263d08979307e794abdc329db52bed031a4813d708dc12c46a4730
CHROMEDRIVER_SHA256_mac-x64 := a5e7b2b5ed907cffa6f0526fd6b5a242f9b81be1e844794e41e6d548676a5f48
CHROMEDRIVER_SHA256_linux64 := 98c73c3882ea75f7783d6e746ce5e9d03e81132a28c40394e68a52859acd9fa2
CHROMEDRIVER_SHA256_linux-arm64 := 2e8fe68aceaf8dbcb2333ea7340f94e7c1804cbab17cb425b14da5dba5ddf8af
CHROME_PLATFORM := $(if $(filter darwin,$(HOST_OS)),mac-$(HOST_ARCH),$(if $(filter x64,$(HOST_ARCH)),linux64,linux-arm64))

$(BIN)/.chrome-$(CHROME_VERSION):
	@mkdir -p $(BIN)
	@rm -f $(BIN)/.chrome-[0-9]*
	@echo "installing chrome for testing $(CHROME_VERSION)"
	@test -n "$(CHROME_SHA256_$(CHROME_PLATFORM))" || { echo "chrome: no pinned checksum for $(CHROME_PLATFORM); add one to tools.mk"; exit 1; }
	@test -n "$(CHROMEDRIVER_SHA256_$(CHROME_PLATFORM))" || { echo "chromedriver: no pinned checksum for $(CHROME_PLATFORM); add one to tools.mk"; exit 1; }
	@$(dir $(BIN))scripts/install-chrome.sh $(CHROME_VERSION) $(CHROME_PLATFORM) \
		$(CHROME_SHA256_$(CHROME_PLATFORM)) $(CHROMEDRIVER_SHA256_$(CHROME_PLATFORM))
	@touch $@

.PHONY: tools
tools: $(TOOLS)
