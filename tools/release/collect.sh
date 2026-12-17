#!/usr/bin/env bash
# Gathers a release's files from the downloaded build artifacts:
#   tools/release/collect.sh <version> <artifacts-dir> <release-dir>
# Copies every expected file into <release-dir>, writes SHA256SUMS over them, and lists what
# is missing in <release-dir>/../missing.txt (one line per file: name, then what it is for).
# Exits 0 either way; the release job decides what a missing file means.
set -euo pipefail
v=${1:?usage: collect.sh <version> <artifacts-dir> <release-dir>}
artifacts=${2:?usage: collect.sh <version> <artifacts-dir> <release-dir>}
release=${3:?usage: collect.sh <version> <artifacts-dir> <release-dir>}
mkdir -p "$release"
missing=$(dirname "$release")/missing.txt
: >"$missing"

# Every file a release holds, and what it is for.
expected=(
    "cafe-server_${v}_linux_amd64|Server for Linux, Intel and AMD"
    "cafe-server_${v}_linux_arm64|Server for Linux, ARM"
    "cafe-server_${v}_macos_amd64|Server for macOS, Intel"
    "cafe-server_${v}_macos_arm64|Server for macOS, Apple silicon"
    "cafe-desktop_${v}_amd64.deb|Desktop for Debian and Ubuntu"
    "cafe-desktop_${v}_x86_64.rpm|Desktop for Fedora and openSUSE"
    "cafe-desktop_${v}_x86_64.pkg.tar.zst|Desktop for Arch"
    "cafe-desktop_${v}_x86_64.flatpak|Desktop as a Flatpak"
    "cafe-desktop_${v}_macos_universal.dmg|Desktop for macOS"
    "cafe-desktop_${v}_windows_x64.msi|Desktop for Windows"
    "cafe-android_${v}_arm64.apk|Android, most phones and tablets"
    "cafe-android_${v}_armv7.apk|Android, older 32-bit devices"
    "cafe-android_${v}_x86_64.apk|Android, emulators and x86 Chromebooks"
    "cafe-ios_${v}_unsigned.ipa|iPad and iPhone, to sign when sideloading"
)

for entry in "${expected[@]}"; do
    name=${entry%%|*}
    mapfile -t found < <(find "$artifacts" -type f -name "$name")
    if ((${#found[@]} == 1)); then
        cp "${found[0]}" "$release/$name"
        chmod 0644 "$release/$name"
    else
        echo "$entry" >>"$missing"
    fi
done

(cd "$release" && find . -maxdepth 1 -type f -name 'cafe-*' -printf '%f\n' | sort | xargs -r sha256sum >SHA256SUMS)
echo "collected $(grep -c . "$release/SHA256SUMS" || true) files, $(grep -c . "$missing" || true) missing"
