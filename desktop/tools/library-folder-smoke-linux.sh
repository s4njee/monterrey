#!/usr/bin/env bash
# An actual nested bind mount appears, disappears, and returns around the same
# installed-app profile. This does not mount anything on the host filesystem.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: library-folder-smoke-linux.sh <pdf-spike.deb>}")
fixtures="$here/../core/tests/fixtures"
image=monterrey-pdf-spike-runtime:22.04
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'EOF'
FROM public.ecr.aws/docker/library/ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core && rm -rf /var/lib/apt/lists/*
EOF
fi
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/library" "$scratch/drive"
cp "$fixtures/epub3.epub" "$scratch/drive/Keep reading.epub"
cp "$fixtures/nested.cbz" "$scratch/drive/Obsolete.cbz"

run() {
    local mode=$1
    shift
    docker run --rm -i --network none -v "$package:/app.deb:ro" \
        -v "$here/library-folder-smoke.js:/probe.js:ro" -v "$scratch:/check" "$@" \
        "$image" bash -se -- "$mode" "$(id -u)" <<'TEST'
mode=$1
owner=$2
dpkg -i /app.deb >/dev/null
if [[ $owner == 0 ]]; then
    runner=nobody
    chown nobody /check
else
    runner=monterrey-test
    useradd --system --uid "$owner" --home-dir /check --gid users "$runner"
fi
export XDG_DATA_HOME=/check/data XDG_CACHE_HOME=/check/cache XDG_RUNTIME_DIR=/check/runtime
export LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1 MONTERREY_DEV_SCRIPT=/tmp/library-folder-probe.js
install -d -m 700 -o "$runner" "$XDG_RUNTIME_DIR"
printf 'globalThis.monterreyLibraryFolderSmoke = "%s";\n' "$mode" >"$MONTERREY_DEV_SCRIPT"
cat /probe.js >>"$MONTERREY_DEV_SCRIPT"

args=()
if [[ $mode == register ]]; then
    args=(/check/library)
fi
timeout 30s runuser -u "$runner" -- dbus-run-session -- xvfb-run -a /usr/bin/monterrey "${args[@]}" >/tmp/probe.log 2>&1 || {
    cat /tmp/probe.log
    exit 1
}
cat /tmp/probe.log
grep -Fxq "[page] LIBRARY_FOLDER_OK $mode" /tmp/probe.log
TEST
}

run register -v "$scratch/drive:/check/library"
run disconnect
test -z "$(ls -A "$scratch/library")"
rm -- "$scratch/drive/Obsolete.cbz"
cp "$fixtures/ordinary.cbr" "$scratch/drive/Added one.cbr"
cp "$fixtures/epub2-ncx-only.epub" "$scratch/drive/Added two.epub"
run reconnect -v "$scratch/drive:/check/library"
cmp "$fixtures/epub3.epub" "$scratch/drive/Keep reading.epub"
test -f "$scratch/drive/Added one.cbr"
test -f "$scratch/drive/Added two.epub"
