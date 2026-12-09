#!/usr/bin/env bash
# Run in a disposable, offline container. Both kills happen inside it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: crash-smoke-linux.sh <pdf-spike.deb>}")
docker run --rm -i --network none \
    -v "$package:/app.deb:ro" -v "$here/crash-smoke.js:/crash-smoke.js:ro" \
    -v "$here/../core/tests/fixtures:/fixtures:ro" \
    monterrey-pdf-spike-runtime:22.04 bash -se <<'TEST'
export LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1
export XDG_DATA_HOME=/test/data XDG_CACHE_HOME=/test/cache XDG_RUNTIME_DIR=/test/runtime
install -d -o nobody /test
install -d -m 700 -o nobody "$XDG_RUNTIME_DIR"
install -d /books
cp /fixtures/epub3.epub /books/private-test-filename.epub
dpkg -i /app.deb >/dev/null
dpkg-query -W libwebkit2gtk-4.1-0
profile=$XDG_DATA_HOME/dev.monterrey.desktop
marker=$profile/session.active
diagnostics=$profile/monterrey.log

wait_line() {
    local line=$1 log=$2 runner=$3
    for _ in {1..100}; do
        grep -Fxq "[page] $line" "$log" && return
        if grep -q 'CRASH_FAIL' "$log" || ! kill -0 "$runner" 2>/dev/null; then
            cat "$log" >&2
            return 1
        fi
        sleep 0.15
    done
    cat "$log" >&2
    echo "Did not observe $line" >&2
    return 1
}

run() {
    local mode=$1 log=/tmp/crash-$1.log runner render_pid
    shift
    export MONTERREY_DEV_SCRIPT=/tmp/crash-$mode.js
    printf 'globalThis.monterreyCrashTest = "%s";\n' "$mode" > "$MONTERREY_DEV_SCRIPT"
    if [[ $mode == stale ]]; then
        # The follow-up document is a fresh shell load after using the real link.
        printf '%s\n' 'if (location.pathname === "/") globalThis.monterreyCrashTest = "stale-library";' >> "$MONTERREY_DEV_SCRIPT"
    fi
    cat /crash-smoke.js >> "$MONTERREY_DEV_SCRIPT"
    timeout 35s runuser -u nobody -- dbus-run-session -- xvfb-run -a /usr/bin/monterrey "$@" > "$log" 2>&1 &
    runner=$!
    case $mode in
        abrupt|retry-crash)
            if [[ $mode == abrupt ]]; then
                wait_line "CRASH_READY $mode" "$log" "$runner"
            else
                wait_line "CRASH_OK $mode" "$log" "$runner"
            fi
            pkill -KILL -u nobody -x monterrey
            if wait "$runner"; then
                echo "The killed app reported a clean exit" >&2
                return 1
            fi
            test -f "$marker"
            ;;
        renderer)
            wait_line "CRASH_READY renderer" "$log" "$runner"
            render_pid=$(pgrep -u nobody -x WebKitWebProces)
            test -n "$render_pid"
            kill -KILL "$render_pid"
            wait_line "CRASH_OK renderer" "$log" "$runner"
            wait "$runner"
            grep -q '^renderer ' "$marker"
            ;;
        *)
            wait_line "CRASH_OK $mode" "$log" "$runner"
            wait "$runner"
            test ! -e "$marker"
            ;;
    esac
    cat "$log"
}

run seed /books/private-test-filename.epub
grep -q '"session":\["/read/' "$profile/windows.json"
run abrupt
# The unexpected exit skips even a valid new command-line book.
run retry-crash /fixtures/epub2-ncx-only.epub
run safe /fixtures/epub2-ncx-only.epub
test "$(grep -c 'startup-after-unclean-exit' "$diagnostics")" = 2

run renderer /books/private-test-filename.epub
run renderer-relaunch /fixtures/epub2-ncx-only.epub
grep -q ' renderer-stopped$' "$diagnostics"
grep -q ' startup-after-renderer-stop$' "$diagnostics"

run seed /books/private-test-filename.epub
mv /books/private-test-filename.epub /books/moved.epub
run stale
grep -q ' book-request-failed HTTP 404$' "$diagnostics"
if grep -q 'private-test-filename\|/books/\|/fixtures/' "$diagnostics"; then
    echo "Publication path leaked into the diagnostic log" >&2
    exit 1
fi
test "$(wc -c < "$diagnostics")" -le 131072
TEST
