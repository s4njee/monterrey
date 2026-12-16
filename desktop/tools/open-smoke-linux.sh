#!/usr/bin/env bash
# Exercise a packaged Linux webview, its native GTK dialog/menu, and real X11 file drops.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: open-smoke-linux.sh <pdf-spike.deb|rpm>}")
source "$here/smoke-package-linux.sh"
smoke_package "$package"
image=monterrey-open-smoke-a11y:22.04
if [[ $format == rpm ]]; then smoke_fedora_image; fi
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'EOF'
FROM public.ecr.aws/docker/library/ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core \
    xdotool python3-gi gir1.2-gtk-3.0 python3-pyatspi at-spi2-core && rm -rf /var/lib/apt/lists/*
EOF
fi

docker run --rm -i --network none -v "$package:/app.$format:ro" \
    -v "$here/smoke-package-linux.sh:/install-package.sh:ro" \
    -v "$here/open-smoke.js:/open-smoke.js:ro" \
    -v "$here/gtk-drag-source.py:/tmp/drag-source.py:ro" \
    -v "$here/../core/tests/fixtures:/fixtures:ro" "$image" bash -se <<'SCRIPT'
source /install-package.sh
smoke_install_package
export LANG=C.UTF-8
install -d /books
useradd --system --home-dir /test --user-group monterrey-test
install -d -o monterrey-test /test
install -d /pdfs
printf 'not a ZIP file\n' > '/books/01 broken comic.cbz'
cp /fixtures/epub3.epub '/books/02 La nuit 東京.epub'
cp /fixtures/nested.cbz '/books/03 Issue 12 漫画.cbz'
printf 'not an EPUB file\n' > '/books/04 Bad Book Ω.epub'
printf '%%PDF-1.4\nthis is not a real PDF\n' > '/pdfs/PDF with a damaged interior Ω.pdf'
truncate -s 700 '/pdfs/PDF with a damaged interior Ω.pdf'

cat >/tmp/pick-files.py <<'PY'
import subprocess
import time
import pyatspi

def descendants(node, depth=0):
    if depth < 14:
        for child in node:
            if child is not None:
                yield child
                yield from descendants(child, depth + 1)

def find_dialog():
    for app in pyatspi.Registry.getDesktop(0):
        for window in app:
            if window is not None and window.name == "Open books":
                return window
    return None

def wait(find):
    for _ in range(50):
        result = find()
        if result is not None:
            return result
        time.sleep(.10)
    return None

dialog = wait(find_dialog)
if dialog is None:
    raise RuntimeError("GTK Open books dialog is not accessible")

def file_cell():
    return next((child for child in descendants(dialog) if child.name.startswith("01 broken comic")), None)

def click(item):
    extent = item.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
    if extent.width <= 0 or extent.height <= 0:
        raise RuntimeError("GTK item is not visible: " + item.name)
    subprocess.run(["xdotool", "mousemove", str(extent.x + extent.width // 2),
                    str(extent.y + extent.height // 2), "click", "1"], check=True)

cell = file_cell()
if cell is None:
    bookmark = next((child for child in descendants(dialog) if child.name == "Books for smoke"), None)
    if bookmark is None:
        raise RuntimeError("GTK library test bookmark is missing")
    click(bookmark)
    cell = wait(file_cell)
if cell is None:
    raise RuntimeError("GTK did not show the four test files: " + repr([(n.getRoleName(), n.name) for n in descendants(dialog)][:100]))

click(cell)
subprocess.run(["xdotool", "key", "ctrl+a"], check=True)
button = next((child for child in descendants(dialog)
               if child.getRole() == pyatspi.ROLE_PUSH_BUTTON and child.name == "Open"), None)
if button is None or not button.queryAction().doAction(0):
    raise RuntimeError("GTK Open button could not be activated")
PY

cat >/tmp/open-steps.sh <<'TEST'
set -euo pipefail
export XDG_DATA_HOME=/test/data XDG_CACHE_HOME=/test/cache XDG_CONFIG_HOME=/test/config
export XDG_RUNTIME_DIR=/test/runtime MONTERREY_DEV_SCRIPT=/open-smoke.js
export LIBGL_ALWAYS_SOFTWARE=1 GSETTINGS_BACKEND=memory
install -d -m 700 "$XDG_RUNTIME_DIR"
install -d "$XDG_CONFIG_HOME/gtk-3.0"
printf '%s\n' 'file:///books Books for smoke' >"$XDG_CONFIG_HOME/gtk-3.0/bookmarks"
cd /books
paths=(*)
log=/test/open.log
timeout 120s /usr/bin/monterrey "${paths[@]}" >"$log" 2>&1 &
app=$!
trap 'cat "$log"; kill "$app" 2>/dev/null || true' EXIT

wait_line() {
    for _ in {1..135}; do
        grep -Fxq "[page] $1" "$log" && return
        if grep -q 'OPEN_FAIL' "$log" || ! kill -0 "$app" 2>/dev/null; then
            return 1
        fi
        sleep 0.15
    done
    echo "Did not observe $1" >&2
    return 1
}

chooser() {
    timeout 10s xdotool search --sync --onlyvisible --name '^Open books$' | head -1
}

pick_all() {
    local dialog
    dialog=$(chooser)
    xdotool windowfocus --sync "$dialog"
    python3 /tmp/pick-files.py
}

wait_line 'OPEN_OK cold'
wait_line 'OPEN_READY second'
timeout 12s /usr/bin/monterrey "${paths[@]}"
wait_line 'OPEN_OK second'

wait_line 'OPEN_READY picker'
pick_all
wait_line 'OPEN_OK picker'

wait_line 'OPEN_READY menu'
main=$(xdotool search --onlyvisible --name '^Monterrey$' | head -1)
xdotool windowfocus --sync "$main" key ctrl+o
pick_all
wait_line 'OPEN_OK menu'

wait_line 'OPEN_READY drop'
python3 /tmp/drag-source.py "${paths[@]}" &
source=$!
drag=$(timeout 10s xdotool search --sync --onlyvisible --name '^Monterrey file drop source$' | head -1)
xdotool mousemove --window "$drag" 55 52 mousedown 1 sleep 0.2 mousemove_relative --sync 16 0 sleep 0.2 \
    mousemove --window "$main" 520 260 sleep 0.55 mouseup 1
wait_line 'OPEN_OK drop'
kill "$source"

wait_line 'OPEN_READY cancel'
dialog=$(chooser)
xdotool windowfocus --sync "$dialog" key Escape
wait_line 'OPEN_OK cancel'

wait_line 'OPEN_READY all-fail'
timeout 12s /usr/bin/monterrey "${paths[0]}"
wait_line 'OPEN_OK all-fail'

wait_line 'OPEN_READY pdf'
timeout 12s /usr/bin/monterrey '/pdfs/PDF with a damaged interior Ω.pdf' "${paths[1]}"
wait_line 'OPEN_OK pdf'
wait "$app"
TEST
runuser -u monterrey-test -- xvfb-run -a -s '-screen 0 1280x960x24' dbus-run-session -- bash /tmp/open-steps.sh
SCRIPT
