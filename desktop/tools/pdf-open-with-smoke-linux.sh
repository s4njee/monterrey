#!/usr/bin/env bash
# Exercise PDF Open With in a real file manager using an isolated desktop and
# an existing default PDF handler. The host's associations are never touched.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: pdf-open-with-smoke-linux.sh <pdf-spike.deb|rpm>}")
source "$here/smoke-package-linux.sh"
smoke_package "$package"
fixtures=$(realpath "$here/../core/tests/fixtures")
base=monterrey-pdf-spike-runtime:22.04
image=monterrey-pdf-open-with:22.04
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
    xdotool python3-gi gir1.2-gtk-3.0 python3-pyatspi at-spi2-core desktop-file-utils thunar shared-mime-info libglib2.0-bin \
    && rm -rf /var/lib/apt/lists/*
IMAGE
fi

docker run --rm --init -i --network none -v "$package:/app.$format:ro" \
    -v "$here/smoke-package-linux.sh:/install-package.sh:ro" \
    -v "$fixtures:/fixtures:ro" -v "$here/pdf-open-with-smoke.js:/probe.js:ro" \
    -v "$here/thunar-open-with.py:/open-with.py:ro" "$image" bash -se <<'SCRIPT'
export LANG=C.UTF-8
export XDG_DATA_HOME=/test/data XDG_CONFIG_HOME=/test/config XDG_CACHE_HOME=/test/cache XDG_RUNTIME_DIR=/test/runtime
export GSETTINGS_BACKEND=memory LIBGL_ALWAYS_SOFTWARE=1 MONTERREY_DEV_SCRIPT=/probe.js
useradd --system --home-dir /test --user-group monterrey-test
install -d -m 755 /books
install -d -m 700 -o monterrey-test /test "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"
install -d -m 755 -o monterrey-test "$XDG_DATA_HOME/applications"
cp /fixtures/field-guide.pdf '/books/Field guide résumé.pdf'
cp /fixtures/rotated-scan.pdf '/books/Rotated scan Ω.pdf'

cat >"$XDG_DATA_HOME/applications/existing-pdf-reader.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Existing PDF Reader
Exec=/bin/true %F
MimeType=application/pdf;
DESKTOP
cat >"$XDG_CONFIG_HOME/mimeapps.list" <<'MIME'
[Default Applications]
application/pdf=existing-pdf-reader.desktop;
MIME
chown monterrey-test "$XDG_CONFIG_HOME/mimeapps.list"
before=$(sha256sum <"$XDG_CONFIG_HOME/mimeapps.list")
runuser -u monterrey-test -- update-desktop-database "$XDG_DATA_HOME/applications"
runuser -u monterrey-test -- gio info -a standard::content-type '/books/Field guide résumé.pdf' | grep -F 'standard::content-type: application/pdf'
runuser -u monterrey-test -- gio mime application/pdf | grep -F 'Default application for “application/pdf”: existing-pdf-reader.desktop'

# desktop-file-utils already exists, so the registration trigger runs as
# on an ordinary desktop. Don't force an update or set a new default here.
source /install-package.sh
smoke_install_package
desktop=$(grep -l '^Exec=monterrey ' /usr/share/applications/*.desktop)
desktop-file-validate "$desktop"
grep -Eq '^MimeType=.*application/pdf;' "$desktop"
desktop_id=$(basename "$desktop")
runuser -u monterrey-test -- gio mime application/pdf >/tmp/after-associations
cat /tmp/after-associations
grep -F 'Default application for “application/pdf”: existing-pdf-reader.desktop' /tmp/after-associations
grep -Fxq $'\t'"$desktop_id" /tmp/after-associations
test "$(sha256sum <"$XDG_CONFIG_HOME/mimeapps.list")" = "$before"

cat >/tmp/open-with-steps.sh <<'TEST'
set -euo pipefail
log=/test/thunar.log
thunar /books >"$log" 2>&1 &
manager=$!
trap 'cat "$log"; kill "$manager" 2>/dev/null || true' EXIT
wait_line() {
    for _ in {1..150}; do
        grep -Fxq "[page] $1" "$log" && return
        if grep -q 'PDF_OPEN_WITH_FAIL' "$log"; then return 1; fi
        sleep 0.12
    done
    echo "Did not observe $1" >&2
    return 1
}
window=$(timeout 10s xdotool search --sync --onlyvisible --class '^Thunar$' | head -1)
# Thunar's detailed list exposes the filename cells and their bounds to AT-SPI.
xdotool windowfocus --sync "$window" key --clearmodifiers ctrl+2
python3 /open-with.py 'Field guide résumé.pdf'
wait_line 'PDF_OPEN_WITH_OK cold'

xdotool windowraise "$window" windowfocus --sync "$window"
python3 /open-with.py 'Rotated scan Ω.pdf'
wait_line 'PDF_OPEN_WITH_OK running'
gio mime application/pdf | grep -F 'Default application for “application/pdf”: existing-pdf-reader.desktop'
TEST
runuser -u monterrey-test -- xvfb-run -a -s '-screen 0 1280x960x24' dbus-run-session -- bash /tmp/open-with-steps.sh
SCRIPT
