#!/usr/bin/env bash
# Exercise the real 2 GiB limit with sparse derived files in a disposable profile.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: cache-budget-smoke-linux.sh <pdf-spike.deb>}")
fixtures=$(realpath "$here/../core/tests/fixtures")
image=monterrey-pdf-spike-runtime:22.04
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'IMAGE'
FROM public.ecr.aws/docker/library/ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core procps && rm -rf /var/lib/apt/lists/*
IMAGE
fi
docker run --rm --init -i --network none \
    -v "$package:/app.deb:ro" -v "$here/cache-budget-smoke.js:/probe.js:ro" \
    -v "$fixtures:/fixtures:ro" "$image" bash -se <<'TEST'
dpkg -i /app.deb >/dev/null
export XDG_DATA_HOME=/check/data XDG_CACHE_HOME=/check/cache XDG_RUNTIME_DIR=/check/runtime
export LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1 MONTERREY_DEV_SCRIPT=/tmp/cache-budget-probe.js
install -d -m 755 /check/shelf
install -d -m 700 -o nobody "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"
cp /fixtures/field-guide.pdf /check/shelf/Guide.pdf
cp /fixtures/solid.cbr /check/shelf/Issue.cbr

run() {
    local mode=$1
    shift
    printf 'globalThis.monterreyCacheSmoke = "%s";\n' "$mode" >"$MONTERREY_DEV_SCRIPT"
    cat /probe.js >>"$MONTERREY_DEV_SCRIPT"
    timeout 30s runuser -u nobody -- dbus-run-session -- xvfb-run -a /usr/bin/monterrey "$@" >/tmp/cache.log 2>&1 || {
        cat /tmp/cache.log
        exit 1
    }
    cat /tmp/cache.log
    grep -Fxq "[page] CACHE_BUDGET_OK $mode" /tmp/cache.log
}

run index /check/shelf
read -r comic pdf < <(sed -n 's/^\[page\] CACHE_INDEX //p' /tmp/cache.log)
[[ $comic =~ ^[0-9a-f]{20}$ && $pdf =~ ^[0-9a-f]{20}$ ]]
cache=$(find "$XDG_CACHE_HOME" -mindepth 1 -maxdepth 1 -type d -name 'dev.monterrey.*' -print -quit)
# The app may not have written any caches yet. Find its identifier in the
# registered profile, which exists after a successful folder import.
profile=$(dirname "$(find "$XDG_DATA_HOME" -name library.json -print -quit)")
test -f "$profile/library.json"
cache=${cache:-"$XDG_CACHE_HOME/$(basename "$profile")"}
cap=$((2 * 1024 * 1024 * 1024))
install -d "$cache/pages/$pdf" "$cache/rar/$comic" "$cache/server-covers"
truncate -s 700M "$cache/pages/$pdf/large.jpg"
truncate -s 700M "$cache/rar/$comic/ballast"
truncate -s 700M "$cache/server-covers/cached-md-1.jpg"
printf 'remaining PDF thumbnail' > "$cache/pages/$pdf/keep.jpg"
printf 'cached cover bytes' > "$cache/server-covers/cached-sm-1.jpg"
printf 'untouched' > "$cache/unrelated"
touch -t 200001010000 "$cache/rar/$comic/ballast"
touch -t 200101010000 "$cache/pages/$pdf/large.jpg"
touch -t 200201010000 "$cache/server-covers/cached-md-1.jpg"
cat > "$profile/server.json" <<'JSON'
{"schemaVersion":1,"books":{"cached":{"summary":{"id":"cached","format":"epub","title":"Offline server fixture","cover":{"small":"/api/books/cached/cover?size=sm&v=1"}},"addedAt":0}}}
JSON
chown -R nobody "$cache" "$profile/server.json"
test "$(du -sb "$cache" | cut -f1)" -gt "$cap"

run trim
test ! -e "$cache/rar/$comic"
test -f "$cache/pages/$pdf/keep.jpg"
test -f "$cache/pages/$pdf/large.jpg"
test -f "$cache/server-covers/cached-md-1.jpg"
test "$(du -sb "$cache" | cut -f1)" -le "$cap"

run remove
test ! -e "$cache/pages/$pdf"
test ! -e "$cache/rar/$comic"
test ! -e "$cache/server-covers/cached-sm-1.jpg"
test ! -e "$cache/server-covers/cached-md-1.jpg"
test "$(cat "$cache/unrelated")" = untouched
cmp /fixtures/field-guide.pdf /check/shelf/Guide.pdf
cmp /fixtures/solid.cbr /check/shelf/Issue.cbr
TEST
