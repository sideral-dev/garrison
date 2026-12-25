SHELL := /bin/sh
.DEFAULT_GOAL := help

include ../tools.mk

SDK := $(BIN)/.flutter-$(FLUTTER_VERSION)
OSV_SCANNER := $(BIN)/osv-scanner
ENGINE = $(shell ../scripts/container-engine.sh)
TRIVY_QUIET := -e TRIVY_DISABLE_TELEMETRY=true -e TRIVY_SKIP_VERSION_CHECK=true

# Compiled into the app (--dart-define), so they ship to every client: never a secret.
# The version names the release in error reports.
APP_VERSION := $(shell sed -n 's/^version: //p' pubspec.yaml)
VERSION_DEFINE = --dart-define=APP_VERSION=$(APP_VERSION)
# Application identifier (reverse-domain form, RFC 8252 section 7.1) and native OIDC
# callback scheme. Override APP_ID for a fork or custom-signed build; override
# AUTH_CALLBACK_SCHEME independently to connect a custom-signed build to a server using
# another scheme (such as the default).
APP_ID ?= dev.sideral.garrison
AUTH_CALLBACK_SCHEME ?= $(APP_ID)
APP_ENV = GARRISON_APP_ID=$(APP_ID) GARRISON_AUTH_CALLBACK_SCHEME=$(AUTH_CALLBACK_SCHEME)
SCHEME_DEFINE = --dart-define=AUTH_CALLBACK_SCHEME=$(AUTH_CALLBACK_SCHEME)
# The server a development build starts with: the API of `make up` and `make
# dev-backend`. The release web build is given none (it talks to the origin it is
# loaded from), and a release for a device is given one only when it is made for one
# server; otherwise the person names the server in the app.
API_URL ?= http://localhost:8080
DEFINES = --dart-define=API_URL=$(API_URL) $(VERSION_DEFINE) $(SCHEME_DEFINE)
# The port `make dev-web` serves on. The local API allows this origin (backend/dev.env).
DEV_WEB_PORT ?= 8081

# The e2e stack's API (compose profile e2e) and the port its web origin is allowed on.
E2E_API_URL ?= http://localhost:18080
E2E_WEB_PORT ?= 18081
# The same API as an Android emulator sees it: 10.0.2.2 is the host.
E2E_DEVICE_API_URL ?= http://10.0.2.2:18080
# Names one end-to-end run in the error it reports, so the run's report can be found.
E2E_RUN_ID ?= local

# Where the release web build goes, and what the API of the e2e stack serves (compose.yaml).
# Not build/web: the Flutter tools compile every `flutter drive` and `flutter run` of a
# WebAssembly or profile web app into that folder, and would replace the release build
# under a running API.
WEB_BUILD := build/web-release

# Share of lines in hand-written code that tests must execute. Lowering it needs
# operator approval. Generated code is not counted.
COVERAGE_MIN := 90
# Web size budgets, uncompressed: the app compiled to WebAssembly (main.dart.wasm, what
# Chromium, Safari 26.2+ and Firefox 147+ load) and to JavaScript (main.dart.js, what
# older browsers and those without the required WebAssembly features load). Raising
# either needs operator approval.
WASM_BUDGET_KB := 2900
BUNDLE_BUDGET_KB := 3600
# Size budget of each release APK. The build makes one per ABI (armeabi-v7a, arm64-v8a,
# x86_64): that file is what one device downloads and installs, so it is what is
# measured; the APK for all ABIs at once is three times as large and nobody's download.
# Measured: 16809 KB (armeabi-v7a), 18957 KB (arm64-v8a), 20227 KB (x86_64).
# Raising it needs operator approval.
APK_BUDGET_KB := 22000
# Size budget of the release Linux bundle: every file of build/linux/<arch>/release/bundle.
# Measured: 24908 KB on arm64; x64 was not measured and is expected a little larger.
# Raising it needs operator approval.
LINUX_BUNDLE_BUDGET_KB := 28000

# Performance budgets of `make perf-device` (Android) and `make perf-desktop` (Linux),
# in milliseconds, in profile mode. They are set from what an emulator and a container
# with a software renderer measured on a busy laptop, with about three times that as
# headroom: they catch a gross regression anywhere, and say nothing about real speed,
# which is measured on a real device. Raising one needs operator approval.
# Start: from the engine's start to the first frame on screen, the median of START_RUNS.
# Measured medians: 435 to 660 ms on the emulator (single starts 375 to 3272, the slow
# ones right after its boot), 113 to 164 ms in the container.
START_RUNS ?= 5
START_BUDGET_MS_ANDROID := 2000
START_BUDGET_MS_LINUX := 400
# Frames of the main flows (integration_test/perf_test.dart): the 90th and the 99th
# percentile of the time to build a frame and of the time to draw (raster) it.
# Measured on the emulator, over seven runs: build 5.3 to 8.6 and 25 to 44, raster 62
# to 106 and 88 to 244. In the container, over six: build 1.3 to 1.4 and 3.0 to 4.7,
# raster 30 to 33 and 48 to 59. Neither draws with a GPU, hence the raster times.
FRAME_BUILD_P90_BUDGET_MS_ANDROID := 20
FRAME_BUILD_P99_BUDGET_MS_ANDROID := 100
FRAME_RASTER_P90_BUDGET_MS_ANDROID := 250
FRAME_RASTER_P99_BUDGET_MS_ANDROID := 500
FRAME_BUILD_P90_BUDGET_MS_LINUX := 5
FRAME_BUILD_P99_BUDGET_MS_LINUX := 12
FRAME_RASTER_P90_BUDGET_MS_LINUX := 100
FRAME_RASTER_P99_BUDGET_MS_LINUX := 180
# The budgets of one platform, as tool/perf_check.dart takes them: $(call perf-budgets,ANDROID)
perf-budgets = START_BUDGET_MS_$(1)=$(START_BUDGET_MS_$(1)) \
	FRAME_BUILD_P90_BUDGET_MS_$(1)=$(FRAME_BUILD_P90_BUDGET_MS_$(1)) FRAME_BUILD_P99_BUDGET_MS_$(1)=$(FRAME_BUILD_P99_BUDGET_MS_$(1)) \
	FRAME_RASTER_P90_BUDGET_MS_$(1)=$(FRAME_RASTER_P90_BUDGET_MS_$(1)) FRAME_RASTER_P99_BUDGET_MS_$(1)=$(FRAME_RASTER_P99_BUDGET_MS_$(1))

# The official skills CLI (package:skills), run without adding it to the app.
# renovate: datasource=dart depName=skills
SKILLS_VERSION := 1.1.0

SOURCES := lib test testing tool integration_test test_driver
# Written by `flutter gen-l10n`; `make generate-check` fails when they are stale.
GENERATED_L10N := lib/l10n/app_localizations*.dart
DEADCODE_EXCLUDE := {**/*.g.dart,lib/l10n/**}
# The ID of the Android device or emulator to use: DEVICE, or the first one connected.
ANDROID_DEVICE = $${DEVICE:-$$($(FLUTTER) devices 2>/dev/null | awk -F '•' '$$3 ~ /android/ {gsub(/ /, "", $$2); print $$2; exit}')}

.PHONY: help
help: ## List the targets
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z0-9_-]+:.*## / {printf "  %-16s %s\n", $$1, $$2}' Makefile

.PHONY: install
install: $(SDK) ## Install dependencies exactly as locked
	@$(FLUTTER) pub get --enforce-lockfile >install.log 2>&1 \
		|| { cat install.log; echo "frontend: pubspec.lock does not match pubspec.yaml. Resolve on purpose with: flutter pub get"; exit 1; }

.PHONY: generate
generate: $(SDK) ## Regenerate the API models, the pseudo-language and the localizations
	@$(DART) run tool/generate_api.dart
	@$(DART) run tool/pseudo_l10n.dart
	@$(FLUTTER) gen-l10n >/dev/null

.PHONY: generate-check
generate-check: $(SDK) ## Fail when a generated file is stale
	@$(DART) run tool/generate_api.dart --check
	@$(DART) run tool/pseudo_l10n.dart --check
	@before=$$(cat $(GENERATED_L10N) | shasum -a 256); $(FLUTTER) gen-l10n >/dev/null; \
	if [ "$$before" != "$$(cat $(GENERATED_L10N) | shasum -a 256)" ]; then \
		echo "frontend: the generated localizations were stale. They are regenerated now: review them and run the check again."; exit 1; \
	fi

.PHONY: deps-check
deps-check: $(SDK) ## Fail when a dependency is not pinned exactly
	@$(DART) run tool/check_pins.dart

.PHONY: deps-age
deps-age: $(SDK) ## Fail when a locked version is younger than 7 days, Dart, Flutter and Google teams aside (asks pub.dev)
	@$(DART) run tool/deps_age.dart

.PHONY: add
add: $(SDK) ## Add a package pinned exactly, with its agent skills: make add PACKAGE=<name> (DEV=1 for a dev dependency)
	@test -n "$(PACKAGE)" || { echo "usage: make add PACKAGE=<name> [DEV=1]"; exit 1; }
	@$(FLUTTER) pub add $(if $(DEV),dev:)$(PACKAGE) >/dev/null
	@$(DART) run tool/check_pins.dart --pin
	@$(FLUTTER) pub get >/dev/null
	@$(MAKE) --no-print-directory skills

.PHONY: skills
skills: $(SDK) ## Install or update the official Flutter and Dart skills and the skills of dependencies
	@$(DART) run skills@$(SKILLS_VERSION) get --all --agent generic

.PHONY: fonts
fonts: $(SDK) ## Download the web engine's fallback fonts into web/fallback-fonts, each checked against web_fonts.lock
	@$(DART) run tool/fallback_fonts.dart $(BIN)/flutter-sdk

.PHONY: fonts-lock
fonts-lock: $(SDK) ## Rewrite web_fonts.lock from the pinned Flutter SDK's font list (after a Flutter update)
	@$(DART) run tool/fallback_fonts.dart $(BIN)/flutter-sdk --lock

.PHONY: gradle-lock
gradle-lock: $(SDK) ## Rewrite android/gradle/verification-metadata.xml, the SHA-256 of every artifact the Android builds download (after an update of Flutter, Gradle, the Android Gradle plugin, Kotlin or a package with Android code). Needs JDK 17 (JAVA_HOME) and the Android SDK (ANDROID_HOME)
	@# Gradle records what a build downloads: each build mode is built once, every task run
	@# again, starting from no file so that nothing stale stays trusted, and with an empty
	@# Gradle home as in CI (from a filled cache Gradle leaves out files a first download
	@# needs, and CI fails). The last step adds the artifacts of the other operating
	@# systems (android/gradle/lock-platforms.init.gradle.kts).
	@lock=android/gradle/verification-metadata.xml; old=android/.gradle/verification-metadata.old.xml; \
	home=$$(mktemp -d) || exit 1; trap 'rm -rf "$$home"' EXIT; \
	mkdir -p android/.gradle; rm -f $$old; if [ -f $$lock ]; then mv $$lock $$old; fi; \
	( export GRADLE_USER_HOME="$$home"; \
		for entry in debug:assembleDebug profile:assembleProfile release:assembleRelease; do \
			$(FLUTTER) build apk --config-only --$${entry%%:*} || exit 1; \
			(cd android && ./gradlew --no-daemon --console=plain --write-verification-metadata sha256 --rerun-tasks $${entry#*:}) || exit 1; \
		done; \
		cd android && ./gradlew --no-daemon --console=plain --write-verification-metadata sha256 \
			--init-script gradle/lock-platforms.init.gradle.kts lockOtherPlatforms \
	) >gradle-lock.log 2>&1 \
		|| { rm -f $$lock; if [ -f $$old ]; then mv $$old $$lock; fi; tail -n 60 gradle-lock.log; \
			echo "frontend: could not write $$lock, which is as it was (full output: frontend/gradle-lock.log)."; exit 1; }; \
	rm -f $$old; echo "gradle lock: $$(grep -c '<artifact ' $$lock) artifacts in frontend/$$lock. Review what changed."

.PHONY: fmt
fmt: $(SDK) ## Format the code
	@$(DART) format $(SOURCES) >/dev/null

.PHONY: fmt-check
fmt-check: $(SDK) ## Fail when a file is not formatted
	@$(DART) format --output=none --set-exit-if-changed $(SOURCES) >fmt.log 2>&1 \
		|| { grep -v '^Formatted' fmt.log; echo "frontend: unformatted files. Run: make -C frontend fmt"; exit 1; }

.PHONY: lint
lint: $(SDK) ## Static analysis, infos fatal, then the extra rules of dart_code_linter (config: analysis_options.yaml)
	@$(FLUTTER) analyze --fatal-infos --fatal-warnings >lint.log 2>&1 \
		|| { cat lint.log; echo "frontend: analysis failed. Fix the code; do not weaken analysis_options.yaml."; exit 1; }
	@$(DART) run tool/lint_metrics.dart analyze $(SOURCES) --exclude="$(DEADCODE_EXCLUDE)" \
		--fatal-style --fatal-performance --fatal-warnings >lint.log 2>&1 \
		|| { grep -vE 'Analyzing|Processing|^$$' lint.log; echo "frontend: analysis failed. Fix the code; do not weaken analysis_options.yaml."; exit 1; }

.PHONY: i18n-check
i18n-check: $(SDK) ## Missing, unknown or unused translation keys
	@$(DART) run tool/check_l10n.dart

.PHONY: deadcode
deadcode: $(SDK) ## Fail on unused files, declarations and members (dart_code_linter)
	@$(DART) run tool/lint_metrics.dart check-unused-files lib --exclude="$(DEADCODE_EXCLUDE)" --fatal-unused >deadcode.log 2>&1 \
		|| { grep -vE 'Checking|^$$' deadcode.log; echo "frontend: unused files. Delete them."; exit 1; }
	@# A *_web.dart file is reached through a conditional import, which the tool does not follow.
	@$(DART) run tool/lint_metrics.dart check-unused-code lib --exclude="{**/*.g.dart,lib/l10n/**,**/*_web.dart}" \
		--analyze-public-members --analyze-private-members --fatal-unused >deadcode.log 2>&1 \
		|| { grep -vE 'Checking|^$$' deadcode.log; echo "frontend: unused code. Delete it."; exit 1; }

.PHONY: test
test: $(SDK) ## Unit and widget tests in random order; enforces the coverage floor
	@# The Sentry SDK reads these from the process. The tests of the crash reports prove
	@# that none of them changes where a report goes or what it says.
	@SENTRY_DSN=https://key@sentry-from-the-environment.invalid/9 SENTRY_RELEASE=release-from-the-environment \
	SENTRY_ENVIRONMENT=environment-from-the-environment SENTRY_DIST=dist-from-the-environment \
	$(FLUTTER) test --coverage --test-randomize-ordering-seed=random --reporter failures-only >test.log 2>&1 \
		|| { grep -v '^#[0-9]' test.log; echo "frontend: tests failed (full output: frontend/test.log)."; exit 1; }
	@$(DART) run tool/check_coverage.dart $(COVERAGE_MIN)

.PHONY: audit
audit: $(BIN)/.osv-scanner-$(OSV_SCANNER_VERSION) ## Fail on known vulnerabilities in the locked dependencies (osv-scanner)
	@$(OSV_SCANNER) scan source --lockfile pubspec.lock >audit.log 2>&1 \
		|| { cat audit.log; echo "frontend: vulnerable dependencies. Upgrade them."; exit 1; }

.PHONY: build-web
build-web: $(SDK) fonts ## Release web build into build/web-release for any server: WebAssembly with a JavaScript fallback, files named by their content, CSP, a .gz next to each file worth compressing
	@# No API_URL: the app talks to the origin it is loaded from. --web-content-hash names
	@# the entrypoints and assets by their content, so the server can let them be cached
	@# for good; --no-deprecated-js-interop makes a deprecated browser library a compile error.
	@$(FLUTTER) build web --release --wasm --no-web-resources-cdn --web-content-hash --no-deprecated-js-interop \
		--output $(WEB_BUILD) $(VERSION_DEFINE) >build.log 2>&1 \
		|| { cat build.log; echo "frontend: web build failed."; exit 1; }
	@$(DART) run tool/web_csp.dart $(WEB_BUILD)
	@$(DART) run tool/web_gzip.dart $(WEB_BUILD)

.PHONY: image
image: ## Build the container image localhost/garrison-web:dev (requires build/web-release)
	@test -f $(WEB_BUILD)/index.html || { echo "frontend: $(WEB_BUILD)/index.html missing. Run: make -C frontend build-web"; exit 1; }
	@$(ENGINE) build --quiet -t localhost/garrison-web:dev --build-arg VERSION=$(APP_VERSION) -f Dockerfile .. >/dev/null

.PHONY: image-scan
image-scan: image ## Fail on fixable high or critical vulnerabilities in the web image; SBOM to reports/
	@mkdir -p reports
	@$(ENGINE) save localhost/garrison-web:dev -o reports/image.tar
	@$(ENGINE) run --rm $(TRIVY_QUIET) -v "$(CURDIR)/reports:/reports:ro,z" -v garrison-trivy-cache:/root/.cache/trivy $(TRIVY_IMAGE) \
		image --quiet --input /reports/image.tar --ignore-unfixed --severity HIGH,CRITICAL --exit-code 1 >reports/image-scan.txt 2>&1 \
		|| { cat reports/image-scan.txt; rm -f reports/image.tar; echo "image: fixable high or critical vulnerabilities in garrison-web."; exit 1; }
	@$(ENGINE) run --rm $(TRIVY_QUIET) -v "$(CURDIR)/reports:/reports:ro,z" -v garrison-trivy-cache:/root/.cache/trivy $(TRIVY_IMAGE) \
		image --quiet --input /reports/image.tar --format cyclonedx >reports/garrison-web.sbom.cdx.json
	@rm -f reports/image.tar
	@echo "image: no fixable high or critical vulnerabilities; SBOM: frontend/reports/garrison-web.sbom.cdx.json"

.PHONY: build-android
build-android: build-android-debug ## Debug APK, to prove the project builds as it is developed, then the release APKs, one per ABI, each within APK_BUDGET_KB. Needs JDK 17 (JAVA_HOME) and the Android SDK (ANDROID_HOME)
	@$(MAKE) --no-print-directory build-android-release GARRISON_ALLOW_DEBUG_SIGNING=true

.PHONY: build-android-debug
build-android-debug: $(SDK) ## Debug APK only
	@$(APP_ENV) $(FLUTTER) build apk --debug $(DEFINES) >build-android.log 2>&1 \
		|| { tail -n 60 build-android.log; echo "frontend: Android build failed (full output: frontend/build-android.log). A 'Dependency verification failed' after an update: make gradle-lock, review the change, build again."; exit 1; }
	@echo "android build ok"

.PHONY: build-android-release
build-android-release: $(SDK) ## Release APKs for any server, one per ABI, then their size budget (requires GARRISON_ANDROID_KEYSTORE_PATH unless GARRISON_ALLOW_DEBUG_SIGNING=true)
	@# An APK of an earlier build, for an ABI this one no longer makes, is not judged.
	@rm -f build/app/outputs/flutter-apk/app-*-release.apk
	@$(APP_ENV) GARRISON_ALLOW_DEBUG_SIGNING="$${GARRISON_ALLOW_DEBUG_SIGNING:-}" $(FLUTTER) build apk --release --split-per-abi --obfuscate --split-debug-info=build/app/outputs/symbols $(VERSION_DEFINE) $(SCHEME_DEFINE) >>build-android.log 2>&1 \
		|| { tail -n 60 build-android.log; echo "frontend: Android release build failed (full output: frontend/build-android.log). A 'Dependency verification failed' after an update: make gradle-lock, review the change, build again."; exit 1; }
	@$(MAKE) --no-print-directory apk-budget

.PHONY: apk-budget
apk-budget: ## Fail when a release APK is over APK_BUDGET_KB
	@status=0; found=0; \
	for apk in build/app/outputs/flutter-apk/app-*-release.apk; do \
		test -f "$$apk" || continue; found=1; \
		size=$$(wc -c < "$$apk" | awk '{printf "%d", $$1 / 1024}'); \
		if [ "$$size" -gt "$(APK_BUDGET_KB)" ]; then \
			echo "frontend: $${apk##*/} is $${size} KB, over the budget of $(APK_BUDGET_KB) KB. Find what grew: raising APK_BUDGET_KB needs operator approval."; status=1; \
		fi; \
		echo "android build $${apk##*/} $${size} KB (budget $(APK_BUDGET_KB) KB)"; \
	done; \
	[ "$$found" -eq 1 ] || { echo "frontend: build/app/outputs/flutter-apk holds no release APK per ABI. Run: make -C frontend build-android-release"; exit 1; }; \
	exit $$status

.PHONY: build-linux
build-linux: $(SDK) ## Release Linux bundle for any server, within LINUX_BUNDLE_BUDGET_KB. On Linux only: needs a C++ toolchain, GTK and libsecret
	@$(APP_ENV) $(FLUTTER) build linux --release $(VERSION_DEFINE) $(SCHEME_DEFINE) >build-linux.log 2>&1 \
		|| { tail -n 60 build-linux.log; echo "frontend: Linux build failed (full output: frontend/build-linux.log)."; exit 1; }
	@$(MAKE) --no-print-directory linux-bundle-budget

.PHONY: linux-bundle-budget
linux-bundle-budget: ## Fail when the release Linux bundle is over LINUX_BUNDLE_BUDGET_KB
	@set -- build/linux/*/release/bundle; \
	{ [ $$# -eq 1 ] && [ -d "$$1" ]; } || { echo "frontend: build/linux must hold exactly one release bundle. Run: make -C frontend build-linux"; exit 1; }; \
	size=$$(find "$$1" -type f -exec cat {} + | wc -c | awk '{printf "%d", $$1 / 1024}'); \
	echo "linux build $$1 $${size} KB (budget $(LINUX_BUNDLE_BUDGET_KB) KB)"; \
	if [ "$$size" -gt "$(LINUX_BUNDLE_BUDGET_KB)" ]; then \
		echo "frontend: the Linux bundle is $${size} KB, over the budget of $(LINUX_BUNDLE_BUDGET_KB) KB. Find what grew: raising LINUX_BUNDLE_BUDGET_KB needs operator approval."; exit 1; \
	fi

.PHONY: bundle-budget
bundle-budget: $(SDK) ## Fail when the web build grows past its budgets, lacks the WebAssembly build, its compressed copies or its CSP
	@$(DART) run tool/web_csp.dart --check $(WEB_BUILD)
	@# The build names each entrypoint by its content: main.dart.<hash>.wasm, main.dart.<hash>.js.
	@status=0; \
	for entry in wasm:$(WASM_BUDGET_KB):WASM_BUDGET_KB js:$(BUNDLE_BUDGET_KB):BUNDLE_BUDGET_KB; do \
		extension=$${entry%%:*}; rest=$${entry#*:}; budget=$${rest%%:*}; name=$${rest#*:}; \
		set -- $(WEB_BUILD)/main.dart.*.$$extension; \
		{ [ $$# -eq 1 ] && [ -f "$$1" ]; } || { echo "frontend: $(WEB_BUILD) must hold exactly one main.dart.<hash>.$$extension. Run: make -C frontend build-web"; exit 1; }; \
		test -f "$$1.gz" || { echo "frontend: $$1 has no .gz next to it. Run: make -C frontend build-web"; exit 1; }; \
		size=$$(wc -c < "$$1" | awk '{printf "%d", $$1 / 1024}'); \
		if [ "$$size" -gt "$$budget" ]; then \
			echo "frontend: $$1 is $${size} KB, over the budget of $${budget} KB. Find what grew before raising $$name."; status=1; \
		fi; \
		echo "web build $${1##*/} $${size} KB (budget $${budget} KB)"; \
	done; exit $$status

.PHONY: check-fast
check-fast: generate-check deps-check fmt-check lint i18n-check deadcode test ## Generated code, pins, format, analysis, translations, dead code, tests with the coverage floor

.PHONY: check
check: check-fast audit deps-age build-web bundle-budget ## Everything that gates a frontend change

.PHONY: dev-web
dev-web: $(SDK) fonts ## Run the app in Chrome with hot reload
	@$(FLUTTER) run -d chrome --no-web-resources-cdn --web-browser-flag=--disable-component-update --web-port $(DEV_WEB_PORT) $(DEFINES)

.PHONY: dev-android
dev-android: $(SDK) ## Run the app on an Android device or emulator: make dev-android [DEVICE=<id>] (an emulator reaches the host API at 10.0.2.2)
	@device="$(ANDROID_DEVICE)"; \
	test -n "$$device" || { echo "frontend: no Android device or emulator is connected."; exit 1; }; \
	$(APP_ENV) $(FLUTTER) run -d "$$device" $(DEFINES)

.PHONY: dev-desktop
dev-desktop: $(SDK) ## Run the app as a desktop app on this machine
	@if [ "$(HOST_OS)" = "darwin" ]; then \
		if [ "$(APP_ID)" != "dev.sideral.garrison" ]; then \
			printf 'GARRISON_APP_ID = %s\n' "$(APP_ID)" > macos/Runner/Configs/AppId.local.xcconfig; \
		else \
			rm -f macos/Runner/Configs/AppId.local.xcconfig; \
		fi; \
	fi
	@$(APP_ENV) $(FLUTTER) run -d $(subst darwin,macos,$(HOST_OS)) $(DEFINES)

.PHONY: e2e
e2e: $(SDK) $(BIN)/.chrome-$(CHROME_VERSION) fonts ## End-to-end tests in Chrome, compiled to JavaScript and then to WebAssembly. Use `make e2e` at the root: it starts the e2e stack
	@for compiler in js wasm; do \
		BIN=$(BIN) E2E_API_URL=$(E2E_API_URL) E2E_WEB_PORT=$(E2E_WEB_PORT) E2E_RUN_ID=$(E2E_RUN_ID) \
			tool/e2e_web.sh $$compiler >e2e-$$compiler.log 2>&1 \
			|| { grep -vE '^#[0-9]|^\s*$$' e2e-$$compiler.log | tail -n 120; echo "frontend: end-to-end tests failed, compiled to $$compiler (full output: frontend/e2e-$$compiler.log)."; exit 1; }; \
		echo "e2e ($$compiler): $$(grep -E 'All tests passed|tests? passed' e2e-$$compiler.log | tail -n 1)"; \
	done

.PHONY: e2e-device
e2e-device: $(SDK) ## The end-to-end tests on a running Android emulator or device, with a stand-in for its browser in single sign-on: make e2e-device [DEVICE=<id>]. Needs the e2e stack
	@device="$(ANDROID_DEVICE)"; \
	test -n "$$device" || { echo "frontend: no Android device or emulator is connected."; exit 1; }; \
	: >e2e-device.log; \
	BIN=$(BIN) E2E_API_URL=$(E2E_API_URL) E2E_DEVICE_API_URL=$(E2E_DEVICE_API_URL) \
		APP_ID=$(APP_ID) AUTH_CALLBACK_SCHEME=$(AUTH_CALLBACK_SCHEME) \
		tool/e2e_device_browser.sh "$$device" e2e-device.log >e2e-device-browser.log 2>&1 & browser=$$!; \
	status=0; \
	$(APP_ENV) $(FLUTTER) test integration_test/e2e_test.dart -d "$$device" \
		--dart-define=API_URL=$(E2E_DEVICE_API_URL) \
		$(SCHEME_DEFINE) \
		--dart-define=E2E_STAND_IN_BROWSER=true \
		--dart-define=E2E_RUN_ID=$(E2E_RUN_ID) --reporter failures-only >>e2e-device.log 2>&1 || status=1; \
	kill $$browser 2>/dev/null; \
	if [ $$status -ne 0 ]; then \
		grep -v '^#[0-9]' e2e-device.log | tail -n 120; \
		echo "--- the stand-in browser (frontend/e2e-device-browser.log)"; cat e2e-device-browser.log; \
		echo "frontend: end-to-end tests failed on the device (full output: frontend/e2e-device.log)."; exit 1; \
	fi
	@tail -n 1 e2e-device.log

.PHONY: e2e-desktop
e2e-desktop: $(SDK) ## The end-to-end tests as a Linux desktop app, under a virtual display with a keyring and a stand-in for the system browser in single sign-on. Needs the e2e stack
	@BIN=$(BIN) E2E_API_URL=$(E2E_API_URL) E2E_RUN_ID=$(E2E_RUN_ID) tool/e2e_desktop.sh >e2e-desktop.log 2>&1 \
		|| { grep -v '^#[0-9]' e2e-desktop.log | tail -n 120; echo "frontend: end-to-end tests failed on Linux desktop (full output: frontend/e2e-desktop.log)."; exit 1; }
	@grep -E 'tests? passed' e2e-desktop.log | tail -n 1

.PHONY: perf-device
perf-device: $(SDK) ## Start-up time and frame times in profile mode on a running Android emulator or device, against the *_ANDROID budgets: make perf-device [DEVICE=<id>]. Needs nothing else running
	@device="$(ANDROID_DEVICE)"; \
	test -n "$$device" || { echo "frontend: no Android device or emulator is connected."; exit 1; }; \
	BIN=$(BIN) START_RUNS=$(START_RUNS) APP_VERSION=$(APP_VERSION) tool/perf.sh android "$$device" >perf-android.log 2>&1 \
		|| { grep -v '#[0-9]' perf-android.log | tail -n 60; echo "frontend: the performance run failed on the device, before anything was measured (full output: frontend/perf-android.log)."; exit 1; }
	@$(DART) run tool/perf_check.dart android build/perf/android $(call perf-budgets,ANDROID)

.PHONY: perf-desktop
perf-desktop: $(SDK) ## Start-up time and frame times in profile mode as a Linux desktop app, under a virtual display, against the *_LINUX budgets. On Linux only. Needs nothing else running
	@dbus-run-session -- xvfb-run -a -s "-screen 0 1600x1024x24" \
		env BIN=$(BIN) START_RUNS=$(START_RUNS) APP_VERSION=$(APP_VERSION) tool/perf.sh linux linux >perf-linux.log 2>&1 \
		|| { grep -v '^#[0-9]' perf-linux.log | tail -n 60; echo "frontend: the performance run failed on Linux desktop, before anything was measured (full output: frontend/perf-linux.log)."; exit 1; }
	@$(DART) run tool/perf_check.dart linux build/perf/linux $(call perf-budgets,LINUX)

.PHONY: web-smoke
web-smoke: $(SDK) $(BIN)/.chrome-$(CHROME_VERSION) ## Release web build as the e2e API serves it, in Chrome: headers, cross-origin isolation, own origin only, WebAssembly and JavaScript, start-up time, CSP, single sign-on, cookie session, blocked storage. Needs the e2e stack, whose API serves build/web-release
	@# The build is not made here: the API mounted it when the stack started, and a new
	@# build would replace the folder under the running container.
	@test -f $(WEB_BUILD)/index.html || { echo "frontend: no web build. Use \`make e2e\` at the root: it builds, then starts the stack that serves it."; exit 1; }
	@BIN=$(BIN) E2E_API_URL=$(E2E_API_URL) WEB_BUILD=$(WEB_BUILD) $(DART) run tool/web_smoke.dart
