#!/usr/bin/env bash
# Checks Monterrey Desktop against its size budget (desktop/plan.md, goal 1):
# the release binary and every installer bundle must stay at or under 20 MB.
# A universal macOS binary holds one copy per chip, so each copy is measured on its own.
#
#   desktop/tools/size-check.sh          # check what's built
#   desktop/tools/size-check.sh --build  # build the release bundles first (cargo tauri build)
#
# Override the budget with SIZE_BUDGET_MB=<n>. Exits 1 if anything is over.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
BUDGET_MB=${SIZE_BUDGET_MB:-20}
BUDGET=$((BUDGET_MB * 1000 * 1000))
TARGET=${CARGO_TARGET_DIR:-target}
STAGED=${DESKTOP_PACKAGES_DIR:-target/packages}

if [[ ${1:-} == --build ]]; then
  (cd app && cargo tauri build)
fi

shopt -s nullglob
# The macos bundler directory can contain a temporary read/write image.
files=("$TARGET/release/monterrey" "$TARGET"/release/bundle/{deb,rpm,appimage,msi,nsis,dmg}/*.{deb,rpm,AppImage,msi,exe,dmg}
       "$STAGED"/*.{deb,rpm,flatpak,pkg.tar.zst} packaging/arch/*.pkg.tar.zst)
[[ -f ${files[0]} ]] || { echo "no release build in $TARGET (run with --build)" >&2; exit 2; }

over=0
check() { # name, file
  local size status
  size=$(stat -c %s "$2" 2>/dev/null || stat -f %z "$2")
  if (( size > BUDGET )); then status="OVER"; over=1; else status="ok ($(( (BUDGET - size) * 100 / BUDGET ))% left)"; fi
  printf '%-60s %7.1f MB  %s\n' "$1" "$(awk "BEGIN { print $size / 1000000 }")" "$status"
}

printf '%-60s %10s  %s\n' "file" "size" "budget ${BUDGET_MB} MB"
for f in "${files[@]}"; do
  [[ -f $f ]] || continue
  name=${f#"$TARGET"/}
  archs=
  if [[ $f == "$TARGET/release/monterrey" ]] && command -v lipo >/dev/null; then
    archs=$(lipo -archs "$f")
  fi
  if [[ $archs == *" "* ]]; then
    copies=$(mktemp -d)
    for arch in $archs; do
      lipo "$f" -thin "$arch" -output "$copies/$arch"
      check "$name ($arch)" "$copies/$arch"
    done
    rm -rf "$copies"
  else
    check "$name" "$f"
  fi
done
exit $over
