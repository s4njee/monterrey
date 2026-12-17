#!/usr/bin/env bash
# Build an Arch installer from the committed source, without changing this checkout.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
commit=$(git -C "$root" rev-parse HEAD)
output="$root/desktop/target/packages"
scratch=$(mktemp -d)
trap 'rm -r -- "$scratch"' EXIT
mkdir -p "$output" "$scratch/build"
git clone --quiet --no-local --no-checkout "$root" "$scratch/source"
git -C "$scratch/source" switch --quiet --force-create package-source "$commit"
cp "$scratch/source/desktop/packaging/arch/PKGBUILD" "$scratch/build/"
image=monterrey-arch-package:build
docker build -q -t "$image" - <<'IMAGE'
FROM public.ecr.aws/docker/library/archlinux:latest
RUN pacman -Syu --noconfirm --needed base-devel git rust npm webkit2gtk-4.1 dbus libgcc libstdc++ hicolor-icon-theme \
    && pacman -Scc --noconfirm
IMAGE
docker run --rm -e "BUILD_UID=$(id -u)" -e "BUILD_GID=$(id -g)" -e MONTERREY_VERSION -e MONTERREY_COMMIT \
    -v "$scratch/source:/source:ro" -v "$scratch/build:/build" -w /build "$image" bash -euc '
    if (( BUILD_UID == 0 )); then
        useradd -m packager
        chown packager /build
    else
        groupadd -o -g "$BUILD_GID" packager
        useradd -m -o -u "$BUILD_UID" -g packager packager
    fi
    runuser -u packager -- git config --global --add safe.directory /source
    runuser -u packager -- env MONTERREY_GIT=file:///source MONTERREY_VERSION="${MONTERREY_VERSION:-}" \
        MONTERREY_COMMIT="${MONTERREY_COMMIT:-}" makepkg --noconfirm
'
shopt -s nullglob
packages=("$scratch/build/"*.pkg.tar.zst)
[[ ${#packages[@]} -eq 1 ]] || { echo 'Expected exactly one Arch package.' >&2; exit 1; }
install -m 644 "${packages[0]}" -t "$output"
printf '%s\n' "$output/$(basename "${packages[0]}")"
