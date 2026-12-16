#!/usr/bin/env bash
# Reader features not covered by the separate publication and PDF tests.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: installed-reader-smoke-linux.sh <pdf-spike.deb|rpm> [epub|comics]}")
source "$here/smoke-package-linux.sh"
smoke_package "$package"
scope=${2:-all}
case $scope in all|epub|comics) ;; *) exit 2 ;; esac
base=monterrey-pdf-spike-runtime:22.04
image=monterrey-open-smoke-a11y:22.04
if [[ $format == rpm ]]; then smoke_fedora_image; fi
if [[ $format == deb ]] && ! docker image inspect "$base" >/dev/null 2>&1; then
    docker build -q -t "$base" - <<'IMAGE'
FROM public.ecr.aws/docker/library/ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core && rm -rf /var/lib/apt/lists/*
IMAGE
fi
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'IMAGE'
FROM monterrey-pdf-spike-runtime:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    xdotool python3-gi gir1.2-gtk-3.0 python3-pyatspi at-spi2-core && rm -rf /var/lib/apt/lists/*
IMAGE
fi

docker run --rm --init -i --network none -v "$package:/app.$format:ro" \
    -v "$here/smoke-package-linux.sh:/install-package.sh:ro" \
    -v "$here/../core/tests/fixtures:/fixtures:ro" -v "$here/installed-reader-smoke.js:/probe.js:ro" "$image" bash -se -- "$scope" <<'SCRIPT'
source /install-package.sh
smoke_install_package
export LANG=C.UTF-8 LIBGL_ALWAYS_SOFTWARE=1 GSETTINGS_BACKEND=memory
export MONTERREY_DEV_SCRIPT=/test/probe.js XDG_RUNTIME_DIR=/test/runtime
export VER_READER_SCOPE=$1
install -d -o nobody -m 700 /test "$XDG_RUNTIME_DIR"
install -d /books
cp /fixtures/solid.cbr /books/Solid.cbr

cat >/tmp/reader-steps.sh <<'TEST'
set -euo pipefail
log=/test/app.log
app=
trap 'if (( $? != 0 )); then cat "$log"; fi; if [[ -n $app ]]; then kill "$app" 2>/dev/null || true; fi' EXIT
start() {
    local mode=$1 profile=$2
    shift 2
    export XDG_DATA_HOME="/test/$profile/data" XDG_CACHE_HOME="/test/$profile/cache" XDG_CONFIG_HOME="/test/$profile/config"
    printf 'globalThis.installedReaderMode = "%s";\n' "$mode" >"$MONTERREY_DEV_SCRIPT"
    cat /probe.js >>"$MONTERREY_DEV_SCRIPT"
    timeout 50s /usr/bin/monterrey "$@" >"$log" 2>&1 &
    app=$!
}
await() {
    local message=$1
    for _ in {1..140}; do
        if grep -Fxq "[page] $message" "$log"; then return; fi
        if grep -q 'INSTALLED_READER_FAIL' "$log" || ! kill -0 "$app" 2>/dev/null; then break; fi
        sleep 0.12
    done
    echo "Did not observe $message" >&2
    return 1
}
key() {
    local window
    window=$(xdotool search --onlyvisible --name '^Monterrey$' | head -1)
    xdotool windowfocus --sync "$window" key --clearmodifiers --delay 160 "$@"
}
finish() {
    await "INSTALLED_READER_OK $1"
    wait "$app"
    app=
    cat "$log"
}
if [[ $VER_READER_SCOPE != comics ]]; then
    start epub epub /fixtures/epub3.epub
    await 'READER_KEYS contents'
    key t
    await 'READER_KEYS dismiss'
    key Escape
    await 'READER_KEYS chapter'
    key t Tab Tab Return
    await 'READER_KEYS passage'
    key s ctrl+Home shift+End
    await 'READER_KEYS close-passage'
    key Escape
    await 'READER_KEYS settings'
    key a
    await 'READER_KEYS close-settings'
    key Escape
    for _ in {1..140}; do
        if grep -Fxq '[page] READER_KEYS close-notes' "$log"; then key Escape; break; fi
        if grep -Fxq '[page] READER_KEYS notes-already-closed' "$log"; then break; fi
        if grep -q 'INSTALLED_READER_FAIL' "$log" || ! kill -0 "$app" 2>/dev/null; then break; fi
        sleep 0.12
    done
    await 'READER_KEYS search'
    key ctrl+f
    await 'READER_KEYS search-terms'
    xdotool type --clearmodifiers --delay 45 'Chapter 3'
    await 'READER_KEYS search-match'
    key Tab Return
    finish epub

    start epub-resume epub
    finish epub-resume
fi

if [[ $VER_READER_SCOPE != epub ]]; then
    start cbz cbz /fixtures/image-formats.cbz
    await 'READER_KEYS rtl-next'
    key Left
    finish cbz

    start cbr-cold cbr /books/Solid.cbr
    await 'READER_KEYS rar-next'
    key Left
    finish cbr-cold
    test -n "$(find "$XDG_CACHE_HOME" -name complete-v2 -print -quit)"
    # A warm success with an unreadable test copy proves reuse.
    printf 'UnRAR cannot parse this replacement\n' >/books/Solid.cbr
    start cbr-warm cbr
    finish cbr-warm
fi
TEST
chown nobody /books/Solid.cbr
runuser -u nobody -- xvfb-run -a -s '-screen 0 1440x1024x24' dbus-run-session -- bash /tmp/reader-steps.sh
SCRIPT
