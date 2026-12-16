#!/usr/bin/env bash
# Start a real isolated Go server and the installed Linux desktop package on
# their own loopback network. Accept a prebuilt Linux server for repeat runs.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: server-formats-smoke-linux.sh <pdf-spike.deb> [Linux server binary]}")
fixtures=$(realpath "$here/../core/tests/fixtures")
build_dir=
if [[ $# == 2 ]]; then
    server=$(realpath "$2")
else
    build_dir=$(mktemp -d)
    server="$build_dir/monterrey"
    trap 'unlink "$server" 2>/dev/null || true; rmdir "$build_dir"' EXIT
    ( cd "$here/../../server" && GOOS=linux CGO_ENABLED=0 go build -o "$server" ./cmd/monterrey )
fi
image=monterrey-pdf-spike-runtime:22.04
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'IMAGE'
FROM public.ecr.aws/docker/library/ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core && rm -rf /var/lib/apt/lists/*
IMAGE
fi

docker run --rm --init -i --network none \
    -v "$package:/app.deb:ro" -v "$here/server-formats-smoke.js:/probe.js:ro" \
    -v "$server:/monterrey-server:ro" -v "$fixtures:/fixtures:ro" "$image" bash -se <<'TEST'
dpkg -i /app.deb >/dev/null
export XDG_DATA_HOME=/check/data XDG_CACHE_HOME=/check/cache XDG_RUNTIME_DIR=/check/runtime
export LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1 MONTERREY_DEV_SCRIPT=/tmp/server-formats-probe.js
install -d -m 755 /check/books /check/rar /check/server
install -d -m 700 -o nobody "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"
cp /fixtures/{epub3.epub,epub2-ncx-only.epub,field-guide.pdf,nested.cbz} /check/books/
cp /fixtures/solid.cbr /check/rar/

export MONTERREY_LISTEN=127.0.0.1:17888 MONTERREY_DATA_DIR=/check/server
export MONTERREY_LIBRARIES=Smoke=/check/books,Solid=/check/rar MONTERREY_WATCH=false MONTERREY_DISCOVERY=false
export MONTERREY_ADMIN_USER=format-smoke
MONTERREY_ADMIN_PASSWORD=$(od -An -N 16 -tx1 /dev/urandom | tr -d ' \n')
export MONTERREY_ADMIN_PASSWORD
printf 'globalThis.monterreySmokePassword = "%s";\n' "$MONTERREY_ADMIN_PASSWORD" >"$MONTERREY_DEV_SCRIPT"
chmod 644 "$MONTERREY_DEV_SCRIPT"
cat /probe.js >>"$MONTERREY_DEV_SCRIPT"

/monterrey-server >/tmp/server.log 2>&1 &
server_pid=$!
trap 'kill "$server_pid" 2>/dev/null || true; wait "$server_pid" || true' EXIT
ready=
for _ in {1..240}; do
    if ! kill -0 "$server_pid" 2>/dev/null; then break; fi
    if grep -q '"msg":"scan finished","library":"Smoke".*"saved":4' /tmp/server.log \
        && grep -q '"msg":"scan finished","library":"Solid".*"saved":1' /tmp/server.log \
        && /monterrey-server healthcheck; then
        ready=1
        break
    fi
    sleep 0.25
done
if [[ -z $ready ]]; then
    cat /tmp/server.log
    exit 1
fi

timeout 60s runuser -u nobody -- dbus-run-session -- xvfb-run -a /usr/bin/monterrey >/tmp/probe.log 2>&1 || {
    cat /tmp/probe.log
    exit 1
}
cat /tmp/probe.log
grep -Fxq '[page] SERVER_FORMATS_PDF_READ' /tmp/probe.log
grep -Fxq '[page] SERVER_FORMATS_EPUB_ANCHOR' /tmp/probe.log
grep -Fxq '[page] SERVER_FORMATS_STREAMED' /tmp/probe.log
grep -Fxq '[page] SERVER_FORMATS_OK' /tmp/probe.log
test -z "$(find "$XDG_DATA_HOME" -path '*/downloads/*' -type f -print -quit)"
TEST
