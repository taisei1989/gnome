# One entry point for humans, agents and CI. Needs Xcode 26.x (Swift 6.3 toolchain); `make test` also needs `jq`
# (macOS 26 ships /usr/bin/jq): scripts/test.sh reads the `.timing` tag from the event stream with it.
# Rules live in AGENTS.md; the architecture in docs/ARCHITECTURE.md and docs/adr/.
SHELL := /bin/sh

SWIFT_FLAGS   := --explicit-target-dependency-import-check error
SWIFT_SOURCES := Package.swift packages apps conformance/kit conformance/testhost tools

# The Xcode app (apps/macos, ADR 0002): one project, one derived-data dir, ad-hoc signing by default. SIGN_IDENTITY switches
# it (the release workflow passes its GNOME_SIGN_IDENTITY secret); Developer ID + notarization stay a human step.
# SWIFT_SUPPRESS_WARNINGS=NO is required: Xcode adds `-suppress-warnings` to package targets, which conflicts with the
# `-warnings-as-errors` that Package.swift gives every target (it only reaches package targets from the command line).
XCODE_PROJECT := apps/macos/Gnome.xcodeproj
XCODE_DERIVED := .build/xcode
SIGN_IDENTITY ?= -
# ENABLE_CODE_COVERAGE / CLANG_COVERAGE_MAPPING = NO: the Gnome scheme turns coverage on, and a Release binary built with it
# writes `default.profraw` (about 550 KB) into the working directory of whoever runs it. The agents run the embedded gnome-mcp
# from their project directories and the release workflow publishes this bundle, so it must never be instrumented. A scheme
# setting beats an xcconfig one (verified: Release.xcconfig = NO still left -profile-generate), the command line does not.
# GnomeAppTests fails when the built bundle carries profiling sections.
# XCODE_FLAGS: extra xcodebuild arguments. CI's app job turns on the compilation cache here; the release workflow never
# does, so a published bundle is always compiled from scratch.
XCODE_FLAGS   ?=
XCODEBUILD    := xcodebuild -project $(XCODE_PROJECT) -derivedDataPath $(XCODE_DERIVED) CODE_SIGN_IDENTITY="$(SIGN_IDENTITY)" SWIFT_SUPPRESS_WARNINGS=NO ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO $(XCODE_FLAGS)
APP_RELEASE   := $(XCODE_DERIVED)/Build/Products/Release/Gnome.app
APP_DEBUG     := $(XCODE_DERIVED)/Build/Products/Debug/Gnome.app

.PHONY: help bootstrap install-push-checks fmt fmt-lint lint build test check conformance mcp-release doctor app app-test run-dev run-fixture seed-dev install migrate release install-app

help:                 ## list the targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/'

bootstrap: install-push-checks  ## verify the toolchain, resolve packages, create the dev board dir, install git hooks
	@swift --version 2>&1 | grep -q 'Swift version 6\.[3-9]' || { echo "need Xcode 26.x / Swift 6.3+ (see swift --version)"; exit 1; }
	swift package resolve
	@command -v jq >/dev/null 2>&1 || echo "note: make test needs jq (macOS 26 ships /usr/bin/jq)"
	@mkdir -p .gnome-dev
	@echo "bootstrap ok (hooks: installed, dev board dir: .gnome-dev/)"

install-push-checks:  ## install shared Git hooks and the verified Gitleaks binary
	scripts/install-push-checks.sh

fmt:                  ## format in place (toolchain swift-format, .swift-format)
	swift format --in-place --recursive $(SWIFT_SOURCES)

fmt-lint:             ## what CI and the pre-commit hook run
	swift format lint --strict --recursive $(SWIFT_SOURCES)

lint:                 ## repo-checks: the rules the compiler cannot express (imports, layers, banned APIs, mcp-commands, ...)
	swift run repo-checks

build:                ## every target and test target, debug, zero warnings (warnings are errors in Package.swift)
	swift build --build-tests $(SWIFT_FLAGS)

# Two passes (scripts/test.sh): everything without the `.timing` tag in parallel, then the `.timing` tests alone and
# serially. A 3-core runner gives Swift concurrency three pool threads, and CPU-heavy suites beside a real-time test
# starved it (a 120 ms sleep took 6 s); a test that waits on real time or a deadline carries `.tags(.timing)`.
test:                 ## Swift Testing: unit tests, vectors, golden replay (a parallel pass, then the .timing tests alone)
	scripts/test.sh $(SWIFT_FLAGS)

check: fmt-lint lint  ## everything CI's "lint" and "swift" jobs do; run before every commit
	swift run repo-checks --self-test
	$(MAKE) build test

mcp-release:          ## release gnome-mcp (what agents run) and the conformance testhost
	swift build -c release --product gnome-mcp $(SWIFT_FLAGS)
	swift build -c release --product taskboard-testhost $(SWIFT_FLAGS)

conformance: mcp-release  ## replay the recorded protocol and verify loopback T3 transport
	python3 conformance/t3-loopback.py .build/release/taskboard-testhost
	GNOME_MCP_BIN=$(CURDIR)/.build/release/gnome-mcp swift test --filter BinaryReplayTests $(SWIFT_FLAGS)

doctor:               ## read-only diagnosis of THIS checkout (never touches ~/.taskboard or agent configs)
	@echo "swift:       $$(swift --version 2>&1 | head -1)"
	@echo "xcode:       $$(xcode-select -p)"
	@echo "hooksPath:   $$(git config core.hooksPath || echo 'unset: run make bootstrap')"
	@echo "dev board:   $$([ -d .gnome-dev ] && echo .gnome-dev/ || echo 'missing: run make bootstrap')"
	@echo "gnome-mcp:   $$([ -x .build/debug/gnome-mcp ] && echo .build/debug/gnome-mcp || echo 'not built: swift build --product gnome-mcp')"
	@swift package describe >/dev/null 2>&1 && echo "package:     manifest ok" || { echo "package:     manifest FAILED (swift package describe)"; exit 1; }

app:                  ## Release Gnome.app with the embedded gnome-mcp helper (xcodebuild, ad-hoc signed)
	$(XCODEBUILD) -scheme Gnome -configuration Release build
	@echo "built: $(APP_RELEASE)"

app-test:             ## Xcode tests of the Release bundle (helper embedded, Info.plist keys); scheme Gnome
	$(XCODEBUILD) -scheme Gnome -configuration Release -destination 'platform=macOS' test

seed-dev:             ## write .gnome-dev/board.json with the reference seed board (only if missing; FORCE=1 replaces it)
	@scripts/seed-dev-board.sh $(if $(FORCE),--force)

run-dev: seed-dev     ## build the Debug app and open it on the DEV board (.gnome-dev/board.json, seeded), never the live one
	$(XCODEBUILD) -scheme GnomeDebug -configuration Debug build
	open -n --env TASKBOARD_FILE=$(CURDIR)/.gnome-dev/board.json $(APP_DEBUG)

run-fixture:          ## build the Debug app and open it in inspect-only fixture mode (GNOME_FIXTURE=1: no store, no files)
	$(XCODEBUILD) -scheme GnomeDebug -configuration Debug build
	open -n --env GNOME_FIXTURE=1 $(APP_DEBUG)

install:              ## HUMAN ONLY (agents are denied): release gnome-mcp -> ~/.taskboard/bin (agent configs untouched)
	swift build -c release --product gnome-mcp
	.build/release/gnome-mcp install
	@echo "installed. Next: 'make migrate' (shadow-verify + register the agents; docs/MIGRATION.md)"

migrate:              ## HUMAN ONLY (agents are denied): install, doctor --shadow, register codex/claude personal/claude (asks first); WITH_APP=1 also installs Gnome.app
	scripts/migrate.sh $(if $(WITH_APP),--with-app,)

release:              ## HUMAN ONLY (agents are denied): VERSION=x.y.z bumps both version places, checks, commits "release: vX", tags vX, pushes (DRY_RUN=1, YES=1)
	@test -n "$(VERSION)" || { echo "usage: make release VERSION=x.y.z [DRY_RUN=1] [YES=1]"; exit 2; }
	scripts/release.sh $(if $(DRY_RUN),--dry-run) $(if $(YES),--yes) $(VERSION)

install-app:          ## latest GitHub release -> verify -> ~/Applications/Gnome.app -> open (writes only ~/Applications; DEST=, TAG=, NO_OPEN=1, DRY_RUN=1)
	scripts/install-app.sh $(if $(DEST),--dest $(DEST)) $(if $(TAG),--tag $(TAG)) $(if $(NO_OPEN),--no-open) $(if $(DRY_RUN),--dry-run)
