#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
if [[ $(uname -s) != Darwin ]]; then
    printf 'Build the macOS package on a Mac with Xcode.\n' >&2
    exit 1
fi

# From desktop/, so the targets go to the toolchain pinned in rust-toolchain.toml.
(cd "$root/desktop" && rustup target add aarch64-apple-darwin x86_64-apple-darwin)
(
    cd "$root/web"
    npm ci --no-audit --no-fund
    npm run build -- --mode macos
)

target=${CARGO_TARGET_DIR:-"$root/desktop/target"}
mkdir -p "$target"
export CARGO_TARGET_DIR
CARGO_TARGET_DIR=$(cd "$target" && pwd -P)
export APPLE_SIGNING_IDENTITY=${APPLE_SIGNING_IDENTITY:--}
(
    cd "$root/desktop/app"
    # hdiutil sometimes fails with "Resource busy" while macOS scans the new disk image, often
    # on CI runners. A second try only repeats the packaging: the compiled app is kept.
    for attempt in 1 2 3; do
        if CI=true npm exec --yes --package @tauri-apps/cli@2.12.4 -- tauri build \
            --target universal-apple-darwin --ci --config '{"build":{"beforeBuildCommand":""}}' "$@" -- --locked; then
            break
        fi
        if (( attempt == 3 )); then
            exit 1
        fi
        printf 'Packaging failed (attempt %d of 3); trying again.\n' "$attempt" >&2
        sleep 10
    done
)
CARGO_TARGET_DIR="$CARGO_TARGET_DIR/universal-apple-darwin" bash "$root/desktop/tools/size-check.sh"
