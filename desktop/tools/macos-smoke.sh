#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
dmg=$(cd "$(dirname "${1:?usage: macos-smoke.sh <smoke.dmg> <fixture-directory>}")" && pwd)/$(basename "$1")
fixtures=$(cd "${2:?Expected book.epub, comic.cbz, comic.cbr, and guide.pdf}" && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/monterrey-smoke.XXXXXX")
scratch=$(cd "$scratch" && pwd -P)
mount="$scratch/image"
app="$scratch/Monterrey.app"
log="$scratch/reader.log"
mkdir -p "$mount" "$scratch/profile" "$scratch/books"
touch "$log"
pid=
mounted=false
cleanup() {
    if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || true; fi
    if [[ $mounted == true ]]; then hdiutil detach "$mount" -quiet || true; fi
    if [[ -s $log ]]; then cat "$log"; fi
    rm -rf "$scratch"
}
trap cleanup EXIT

hdiutil attach "$dmg" -readonly -nobrowse -mountpoint "$mount" -quiet
mounted=true
ditto "$mount/Monterrey.app" "$app"
hdiutil detach "$mount" -quiet
mounted=false
codesign --verify --deep --strict "$app"
architectures=$(lipo -archs "$app/Contents/MacOS/monterrey")
[[ " $architectures " == *" arm64 "* && " $architectures " == *" x86_64 "* ]]
cp "$fixtures/guide.pdf" "$scratch/books/Guía.pdf"
# Keep the test book's identity distinct from any WebKit state left by an earlier run.
printf '\n%% Monterrey smoke %s\n' "$scratch" >> "$scratch/books/Guía.pdf"
cp "$fixtures/book.epub" "$fixtures/comic.cbz" "$fixtures/comic.cbr" "$scratch/books/"

wait_for() {
    for ((attempt=0; attempt<160; attempt++)); do
        if grep -Fq "MACOS_SMOKE_ERROR" "$log"; then return 1; fi
        if grep -Fq "$1" "$log"; then return 0; fi
        sleep 0.25
    done
    printf 'Timed out waiting for %s\n' "$1" >&2
    return 1
}

start() {
    local arch=$1
    shift
    open -n --arch "$arch" -a "$app" --env "HOME=$scratch/profile" \
        --env "XDG_DATA_HOME=$scratch/profile" --env "XDG_RUNTIME_DIR=$scratch" \
        --env "MONTERREY_DEV_SCRIPT=$scratch/smoke.js" --stdout "$log" --stderr "$log" "$@"
    for ((attempt=0; attempt<40; attempt++)); do
        pid=$(ps -ax -o pid=,comm= | awk -v executable="$app/Contents/MacOS/monterrey" \
            '{ pid=$1; sub(/^[[:blank:]]*[0-9]+[[:blank:]]+/, ""); if ($0 == executable) print pid }')
        if [[ -n $pid ]]; then return; fi
        sleep 0.25
    done
    printf 'The packaged app did not start.\n' >&2
    return 1
}

cp "$here/../packaging/macos/smoke.js" "$scratch/smoke.js"
native_arch=$(uname -m)
start "$native_arch" "$scratch/books/Guía.pdf"
wait_for 'MACOS_SMOKE_SAVED'
open -a "$app" "$scratch/books/book.epub"
wait_for 'MACOS_SMOKE_EPUB'
open -a "$app" "$scratch/books/comic.cbz"
wait_for 'MACOS_SMOKE_CBZ'
open -a "$app" "$scratch/books/comic.cbr"
wait_for 'MACOS_SMOKE_CBR'
open -a "$app" "$scratch/books/Guía.pdf"
wait_for 'MACOS_SMOKE_QUIT'
for ((attempt=0; attempt<80; attempt++)); do
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep 0.25
done
if kill -0 "$pid" 2>/dev/null; then printf 'The smoke app did not quit.\n' >&2; exit 1; fi
pid=
printf 'window.__MONTERREY_MAC_SMOKE_RESUME__ = true;\n' > "$scratch/smoke.js"
cat "$here/../packaging/macos/smoke.js" >> "$scratch/smoke.js"
restart_arch=$native_arch
if [[ $native_arch == arm64 ]] && /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
    restart_arch=x86_64
fi
printf 'Checking restart on %s\n' "$restart_arch"
start "$restart_arch"
wait_for 'MACOS_SMOKE_RESTORED'
