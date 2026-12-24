# Monterrey developer tasks. `make help` lists them.
SHELL := bash
.DEFAULT_GOAL := help

GO          := $(CURDIR)/tools/go
STATICCHECK := honnef.co/go/tools/cmd/staticcheck@v0.8.2
# /tmp is a small per-user tmpfs on some machines; Flutter's test compiler needs room.
FLUTTER_TMP := $(HOME)/.cache/monterrey-tmp
IMAGE       := monterrey:dev

.PHONY: help
help: ## List targets
	@grep -hE '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

# --- design tokens & assets ---------------------------------------------------
.PHONY: tokens tokens-check fonts sample-library
tokens: ## Regenerate Dart/CSS/TS tokens from design/tokens.json
	dart run tools/gen_tokens.dart

tokens-check: ## Fail if generated token files are stale
	dart run tools/gen_tokens.dart --check

fonts: ## Re-download bundled fonts (pinned google/fonts revision)
	tools/fetch-fonts.sh

sample-library: ## Download sample EPUBs and generate CBZ/EPUB fixtures
	tools/sample-library/fetch.sh

# --- server (Go) ----------------------------------------------------------------
.PHONY: server-dev server-test server-lint
# Its own data folder, not the ./data that Docker Compose uses.
server-dev: export MONTERREY_DATA_DIR ?= $(CURDIR)/data-dev
server-dev: export MONTERREY_LIBRARY_ROOT ?= $(CURDIR)/tools/sample-library/books
server-dev: export MONTERREY_WEB_DIR ?= $(CURDIR)/web/dist
server-dev: ## Run the server on :8080 (serves web/dist if built; Admin picks from the sample library)
	cd server && $(GO) run ./cmd/monterrey

server-test: ## Go unit tests
	cd server && $(GO) test ./...

server-lint: ## go vet + staticcheck
	cd server && $(GO) vet ./... && $(GO) run $(STATICCHECK) ./...

# A server with the difficult books of tools/sample-library, for one command (tools/with-test-server.sh).
TEST_SERVER := $(CURDIR)/dist/test-server
.PHONY: test-server browser-test parity-test
test-server:
	cd server && $(GO) build -tags=readium_nocloud -o $(TEST_SERVER) ./cmd/monterrey

browser-test: test-server web-build ## The readers in Chromium: on phones and tablets, held places, every setting
	tools/with-test-server.sh $(TEST_SERVER) node web/e2e/touch.mjs
	tools/with-test-server.sh $(TEST_SERVER) node web/e2e/place-holds.mjs
	tools/with-test-server.sh $(TEST_SERVER) node web/e2e/settings-pictures.mjs

parity-test: test-server ## The server and the desktop agree on every sample EPUB
	cd desktop && ../tools/with-test-server.sh $(TEST_SERVER) cargo test -p monterrey-core --test manifest_parity

# --- web ------------------------------------------------------------------------
.PHONY: web-dev web-test web-lint web-build web-accessibility
web/node_modules: web/package-lock.json
	cd web && npm ci
	@touch $@

web-dev: web/node_modules ## Vite dev server (proxies /api to :8080)
	cd web && npm run dev

web-test: web/node_modules ## Vitest
	cd web && npm test

web-lint: web/node_modules ## Typecheck + oxlint
	cd web && npm run typecheck && npm run lint

web-accessibility: web-build ## WCAG 2.2 AA and keyboard checks in Chrome (CHROME names another browser)
	web/e2e/accessibility.sh

web-build: web/node_modules ## Production build into web/dist
	cd web && npm run build

# --- app (Flutter) --------------------------------------------------------------
.PHONY: app-test app-lint app-goldens app-screens app-run
app-test: ## Flutter tests (incl. goldens)
	@mkdir -p $(FLUTTER_TMP)
	cd app && TMPDIR=$(FLUTTER_TMP) flutter test

app-lint: ## flutter analyze
	cd app && flutter analyze

app-goldens: ## Re-record golden images after an intended visual change
	@mkdir -p $(FLUTTER_TMP)
	cd app && TMPDIR=$(FLUTTER_TMP) flutter test --update-goldens --tags golden

app-screens: test-server ## Record a test server's answers for the pictures of the app's screens
	tools/with-test-server.sh $(TEST_SERVER) python3 -I tools/sample-library/record_screens.py \
		app/test/fixtures/screens.json

app-run: ## Run the app on a connected device/emulator
	cd app && flutter run

# --- running the server (Docker Compose) ------------------------------------------
.PHONY: up down logs deploy-server deploy-ios deploy-status
up: ## Build and start the server with Docker Compose (needs .env; see .env.example)
	@test -f .env || { echo "Create .env first: cp .env.example .env and set BOOKS_DIR"; exit 1; }
	@mkdir -p data data/kavita # created here so they are owned by you, not root
	docker compose up -d --build
	@echo "Monterrey is starting on the port set by MONTERREY_PORT in .env (default 8080)"

down: ## Stop the server
	docker compose down

logs: ## Follow server logs
	docker compose logs -f

deploy-server: ## Build, start and health-check the server (see deploy.md)
	tools/deploy.sh server

deploy-ios: ## Build on the Mac and install on the iOS device in deploy.env (see deploy.md)
	tools/deploy.sh ios

deploy-status: ## Server URL, health, setup state and last scan
	tools/deploy.sh status

# --- desktop (Tauri; see desktop/README.md) ---------------------------------------
.PHONY: desktop-run desktop-test desktop-lint desktop-bundle desktop-packages desktop-flatpak desktop-size desktop-perf
desktop-run: web-build ## Run Monterrey Desktop (release build) with the files in ARGS
	cd desktop && cargo run --release -p monterrey-desktop -- $(ARGS)

desktop-test: ## Rust core tests (reads tools/sample-library if downloaded)
	cd desktop && cargo test -p monterrey-core -p monterrey-pictures

desktop-lint: ## rustfmt + clippy for the desktop crates
	cd desktop && cargo fmt --check && cargo clippy -p monterrey-core -p monterrey-pictures -p monterrey-desktop -- -D warnings

desktop-bundle: web/node_modules ## Build the .deb and .rpm for this machine (cargo tauri build)
	cd desktop/app && cargo tauri build

desktop-packages: web/node_modules ## Build the release .deb and .rpm on Ubuntu 22.04 (Docker)
	desktop/tools/linux-packages.sh

desktop-flatpak: ## Build the Flatpak bundle from the last commit (Docker)
	desktop/tools/flatpak.sh

desktop-size: ## Fail if the binary or a bundle is over the 20 MB budget
	desktop/tools/size-check.sh

desktop-perf: web/node_modules ## Benchmark EPUB resume, PDF and comics, and repeated opens
	desktop/tools/perf-check.sh

# --- everything -----------------------------------------------------------------
.PHONY: test lint build docker-build ci-local
ci-local: ## Run the CI workflow's jobs locally in clean containers
	tools/ci-local.sh

test: server-test web-test app-test ## All tests

lint: tokens-check server-lint web-lint app-lint ## All static checks

build: web-build docker-build ## Web bundle + server image

docker-build: ## Build the server image (includes the web app)
	docker build -f docker/Dockerfile -t $(IMAGE) .
