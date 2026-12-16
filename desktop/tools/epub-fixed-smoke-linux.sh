#!/usr/bin/env bash
# Verify fit, zoom and session resume in the installed app's WebKitGTK.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: epub-fixed-smoke-linux.sh <pdf-spike.deb>}")
fixtures="$here/../core/tests/fixtures"
image=monterrey-pdf-spike-runtime:22.04
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'IMAGE'
FROM public.ecr.aws/docker/library/ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core && rm -rf /var/lib/apt/lists/*
IMAGE
fi

docker run --rm -i --network none \
    -v "$package:/app.deb:ro" -v "$here/epub-fixed-smoke.js:/probe.js:ro" \
    -v "$fixtures:/fixtures:ro" "$image" bash -se <<'TEST'
dpkg -i /app.deb >/dev/null
export XDG_DATA_HOME=/check/data XDG_CACHE_HOME=/check/cache XDG_RUNTIME_DIR=/check/runtime
export LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1 MONTERREY_DEV_SCRIPT=/tmp/epub-fixed-probe.js
install -d -m 700 -o nobody /check "$XDG_RUNTIME_DIR"

probe() {
    local case_name=$1 mode=$2
    shift 2
    printf 'globalThis.monterreyFixedSmoke = { mode: "%s", fixture: "%s" };\n' "$mode" "$case_name" >"$MONTERREY_DEV_SCRIPT"
    cat /probe.js >>"$MONTERREY_DEV_SCRIPT"
    timeout 35s runuser -u nobody -- dbus-run-session -- xvfb-run -a -s '-screen 0 1440x1000x24' /usr/bin/monterrey "$@" >/tmp/probe.log 2>&1 || {
        cat /tmp/probe.log
        exit 1
    }
    cat /tmp/probe.log
    grep -Fxq "[page] EPUB_FIXED_OK $case_name $mode" /tmp/probe.log
}

probe modern open /fixtures/fixed-layout.epub
probe modern resume
probe legacy open /fixtures/fixed-layout-epub2.epub
probe legacy resume
TEST
