# SPDX-License-Identifier: GPL-2.0-or-later
# Everyday commands; `make` lists them. Releases: docs/RELEASING.md.

APP := .build/xcode/Build/Products/Debug/Macsima.app
XCODEBUILD := xcodebuild -project Macsima.xcodeproj -scheme Macsima -derivedDataPath .build/xcode \
	-destination 'platform=macOS,arch=arm64'

.DEFAULT_GOAL := help
.PHONY: help project script-given build run demo test verify keys uitest

help: ## List the commands
	@awk -F ':.*## ' '/^[a-z]+:.*## / { printf "  make %-8s %s\n", $$1, $$2 }' Makefile

project:
	@xcodegen generate --quiet

build: project ## Build the debug app
	$(XCODEBUILD) build
	@echo "Built $(APP)"

# -n opens a new copy: without it, a debug app that is already running would
# come to the front with the old code.
run: build ## Build and open the debug app (FILE=sheet.wxmx opens a worksheet)
	@open -n -a "$(CURDIR)/$(APP)" $(if $(FILE),"$(FILE)")

demo: build ## Build and open the worksheet with every cell and output kind
	@open -n "$(APP)" --args -MacsimaDemoWorksheet YES

test: ## Run the package's tests
	swift test

verify: ## Check that math images match their math
	swift run macsima-render verify

script-given:
	@test -n "$(SCRIPT)" || { echo "Usage: make keys SCRIPT=eval-basics [FILE=sheet.wxmx]"; exit 2; }

keys: script-given build ## Run a key script in the debug app: make keys SCRIPT=eval-basics
	@Tests/Fixtures/keyscripts/run.sh "$(SCRIPT)" $(if $(FILE),"$(FILE)")

uitest: project ## Run the UI tests (they take over keyboard and mouse)
	$(XCODEBUILD) test
