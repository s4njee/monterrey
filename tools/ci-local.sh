#!/usr/bin/env bash
# Runs the jobs from .github/workflows/ci.yml locally, each in a fresh container,
# against a clean checkout (only files git would commit; .gitignore respected).
# Use it to check CI before pushing, or when there is no remote.
#
#   tools/ci-local.sh            # all jobs
#   tools/ci-local.sh web server # selected jobs: actionlint tokens server web app desktop docker
#
# The Flutter job uses the host's Flutter (the CI image is several GB); everything
# else runs in the same images/versions the workflow pins.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${CI_LOCAL_DIR:-$HOME/.cache/monterrey-tmp/ci-local}"
JOBS=("${@:-actionlint tokens server web app desktop docker}")
read -r -a JOBS <<<"${JOBS[*]}"

rm -rf "$WORK" && mkdir -p "$WORK/src"
# Skip tracked files deleted in the working tree (git still lists them as cached).
(cd "$ROOT" && git ls-files --cached --others --exclude-standard -z |
  while IFS= read -r -d '' f; do [[ -e $f ]] && printf '%s\0' "$f"; done |
  tar --null -T - -cf - | tar -xf - -C "$WORK/src")
echo "clean checkout: $(find "$WORK/src" -type f | wc -l) files in $WORK/src"

U="$(id -u):$(id -g)"
run() { # image, workdir (relative), command...
  local image=$1 dir=$2; shift 2
  docker run --rm -u "$U" -e HOME=/tmp -v "$WORK/src:/src" -w "/src/$dir" "$image" sh -ec "$*"
}

declare -A RESULT
for job in "${JOBS[@]}"; do
  echo; echo "=== $job ==="
  set +e
  case "$job" in
    actionlint)
      docker run --rm -v "$WORK/src:/repo" -w /repo rhysd/actionlint:latest -no-color .github/workflows/ci.yml ;;
    tokens)
      run dart:3.14.0 . 'dart run tools/gen_tokens.dart --check' ;;
    server)
      # setup-python + pillow, then the sample library (needs network), then Go checks.
      run python:3.13 . 'python -m pip install -q --user pillow && tools/sample-library/fetch.sh >/dev/null && echo sample library ok' &&
      run golang:1.27 server 'export GOFLAGS=-tags=readium_nocloud GOCACHE=/tmp/gocache GOMODCACHE=/tmp/gomod;
        go vet ./... && go run honnef.co/go/tools/cmd/staticcheck@v0.8.2 ./... && go test -race ./...' ;;
    web)
      run node:26 web 'npm ci --no-audit --no-fund >/dev/null && npm run typecheck && npm run lint && npm test && npm run build' ;;
    app)
      (cd "$WORK/src/app" && mkdir -p "$WORK/tmp" && export TMPDIR="$WORK/tmp" &&
        flutter pub get >/dev/null && flutter analyze && flutter test --exclude-tags golden) ;;
    desktop)
      # The web app first (it's embedded), then Rust in a Debian image with WebKitGTK,
      # as root for apt (the checkout is a throwaway copy).
      run node:26 web 'npm ci --no-audit --no-fund >/dev/null && npm run build >/dev/null && echo web build ok' &&
      docker run --rm -e HOME=/tmp -e CARGO_HOME=/tmp/cargo -v "$WORK/src:/src" -w /src/desktop rust:1 sh -ec '
        sed -i "s/^Components: main$/Components: main non-free/" /etc/apt/sources.list.d/debian.sources
        apt-get update -qq && apt-get install -y -qq libwebkit2gtk-4.1-dev libdbus-1-dev xvfb xauth dbus-x11 fonts-dejavu-core python3-pil rar >/dev/null
        rustup toolchain install -q "$(sed -n "s/^channel = \"\(.*\)\"/\1/p" rust-toolchain.toml)" --profile minimal -c rustfmt -c clippy >/dev/null
        ../tools/sample-library/fetch.sh >/dev/null && echo sample library ok
        cargo fmt --check
        cargo clippy -q -p monterrey-core -p monterrey-desktop --all-targets -- -D warnings
        cargo test -q -p monterrey-core -p monterrey-desktop
        cargo build -q --release -p monterrey-desktop && tools/size-check.sh
        PERF_REPORT_ONLY=1 LIBGL_ALWAYS_SOFTWARE=1 dbus-run-session -- xvfb-run -a -s "-screen 0 1440x1024x24" tools/perf-check.sh' ;;
    docker)
      (cd "$WORK/src" && docker build -q -f docker/Dockerfile -t monterrey:ci . >/dev/null &&
        docker run -d --name monterrey-ci-local -p 18081:8080 monterrey:ci >/dev/null &&
        ok=1 && for _ in $(seq 1 20); do curl -fs localhost:18081/healthz >/dev/null && ok=0 && break; sleep 1; done;
        curl -fs localhost:18081/api/info; echo; docker rm -f monterrey-ci-local >/dev/null; exit $ok) ;;
    *) echo "unknown job $job"; false ;;
  esac
  RESULT[$job]=$?
  set -e
done

echo; echo "=== summary ==="
fail=0
for job in "${JOBS[@]}"; do
  if [[ ${RESULT[$job]} -eq 0 ]]; then echo "  ✓ $job"; else echo "  ✗ $job"; fail=1; fi
done
exit $fail
