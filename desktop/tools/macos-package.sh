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
    CI=true npm exec --yes --package @tauri-apps/cli@2.12.4 -- tauri build \
        --target universal-apple-darwin --ci --config '{"build":{"beforeBuildCommand":""}}' "$@" -- --locked
)
CARGO_TARGET_DIR="$CARGO_TARGET_DIR/universal-apple-darwin" bash "$root/desktop/tools/size-check.sh"
