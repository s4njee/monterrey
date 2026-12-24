#!/usr/bin/env bash
# Runs accessibility.mjs, read-aloud.mjs and sound.mjs against a server of its own, with make_fixtures.py's library, and cleans up.
# Needs Go, Python with Pillow, and web/dist (npm run build). CHROME names the browser.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
address=127.0.0.1:18084
trap 'kill "${server:-}" 2>/dev/null || true; wait 2>/dev/null || true; rm -rf "$work"' EXIT

python3 -I "$root/tools/sample-library/make_fixtures.py" "$work/library" >/dev/null
(cd "$root/server" && go build -tags readium_nocloud -o "$work/monterrey" ./cmd/monterrey)
export READING_TOOLS_USER=ada READING_TOOLS_PASSWORD='a disposable password'
MONTERREY_LISTEN=$address MONTERREY_DATA_DIR="$work/data" MONTERREY_DISCOVERY=false \
    MONTERREY_LIBRARIES="Books=$work/library/Books,Comics=$work/library/Comics" MONTERREY_WEB_DIR="$root/web/dist" \
    MONTERREY_ADMIN_USER=$READING_TOOLS_USER MONTERREY_ADMIN_PASSWORD=$READING_TOOLS_PASSWORD \
    "$work/monterrey" >"$work/server.log" 2>&1 &
server=$!

# Wait for the last book the checks open to be listed.
jar=$work/cookies
ready=
for _ in $(seq 1 60); do
    if curl -fs -c "$jar" -H 'X-Monterrey-CSRF: 1' -H 'Content-Type: application/json' -o /dev/null \
        -d "{\"username\":\"$READING_TOOLS_USER\",\"password\":\"$READING_TOOLS_PASSWORD\"}" "http://$address/api/auth/login"; then
        ready=yes
        break
    fi
    sleep 1
done
[[ $ready ]] || { cat "$work/server.log" >&2; exit 1; }
for _ in $(seq 1 60); do
    books=$(curl -fs -b "$jar" "http://$address/api/books?limit=200")
    [[ $books == *'Sample Series #2'* && $books == *'Notes and Links'* && $books == *'A Small Field Guide'* && $books == *'Sound and Film'* ]] && break
    sleep 1
done

cd "$root/web"
node e2e/accessibility.mjs "http://$address" pages &
pages=$!
node e2e/read-aloud.mjs "http://$address" &
aloud=$!
node e2e/sound.mjs "http://$address" &
sound=$!
failed=0
node e2e/accessibility.mjs "http://$address" readers || failed=1
wait "$pages" || failed=1
wait "$aloud" || failed=1
wait "$sound" || failed=1
exit $failed
