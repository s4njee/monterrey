#!/usr/bin/env bash
# Real keyboard events and Orca's own speech output on the installed app.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: orca-smoke-linux.sh <pdf-spike.deb> [epub|pdf|comic|settings]}")
scope=${2:-all}
case $scope in all|epub|pdf|comic|settings) ;; *) exit 2 ;; esac
image=monterrey-orca-linux:22.04
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'IMAGE'
FROM public.ecr.aws/docker/library/ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core openbox xdotool \
    orca speech-dispatcher speech-dispatcher-espeak-ng alsa-utils && rm -rf /var/lib/apt/lists/*
IMAGE
fi
docker run --rm --init -i --network none -v "$package:/app.deb:ro" \
    -v "$here/../core/tests/fixtures:/fixtures:ro" -v "$here/orca-smoke.js:/probe.js:ro" \
    -v "$here/orca-smoke.py:/steps.py:ro" "$image" bash -se -- "$scope" <<'SCRIPT'
dpkg -i /app.deb >/dev/null
dpkg-query -W libwebkit2gtk-4.1-0 orca
useradd --system --home-dir /test --user-group runner
install -d -m 700 -o runner /test /test/runtime
printf 'pcm.!default { type null }\n' >/test/.asoundrc
sed -i 's/^# AudioOutputMethod "pulse"/AudioOutputMethod "alsa"/; s/^#DefaultModule espeak-ng/DefaultModule espeak-ng/' /etc/speech-dispatcher/speechd.conf
export LANG=C.UTF-8 XDG_RUNTIME_DIR=/test/runtime GSETTINGS_BACKEND=memory LIBGL_ALWAYS_SOFTWARE=1
export MONTERREY_DEV_SCRIPT=/probe.js
export MONTERREY_ORCA_SCOPE=$1
# Orca opens --debug-file in buffered mode by default. Make that file line
# buffered so each real utterance is observable before the next input.
cat >/tmp/orca-line-log.py <<'PY'
import runpy

def line_buffered(*args, **kwargs):
    return open(*args, buffering=1, **kwargs)

runpy.run_path('/usr/bin/orca', init_globals={'open': line_buffered}, run_name='__main__')
PY
runuser -u runner -- dbus-run-session -- xvfb-run -a -s '-screen 0 1440x1000x24' bash -ec '
    openbox --sm-disable >/test/openbox.log 2>&1 &
    speech-dispatcher -d -t 0
    python3 /tmp/orca-line-log.py -e speech -d braille --debug-file /test/orca.log >/test/orca-stdout.log 2>&1 &
    screen_reader=$!
    trap "kill $screen_reader 2>/dev/null || true" EXIT
    if ! timeout 320s python3 /steps.py; then
        for log in /test/orca-stdout.log /test/app.log /test/orca.log; do
            if [[ -f "$log" ]]; then tail -n 22 "$log"; fi
        done
        exit 1
    fi
'
SCRIPT
