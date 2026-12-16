#!/usr/bin/env bash
# Native picker, folder drop and Enter in the installed Linux build, offline.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: folder-smoke-linux.sh <pdf-spike.deb>}")
image=monterrey-open-smoke-a11y:22.04
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'EOF'
FROM public.ecr.aws/docker/library/ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core xdotool python3-gi \
    gir1.2-gtk-3.0 python3-pyatspi at-spi2-core && rm -rf /var/lib/apt/lists/*
EOF
fi

docker run --rm -i --network none -v "$package:/app.deb:ro" \
    -v "$here/folder-smoke.js:/folder-smoke.js:ro" -v "$here/gtk-drag-source.py:/drag-source.py:ro" \
    -v "$here/../core/tests/fixtures:/fixtures:ro" "$image" bash -se <<'SCRIPT'
dpkg -i /app.deb >/dev/null
dpkg-query -W libwebkit2gtk-4.1-0
export LANG=C.UTF-8
useradd --system --home-dir /test --user-group monterrey-test
install -d -o monterrey-test /test
install -d '/shelves/Étagère A 東京/Nested' '/shelves/Étagère B ñ' /inputs
cp /fixtures/epub3.epub '/shelves/Étagère A 東京/Book.epub'
cp /fixtures/nested.cbz '/shelves/Étagère A 東京/Nested/Comic.cbz'
cp /fixtures/solid.cbr '/shelves/Étagère B ñ/Another comic.cbr'
cp /fixtures/epub2-ncx-only.epub '/inputs/Outside Story.epub'

cat >/tmp/folder-picker.py <<'PY'
import subprocess
import sys
import time
import pyatspi

title, bookmark, filename = sys.argv[1:]

def descendants(node, depth=0):
    if depth < 14:
        for child in node:
            if child is not None:
                yield child
                yield from descendants(child, depth + 1)

def find_dialog():
    for app in pyatspi.Registry.getDesktop(0):
        for window in app:
            if window is not None and window.name == title:
                return window
    return None

def wait(find):
    for _ in range(60):
        result = find()
        if result is not None:
            return result
        time.sleep(.1)
    raise RuntimeError(f"GTK did not expose {title} or {filename}")

def click(item):
    extent = item.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
    if extent.width <= 0 or extent.height <= 0:
        raise RuntimeError("GTK item is not visible: " + item.name)
    subprocess.run(["xdotool", "mousemove", str(extent.x + extent.width // 2),
                    str(extent.y + extent.height // 2), "click", "1"], check=True)

dialog = wait(find_dialog)
find = lambda text: next((child for child in descendants(dialog) if child.name == text), None)
item = find(filename)
if item is None:
    click(wait(lambda: find(bookmark)))
    item = wait(lambda: find(filename))
click(item)
button = next((child for child in descendants(dialog) if child.getRole() == pyatspi.ROLE_PUSH_BUTTON
               and child.name in ("Open", "Select", "Choose")), None)
if button is None or not button.queryAction().doAction(0):
    raise RuntimeError("GTK accept button could not be activated")
PY

cat >/tmp/folder-steps.sh <<'TEST'
set -euo pipefail
export LIBGL_ALWAYS_SOFTWARE=1 GSETTINGS_BACKEND=memory
export XDG_CONFIG_HOME=/test/config
install -d "$XDG_CONFIG_HOME/gtk-3.0"
printf '%s\n' 'file:///inputs Files for smoke' 'file:///shelves Folders for smoke' >"$XDG_CONFIG_HOME/gtk-3.0/bookmarks"

app=
log=
trap 'if [[ -n "$app" ]]; then cat "$log"; kill "$app" 2>/dev/null || true; fi' EXIT

launch() {
    local mode=$1 state=$2
    shift 2
    export XDG_DATA_HOME="/test/$state/data" XDG_CACHE_HOME="/test/$state/cache" XDG_RUNTIME_DIR="/test/$state/runtime"
    install -d -m 700 "$XDG_RUNTIME_DIR"
    export MONTERREY_DEV_SCRIPT="/test/$mode.js"
    printf 'globalThis.monterreyFolderSmoke = "%s";\n' "$mode" >"$MONTERREY_DEV_SCRIPT"
    cat /folder-smoke.js >>"$MONTERREY_DEV_SCRIPT"
    log="/test/$mode.log"
    timeout 70s /usr/bin/monterrey "$@" >"$log" 2>&1 &
    app=$!
}

wait_line() {
    for _ in {1..125}; do
        grep -Fxq "[page] $1" "$log" && return
        if grep -q 'FOLDER_FAIL' "$log" || ! kill -0 "$app" 2>/dev/null; then
            return 1
        fi
        sleep 0.15
    done
    echo "Did not observe $1" >&2
    return 1
}

finish() {
    wait "$app"
    grep -q 'no system keychain' "$log"
    cat "$log"
    app=
}

choose() {
    local window
    window=$(timeout 10s xdotool search --sync --onlyvisible --name "^$1$" | head -1)
    xdotool windowfocus --sync "$window"
    python3 /tmp/folder-picker.py "$@"
}

launch welcome fresh
wait_line 'FOLDER_OK welcome'
finish

install -d /test/expired/data/dev.monterrey.desktop
cat >/test/expired/data/dev.monterrey.desktop/server.json <<'JSON'
{"schemaVersion":1,"account":{"url":"http://server.invalid","name":"Expired test server","username":"reader","userId":1,"deviceId":1,"deviceName":"Desktop smoke"},"books":{"remote-only":{"summary":{"title":"A cached server book","format":"epub"},"addedAt":10,"detail":null}}}
JSON
launch prepare expired
wait_line 'FOLDER_READY file-picker'
choose 'Open books' 'Files for smoke' 'Outside Story.epub'
wait_line 'FOLDER_READY folder-picker'
choose 'Add a folder to your library' 'Folders for smoke' 'Étagère A 東京'
wait_line 'FOLDER_OK prepare'
finish

cd /shelves
launch resume expired 'Étagère A 東京'
wait_line 'FOLDER_READY enter'
main=$(xdotool search --onlyvisible --name '^Monterrey$' | head -1)
xdotool windowfocus --sync "$main" key Return
wait_line 'FOLDER_OK enter'
wait_line 'FOLDER_READY drop'
python3 /drag-source.py '/shelves/Étagère B ñ' &
source=$!
drag=$(timeout 10s xdotool search --sync --onlyvisible --name '^Monterrey file drop source$' | head -1)
xdotool mousemove --window "$drag" 55 52 mousedown 1 sleep 0.2 mousemove_relative --sync 16 0 sleep 0.2 \
    mousemove --window "$main" 520 260 sleep 0.55 mouseup 1
wait_line 'FOLDER_OK drop'
kill "$source"
finish

launch restore expired
wait_line 'FOLDER_OK restore'
finish
TEST
runuser -u monterrey-test -- xvfb-run -a -s '-screen 0 1280x960x24' dbus-run-session -- bash /tmp/folder-steps.sh
SCRIPT
