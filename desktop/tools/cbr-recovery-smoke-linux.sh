#!/usr/bin/env bash
# Real WebKitGTK, real archive extraction and a real process kill while busy.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: cbr-recovery-smoke-linux.sh <pdf-spike.deb>}")
fixture=$(realpath "$here/../core/tests/fixtures/ordinary.cbr")
image=monterrey-pdf-spike-runtime:22.04
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'IMAGE'
FROM public.ecr.aws/docker/library/ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core procps && rm -rf /var/lib/apt/lists/*
IMAGE
fi

docker run --rm --init -i --network none \
    -v "$package:/app.deb:ro" -v "$here/cbr-recovery-smoke.js:/probe.js:ro" \
    -v "$fixture:/fixture.cbr:ro" "$image" bash -se <<'TEST'
dpkg -i /app.deb >/dev/null
export LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1 MONTERREY_DEV_SCRIPT=/tmp/cbr-recovery-probe.js
trap 'cat /tmp/cbr.log 2>/dev/null || true' ERR

launch() {
    local mode=$1 profile=$2
    shift 2
    export XDG_DATA_HOME="/check/$profile/data" XDG_CACHE_HOME="/check/$profile/cache" XDG_RUNTIME_DIR="/check/$profile/runtime"
    install -d -m 755 /check
    install -d -m 700 -o nobody "/check/$profile" "$XDG_RUNTIME_DIR"
    printf 'globalThis.monterreyCbrSmoke = "%s";\n' "$mode" >"$MONTERREY_DEV_SCRIPT"
    cat /probe.js >>"$MONTERREY_DEV_SCRIPT"
    timeout 40s runuser -u nobody -- dbus-run-session -- xvfb-run -a /usr/bin/monterrey "$@" >/tmp/cbr.log 2>&1 &
    launcher=$!
}

await() {
    for _ in {1..200}; do
        if grep -Fxq "[page] $1" /tmp/cbr.log; then return; fi
        if ! kill -0 "$launcher" 2>/dev/null; then break; fi
        sleep 0.05
    done
    return 1
}

archive=/check/Recovery.cbr
install -d -m 755 /check
cp /fixture.cbr "$archive"
launch cancel cancelled "$archive"
await CBR_GATE
mv "$archive" "$archive.intact"
mkfifo -m 666 "$archive"
await CBR_CANCEL_REQUESTED
# This only releases the deliberately stalled OS read. No bytes are written.
timeout 6 bash -c ': > "$1"' -- "$archive"
rm "$archive"
mv "$archive.intact" "$archive"
wait "$launcher"
grep -Fxq '[page] CBR_RECOVERY_OK cancel' /tmp/cbr.log
cat /tmp/cbr.log

launch interrupt interrupted "$archive"
await CBR_GATE
mv "$archive" "$archive.intact"
mkfifo -m 666 "$archive"
await CBR_INTERRUPTED
partial=$(find "$XDG_CACHE_HOME" -type d -name partial -print -quit)
test -d "$partial"
cache_dir=$(dirname "$partial")
printf 'old partial download' > "$partial/not-published"
printf 'old numbered page' > "$cache_dir/1"
test ! -e "$cache_dir/complete-v2"
kill -KILL "$(pgrep -u nobody -x monterrey)"
if wait "$launcher"; then exit 1; fi
cat /tmp/cbr.log
rm "$archive"
mv "$archive.intact" "$archive"

launch resume interrupted
wait "$launcher"
grep -Fxq '[page] CBR_RECOVERY_OK resume' /tmp/cbr.log
test -f "$cache_dir/complete-v2"
test ! -e "$partial"
cat /tmp/cbr.log

# Keep the real indexed record, but force a cold page load from a truncated
# copy. The browser repairs the already-open reader using its Retry button.
rm "$cache_dir/complete-v2"
truncate -s 128 "$archive"
launch corrupt interrupted
await CBR_NEEDS_REPAIR
rm "$archive"
await CBR_REPAIR_SEEN
cp /fixture.cbr "$archive"
wait "$launcher"
grep -Fxq '[page] CBR_RECOVERY_OK corrupt' /tmp/cbr.log
cat /tmp/cbr.log
TEST
