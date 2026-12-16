#!/usr/bin/env bash
# Compare the desktop app and HTTP web reader with the same WebKitGTK.
# Writes four pairs of PNGs and measurements for each.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# The image linux-packages.sh builds, tagged with the Rust pinned in rust-toolchain.toml.
rust=$(sed -n 's/^channel = "\(.*\)"/\1/p' "$here/../rust-toolchain.toml")

if [[ ${1:-} == --display ]]; then
    sandbox=$(mktemp -d)
    trap 'python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1])" "$sandbox"' EXIT
    export HOME="$sandbox" XDG_RUNTIME_DIR="$sandbox/runtime" NO_AT_BRIDGE=1
    mkdir -m 700 "$XDG_RUNTIME_DIR"
    if [[ ${FIDELITY_PRIVATE_DISPLAY:-0} == 1 ]]; then
        dbus-run-session -- bash "$0" --session
    else
        dbus-run-session -- xvfb-run -a -s '-screen 0 1040x1150x24' bash "$0" --session
    fi
    exit
fi

if [[ ${1:-} == --session ]]; then
    ulimit -c 0
    profile=$(mktemp -d)
    server_pid=
    app_pid=
    cleanup() {
        if [[ -n $app_pid ]]; then kill "$app_pid" 2>/dev/null || true; wait "$app_pid" 2>/dev/null || true; fi
        if [[ -n $server_pid ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
        if [[ -f "$profile/server.log" ]]; then cp "$profile/server.log" "$FIDELITY_OUT/server.log"; fi
        python3 -c 'import shutil,sys; shutil.rmtree(sys.argv[1])' "$profile"
    }
    trap cleanup EXIT
    mkdir -p "$profile/"{books,server}
    cp "$FIDELITY_FIXTURES/"{epub3-fidelity,fixed-layout}.epub "$profile/books/"
    export LIBGL_ALWAYS_SOFTWARE=1
    export FIDELITY_SCRIPT="$here/epub-fidelity.js"
    export FIDELITY_PASSWORD
    FIDELITY_PASSWORD=$(python3 -c 'import secrets; print(secrets.token_hex(16))')
    export MONTERREY_LISTEN="127.0.0.1:${FIDELITY_PORT:-18091}" MONTERREY_DATA_DIR="$profile/server"
    export MONTERREY_LIBRARIES="Fidelity=$profile/books" MONTERREY_WEB_DIR="$FIDELITY_WEB"
    export MONTERREY_ADMIN_USER=fidelity-smoke MONTERREY_ADMIN_PASSWORD="$FIDELITY_PASSWORD"
    export MONTERREY_WATCH=false MONTERREY_DISCOVERY=false MONTERREY_BACKUP_INTERVAL=0
    "$FIDELITY_SERVER" >"$profile/server.log" 2>&1 &
    server_pid=$!
    for _ in {1..180}; do
        if grep -q '"msg":"scan finished".*"saved":2' "$profile/server.log"; then break; fi
        if ! kill -0 "$server_pid" 2>/dev/null; then break; fi
        sleep 0.1
    done
    if ! grep -q '"msg":"scan finished".*"saved":2' "$profile/server.log"; then cat "$profile/server.log"; exit 1; fi

    : >"$FIDELITY_OUT/results.ndjson"
    failures=0
    for surface in desktop web; do
        for scenario in composition vertical footnote fixed; do
            export XDG_CONFIG_HOME="$profile/$surface-$scenario/config"
            export XDG_DATA_HOME="$profile/$surface-$scenario/data"
            export XDG_CACHE_HOME="$profile/$surface-$scenario/cache"
            mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME"
            export FIDELITY_CASE=$scenario FIDELITY_PNG="$FIDELITY_OUT/$surface-$scenario.png"
            log="$FIDELITY_OUT/$surface-$scenario.log"
            if [[ $surface == web ]]; then
                timeout 32s "$FIDELITY_DRIVERS/web" "http://localhost:${FIDELITY_PORT:-18091}/" >"$log" 2>&1 || true
            else
                book=epub3-fidelity
                if [[ $scenario == fixed ]]; then book=fixed-layout; fi
                LD_PRELOAD="$FIDELITY_DRIVERS/desktop.so" "$FIDELITY_APP" "$profile/books/$book.epub" >"$log" 2>&1 &
                app_pid=$!
                for _ in {1..240}; do
                    if grep -Eq '^FIDELITY_(RESULT|FAIL)' "$log" || ! kill -0 "$app_pid" 2>/dev/null; then break; fi
                    sleep 0.1
                done
                kill "$app_pid" 2>/dev/null || true
                wait "$app_pid" 2>/dev/null || true
                app_pid=
            fi
            if ! result=$(grep '^FIDELITY_RESULT ' "$log") || [[ ! -s $FIDELITY_PNG ]]; then
                printf '%s %s failed\n' "$surface" "$scenario" >&2
                grep -E '^FIDELITY_(RESOURCE|FAIL)' "$log" >&2 || tail -12 "$log" >&2
                failures=$((failures + 1))
                continue
            fi
            printf '%s\n' "${result#FIDELITY_RESULT }" | tee -a "$FIDELITY_OUT/results.ndjson"
        done
    done
    if ((failures)); then exit 1; fi
    python3 "$here/epub-fidelity-report.py" "$FIDELITY_OUT"
    exit
fi

if [[ $# != 4 ]]; then
    echo 'usage: epub-fidelity-linux.sh <executable|deb> <static-linux-server> <web-dist> <output-dir>' >&2
    exit 2
fi
bundle=$(realpath "$1")
export FIDELITY_SERVER FIDELITY_WEB FIDELITY_OUT FIDELITY_FIXTURES
FIDELITY_SERVER=$(realpath "$2")
FIDELITY_WEB=$(realpath "$3")
mkdir -p "$4"
FIDELITY_OUT=$(realpath "$4")
FIDELITY_FIXTURES=$(realpath "$here/../core/tests/fixtures")
drivers=$(mktemp -d)
trap 'python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1])" "$drivers"' EXIT
if [[ $bundle == *.deb ]]; then
    docker run --rm --network none --user "$(id -u):$(id -g)" \
        -v "$here:/probe:ro" -v "$drivers:/drivers" "monterrey-linux-build:22.04-rust$rust" bash -ec '
        cc -O2 -Wall -Wextra -Werror /probe/epub-fidelity-webkit.c -o /drivers/web $(pkg-config --cflags --libs webkit2gtk-4.1)
        cc -O2 -Wall -Wextra -Werror -fPIC -shared -DFIDELITY_PRELOAD /probe/epub-fidelity-webkit.c -o /drivers/desktop.so $(pkg-config --cflags --libs webkit2gtk-4.1) -ldl'
    fonts=()
    if [[ -n ${FIDELITY_CJK_FONT:-} ]]; then
        fonts=(-v "$(realpath "$FIDELITY_CJK_FONT"):/usr/local/share/fonts/fidelity-cjk.ttc:ro")
    fi
    docker run --rm --init --network none --tmpfs /tmp:exec,mode=1777 \
        -e "RUN_UID=$(id -u)" -e "RUN_GID=$(id -g)" \
        -v "$bundle:/app.deb:ro" -v "$here:/probe:ro" -v "$drivers:/drivers:ro" \
        -v "$FIDELITY_SERVER:/monterrey-server:ro" -v "$FIDELITY_WEB:/web:ro" \
        -v "$FIDELITY_OUT:/output" -v "$FIDELITY_FIXTURES:/fixtures:ro" "${fonts[@]}" \
        monterrey-orca-linux:22.04 bash -ec '
        dpkg -i /app.deb >/dev/null
        account=$(getent passwd "$RUN_UID" | cut -d: -f1)
        if [[ -z $account ]]; then
            if ! getent group "$RUN_GID" >/dev/null; then groupadd -g "$RUN_GID" fidelity; fi
            useradd -M -u "$RUN_UID" -g "$RUN_GID" fidelity
            account=fidelity
        fi
        export FIDELITY_APP=/usr/bin/monterrey FIDELITY_SERVER=/monterrey-server FIDELITY_WEB=/web
        export FIDELITY_OUT=/output FIDELITY_FIXTURES=/fixtures FIDELITY_DRIVERS=/drivers
        export GDK_BACKEND=x11 WEBKIT_DISABLE_DMABUF_RENDERER=1
        runuser -u "$account" -- bash /probe/epub-fidelity-linux.sh --display'
else
    export FIDELITY_APP="$bundle" FIDELITY_DRIVERS="$drivers"
    # pkg-config expands into compiler flags.
    cc -O2 -Wall -Wextra -Werror "$here/epub-fidelity-webkit.c" -o "$drivers/web" $(pkg-config --cflags --libs webkit2gtk-4.1)
    cc -O2 -Wall -Wextra -Werror -fPIC -shared -DFIDELITY_PRELOAD "$here/epub-fidelity-webkit.c" \
        -o "$drivers/desktop.so" $(pkg-config --cflags --libs webkit2gtk-4.1) -ldl
    export GDK_BACKEND=x11 WEBKIT_DISABLE_DMABUF_RENDERER=1
    bash "$0" --display
fi
