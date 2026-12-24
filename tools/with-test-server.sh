#!/usr/bin/env bash
# Runs a command against a throwaway Cafe server that holds the difficult books of
# tools/sample-library/make_fixtures.py, then stops the server and deletes its data:
#   tools/with-test-server.sh <server binary> <command> [arguments…]
# The command finds the server in MONTERREY_TEST_SERVER, and the only account, an admin, in
# MONTERREY_TEST_USER and MONTERREY_TEST_PASSWORD. It runs in the folder this was started from.
#   PORT=18084               another port
#   LIBRARY=/some/folder     a library made before (with Books and Comics in it), kept afterwards
#   WEB_DIR=/some/dist       another build of the web app than web/dist
#   PYTHON=python3           a Python that has Pillow
set -euo pipefail
[[ $# -ge 2 ]] || { sed -n '2,10s/^# \{0,1\}//p' "$0" >&2; exit 2; }
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
binary=$1
shift

work=$(mktemp -d)
server=
stop() {
    if [[ -n $server ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
    rm -rf "$work"
}
trap stop EXIT

library=${LIBRARY:-$work/library}
if [[ -z ${LIBRARY:-} ]]; then
    mkdir "$library" "$work/data"
    "${PYTHON:-python3}" -I "$root/tools/sample-library/make_fixtures.py" "$library" >&2
else
    mkdir "$work/data"
fi

export MONTERREY_TEST_SERVER=http://127.0.0.1:${PORT:-18084}
export MONTERREY_TEST_USER=ada
export MONTERREY_TEST_PASSWORD='a disposable password'
if curl -fs "$MONTERREY_TEST_SERVER/healthz" >/dev/null; then
    echo "something already answers at $MONTERREY_TEST_SERVER; set PORT" >&2
    exit 1
fi
env MONTERREY_LISTEN="${MONTERREY_TEST_SERVER#http://}" MONTERREY_DATA_DIR="$work/data" MONTERREY_DISCOVERY=false \
    MONTERREY_WATCH=false MONTERREY_BACKUP_INTERVAL=0 MONTERREY_WEB_DIR="${WEB_DIR:-$root/web/dist}" \
    MONTERREY_LIBRARIES="Books=$library/Books,Comics=$library/Comics" \
    MONTERREY_ADMIN_USER="$MONTERREY_TEST_USER" MONTERREY_ADMIN_PASSWORD="$MONTERREY_TEST_PASSWORD" \
    "$binary" >"$work/server.log" 2>&1 &
server=$!

# The books are there once both folders have been scanned.
ready=
for _ in $(seq 1 120); do
    kill -0 "$server" 2>/dev/null || break
    if grep -q '"scan finished","library":"Books"' "$work/server.log" && grep -q '"scan finished","library":"Comics"' "$work/server.log"; then
        ready=1
        break
    fi
    sleep 0.5
done
if [[ -z $ready ]]; then
    echo "the test server didn't start:" >&2
    tail -n 40 "$work/server.log" >&2
    exit 1
fi

status=0
"$@" || status=$?
if ((status)); then
    echo "the test server's last lines:" >&2
    tail -n 20 "$work/server.log" >&2
fi
exit "$status"
