# The single entry point for humans and agents. `make help` lists the targets.

# Use the full Xcode even if xcode-select still points at the Command Line Tools.
ifneq (,$(findstring CommandLineTools,$(shell xcode-select -p 2>/dev/null)))
ifneq (,$(wildcard /Applications/Xcode.app/Contents/Developer))
export DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
endif
endif

PACKAGE      := Packages/WholeKit
PROJECT      := Whole.xcodeproj
DERIVED      := .build/xcode
CONFIG       ?= Debug
APP          := $(DERIVED)/Build/Products/$(CONFIG)/Whole.app
EXEC         := $(CURDIR)/$(APP)/Contents/MacOS/Whole
BINDIR       ?= $(HOME)/.local/bin
export BINDIR
FORMAT_PATHS := Packages App CLI AwakeHelper
XCODEBUILD   := xcodebuild -project $(PROJECT) -scheme Whole -destination "platform=macOS,arch=arm64" -configuration $(CONFIG) -derivedDataPath $(DERIVED)

.PHONY: help bootstrap gen build test fmt lint ci run install clean

help: ## List targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  make %-14s %s\n", $$1, $$2}'

bootstrap: ## Install pinned tools (XcodeGen via Mint)
	@command -v mint >/dev/null || { echo "Install Mint first: brew install mint"; exit 1; }
	mint bootstrap

gen: ## Generate Whole.xcodeproj from project.yml
	mint run xcodegen generate --quiet

build: gen ## Build the app (CONFIG=Debug|Release)
	$(XCODEBUILD) build -quiet

test: ## Run the WholeKit tests
	# Keep filesystem-heavy fixtures from starving deadline-sensitive IPC tests.
	swift test --package-path $(PACKAGE) --no-parallel

fmt: ## Format all Swift sources in place
	xcrun swift-format format --in-place --recursive $(FORMAT_PATHS)

lint: ## Fail if any Swift source isn't formatted, or a view slips out of the design system (scripts/lint-design.sh)
	xcrun swift-format lint --strict --recursive $(FORMAT_PATHS)
	@scripts/lint-design.sh
	@if test -d "$(LANDING)" || test "$(LANDING)" != Landing; then $(MAKE) design-check; \
	else bash scripts/design/export.sh >/dev/null && echo "Checked chat palette. For website checks set LANDING to the site's Landing directory."; fi

LANDING ?= Landing
export LANDING
SCHEME ?= light
PAGE ?= Color
.PHONY: gallery design-sync design-check design-live

gallery: ## Open the Swift gallery (PAGE=Agent SCHEME=dark)
	$(MAKE) build CONFIG=Debug
	open -n "$(DERIVED)/Build/Products/Debug/Whole.app" --args -WholeDebugGallery "$(SCHEME)" -WholeDebugGalleryPage "$(PAGE)"

design-sync: ## Export Swift colors, gauge ticks and metrics to the website
	@bash scripts/design/check.sh sync

design-check: ## Check the chat palette, website CSS and WebKit demo
	@bash scripts/design/check.sh check

design-live: ## Compare the public website's design.css to this checkout
	@bash scripts/design/check.sh live

ci: ## Run the CI job on this Mac: a clean, unsigned checkout of HEAD (REV= another commit, CI_CLEAN=1 from scratch)
	@scripts/ci.sh $(REV)

run: build ## Build, then launch through LaunchServices (never run the binary directly)
	@# Stop the running copy of this bundle: processes named Whole whose launch path (argv[0], which
	@# LaunchServices sets to the full path) equals $(EXEC) as a plain string. No regex, so a debugger
	@# holding the path as an argument is left alone.
	@pids() { for p in $$(pgrep -x Whole); do [ "$$(ps -o comm= -p $$p)" = "$(EXEC)" ] && echo $$p; done; }; \
	kill $$(pids) 2>/dev/null; \
	for i in $$(seq 50); do [ -z "$$(pids)" ] && break; sleep 0.1; done; \
	[ -z "$$(pids)" ] || { echo "Whole is still running after 5 s, not relaunching." >&2; exit 1; }
	open "$(APP)"

install: ## Install a signed Release build to /Applications, link `whole` into BINDIR (~/.local/bin) and link the skill
	@# Refuses without Config/Signing.local.xcconfig: an unsigned or ad-hoc build resets Full Disk Access.
	@scripts/install.sh check-config
	$(MAKE) build CONFIG=Release
	@scripts/install.sh install "$(DERIVED)/Build/Products/Release/Whole.app"

clean: ## Remove build output and the generated project
	rm -rf .build $(PROJECT) $(PACKAGE)/.build
