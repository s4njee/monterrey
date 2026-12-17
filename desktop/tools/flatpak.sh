#!/usr/bin/env bash
# Builds Monterrey Desktop as a Flatpak bundle, in Docker (no flatpak on the host needed).
#
#   desktop/tools/flatpak.sh            # → desktop/target/packages/monterrey.flatpak
#   flatpak install --user desktop/target/packages/monterrey.flatpak
#
# Builds the last commit on the repository's current branch (uncommitted changes
# aren't in it), with the manifest in desktop/packaging/flatpak.
# MONTERREY_SOURCE=<git repo> builds another checkout.
# The GNOME runtime and SDK (about 1.5 GB) are downloaded once into
# ~/.cache/monterrey-tmp/flatpak.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SOURCE="$(cd "${MONTERREY_SOURCE:-$ROOT}" && pwd)"
CACHE="${FLATPAK_CACHE:-$HOME/.cache/monterrey-tmp/flatpak}"
IMAGE=monterrey-flatpak-build:latest
APP=dev.monterrey.Monterrey
OUT="$ROOT/desktop/target/packages"

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "== building $IMAGE (once)"
  docker build -q -t "$IMAGE" - <<'EOF'
FROM public.ecr.aws/docker/library/fedora:42
RUN dnf install -y -q flatpak flatpak-builder git desktop-file-utils appstream \
      xorg-x11-server-Xvfb xauth ImageMagick dbus-daemon dbus-x11 procps-ng && dnf clean all
EOF
fi

mkdir -p "$CACHE/home" "$OUT"
# The manifest, pointed at the mounted source.
BRANCH=$(git -C "$SOURCE" symbolic-ref --short HEAD)
sed -e 's|url: \.\./\.\./\.\.|url: file:///src|' -e "s|branch: main|branch: $BRANCH|" \
  -e "s|^\(        \)CARGO_HOME: \(.*\)|\1CARGO_HOME: \2\n\1MONTERREY_VERSION: '${MONTERREY_VERSION:-}'\n\1MONTERREY_COMMIT: '${MONTERREY_COMMIT:-}'|" \
  "$ROOT/desktop/packaging/flatpak/$APP.yml" >"$CACHE/$APP.yml"
echo "== $APP from the last commit on $BRANCH"

docker run --rm --privileged --user "$(id -u):$(id -g)" -e HOME=/cache/home \
  -v "$CACHE:/cache" -v "$SOURCE:/src:ro" -v "$OUT:/out" -w /cache "$IMAGE" bash -ec "
    set -o pipefail
    git config --global safe.directory '*'
    flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
    flatpak-builder --user --install-deps-from=flathub --force-clean --ccache --disable-rofiles-fuse --repo=repo \
      --state-dir=state build $APP.yml 2>&1 | grep -vE '^(Downloading|Fetching|Receiving|Updating|Installing) ' | tail -25
    flatpak build-bundle repo /out/monterrey.flatpak $APP
  "
ls -la "$OUT/monterrey.flatpak"
