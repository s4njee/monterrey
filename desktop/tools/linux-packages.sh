#!/usr/bin/env bash
# Builds the .deb and .rpm for release, on Ubuntu 22.04 in Docker.
#
#   desktop/tools/linux-packages.sh    # → desktop/target/packages/
#
# A binary built on a rolling distro needs that distro's glibc (CachyOS's needs 2.39,
# which Debian 12 doesn't have). Ubuntu 22.04 has glibc 2.35 and WebKitGTK 4.1, the
# oldest the packages support, so these run on Debian 12, Ubuntu 22.04 and Fedora 40
# or later. `make desktop-bundle` is still the quick build for this machine.
#
# The image (Rust and tauri-cli) is built once. Cargo's downloads and the build go
# in ~/.cache/monterrey-tmp/linux-packages, apart from desktop/target/ (whose build
# scripts were linked against the host's glibc).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CACHE="${LINUX_PACKAGES_CACHE:-$HOME/.cache/monterrey-tmp/linux-packages}"
# The Rust in desktop/rust-toolchain.toml, baked into the image so builds don't download it.
RUST=$(sed -n 's/^channel = "\(.*\)"/\1/p' "$ROOT/desktop/rust-toolchain.toml")
IMAGE=monterrey-linux-build:22.04-rust$RUST
TAURI_CLI=2.12.4
OUT="$ROOT/desktop/target/packages"

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "== building $IMAGE (once; tauri-cli takes a few minutes)"
  docker build -q -t "$IMAGE" - <<EOF
# Docker's official image from its public ECR mirror: Docker Hub limits anonymous pulls,
# which shared CI runners hit.
FROM public.ecr.aws/docker/library/ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo PATH=/usr/local/cargo/bin:\$PATH
RUN apt-get -o Acquire::Retries=5 update -qq && apt-get -o Acquire::Retries=5 install -y -qq --no-install-recommends \
      build-essential ca-certificates curl file pkg-config libwebkit2gtk-4.1-dev libdbus-1-dev >/dev/null \
 && rm -rf /var/lib/apt/lists/*
RUN curl -sSf https://sh.rustup.rs | sh -s -- -y -q --profile minimal --default-toolchain $RUST -c rustfmt -c clippy \
 && cargo install -q --locked tauri-cli --version $TAURI_CLI \
 && rm -rf /usr/local/cargo/registry && chmod -R a+rwX /usr/local/cargo /usr/local/rustup
EOF
fi

echo "== web app"
npm --prefix "$ROOT/web" run build -- --mode desktop >/dev/null

echo "== packages (Ubuntu 22.04)"
# One target folder per Rust version: a new compiler rebuilds everything anyway.
TARGET="target-rust$RUST"
mkdir -p "$CACHE/cargo" "$CACHE/$TARGET"
# MONTERREY_VERSION and MONTERREY_COMMIT, when set, name the release in About.
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e CARGO_HOME=/cache/cargo \
  -e MONTERREY_VERSION -e MONTERREY_COMMIT \
  -e CARGO_TARGET_DIR="/cache/$TARGET" -v "$CACHE:/cache" -v "$ROOT:/src" -w /src/desktop/app "$IMAGE" \
  /usr/local/cargo/bin/cargo tauri build --ci --config '{"build":{"beforeBuildCommand":""}}' -- --locked

rm -rf "$OUT" && mkdir -p "$OUT"
cp "$CACHE/$TARGET"/release/bundle/deb/*.deb "$CACHE/$TARGET"/release/bundle/rpm/*.rpm "$OUT/"
ls -la "$OUT"
glibc=$(objdump -T "$CACHE/$TARGET/release/monterrey" | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1)
echo "needs $glibc or later"
