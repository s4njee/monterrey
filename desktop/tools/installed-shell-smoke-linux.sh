#!/usr/bin/env bash
# Native menu regression with physical X11 events and a real window manager.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: installed-shell-smoke-linux.sh <pdf-spike.deb|rpm>}")
source "$here/smoke-package-linux.sh"
smoke_package "$package"
image=monterrey-verify-linux:22.04
if [[ $format == rpm ]]; then smoke_fedora_image; fi
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'IMAGE'
FROM public.ecr.aws/docker/library/ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core xdotool python3-pyatspi \
    at-spi2-core openbox x11-utils && rm -rf /var/lib/apt/lists/*
IMAGE
fi
docker run --rm --init -i --network none -v "$package:/app.$format:ro" \
    -v "$here/smoke-package-linux.sh:/install-package.sh:ro" \
    -v "$here/installed-shell-smoke.js:/probe.js:ro" \
    -v "$here/installed-shell-smoke.py:/native.py:ro" "$image" bash -se <<'SCRIPT'
source /install-package.sh
smoke_install_package
useradd --system --home-dir /test --user-group monterrey-test
install -d -o monterrey-test -m 700 /test /test/runtime
export LANG=C.UTF-8 XDG_RUNTIME_DIR=/test/runtime XDG_DATA_HOME=/test/data XDG_CONFIG_HOME=/test/config
export XDG_CACHE_HOME=/test/cache GSETTINGS_BACKEND=memory LIBGL_ALWAYS_SOFTWARE=1 MONTERREY_DEV_SCRIPT=/probe.js
runuser -u monterrey-test -- dbus-run-session -- xvfb-run -a -s '-screen 0 1440x1024x24' bash -ec '
    openbox --sm-disable >/tmp/openbox.log 2>&1 &
    manager=$!
    trap "kill $manager 2>/dev/null || true" EXIT
    timeout 150s python3 /native.py
'
SCRIPT
