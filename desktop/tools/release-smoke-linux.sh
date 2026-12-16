#!/usr/bin/env bash
# Install and drive the uninstrumented Linux release with no container network.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: release-smoke-linux.sh <release.deb> [--reader-keys] [--bookmarks] [--desktop-notes] [--pdf-features] [--comic-features] [--catalog-features]}")
[[ $package == *.deb && -f $package ]] || { echo "Expected a .deb: $package" >&2; exit 2; }
shift
reader_keys=0
bookmarks=0
desktop_notes=0
pdf_features=0
comic_features=0
catalog_features=0
for option in "$@"; do
    case $option in
        --reader-keys) reader_keys=1 ;;
        --bookmarks) bookmarks=1 ;;
        --desktop-notes) desktop_notes=1 ;;
        --pdf-features) pdf_features=1 ;;
        --comic-features) comic_features=1 ;;
        --catalog-features) catalog_features=1 ;;
        *) echo "Unknown test option: $option" >&2; exit 2 ;;
    esac
done
image=monterrey-release-smoke:24.04
# The Ubuntu archive sometimes serves a broken index for a while: try three times, a minute
# apart (finished stages are cached), and show the build's own output if it still fails.
build_log=$(mktemp)
for attempt in 1 2 3; do
    if docker build --progress=plain -t "$image" -f "$here/release-smoke.Dockerfile" "$here" >"$build_log" 2>&1; then
        break
    fi
    if ((attempt == 3)); then
        tail -n 60 "$build_log" >&2
        rm -f "$build_log"
        exit 1
    fi
    echo "release-smoke: image build failed (attempt $attempt of 3); trying again in a minute" >&2
    sleep 60
done
rm -f "$build_log"

docker run --rm --init -i --network none --shm-size=256m -e RELEASE_SMOKE_KEYS="$reader_keys" -e RELEASE_SMOKE_BOOKMARKS="$bookmarks" \
    -e RELEASE_SMOKE_DESKTOP_NOTES="$desktop_notes" -e RELEASE_SMOKE_CATALOG="$catalog_features" \
    -e RELEASE_SMOKE_PDF="$pdf_features" -e RELEASE_SMOKE_COMICS="$comic_features" -v "$here/../spike/pdf/testdata:/locked-fixture:ro" \
    -v "$package:/app.deb:ro" -v "$here/../core/tests/fixtures:/fixtures:ro" "$image" bash -se <<'CONTAINER'
dpkg -i /app.deb >/dev/null
dpkg-query -W libwebkit2gtk-4.1-0
# The app runs as an unprivileged user, in new local profiles with no keyring.
test "$(ls /sys/class/net)" = lo
install -d -o nobody -m 700 /test /test/runtime
runuser -u nobody -- env GDK_BACKEND=x11 xvfb-run -a -s '-screen 0 1440x1024x24' \
    dbus-run-session -- bash /probe/release-smoke-session.sh env LD_PRELOAD=/probe/driver.so /usr/bin/monterrey
CONTAINER
