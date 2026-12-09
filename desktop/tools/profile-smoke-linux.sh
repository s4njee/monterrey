#!/usr/bin/env bash
# Test an upgrade from the old, unversioned 0.1.0 build and the recovery UI.
# Both .debs must be packaged release builds with the pdf-spike feature for the harness.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
old=$(realpath "${1:?usage: profile-smoke-linux.sh <legacy.deb> <new.deb>}")
new=$(realpath "${2:?pass the new package as the second argument}")

docker run --rm -i --network none --tmpfs /full:rw,size=2m,mode=1777 \
    -v "$old:/old.deb:ro" -v "$new:/new.deb:ro" \
    -v "$here/profile-smoke.js:/profile-smoke.js:ro" \
    -v "$here/../core/tests/fixtures:/fixtures:ro" \
    monterrey-pdf-spike-runtime:22.04 bash -se <<'TEST'
set -o pipefail
export LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1
profile=dev.monterrey.desktop
run() {
    local mode=$1 work=$2 runner result=/tmp/profile-$1.log
    export XDG_DATA_HOME="$work/data" XDG_CACHE_HOME="$work/cache" XDG_RUNTIME_DIR="$work/runtime"
    install -d -m 700 -o nobody "$XDG_RUNTIME_DIR"
    export MONTERREY_DEV_SCRIPT=/tmp/profile-$mode.js
    printf 'globalThis.monterreyProfileTest = "%s";\n' "$mode" > "$MONTERREY_DEV_SCRIPT"
    cat /profile-smoke.js >> "$MONTERREY_DEV_SCRIPT"
    timeout 30s runuser -u nobody -- dbus-run-session -- xvfb-run -a /usr/bin/monterrey > "$result" 2>&1 &
    runner=$!
    for _ in {1..140}; do
        grep -Eq 'PROFILE_(OK|FAIL)' "$result" && break
        kill -0 "$runner" 2>/dev/null || break
        sleep 0.15
    done
    if [[ $mode != recover ]]; then
        kill "$runner" 2>/dev/null || true
        wait "$runner" 2>/dev/null || true
    else
        wait "$runner"
    fi
    cat "$result"
    grep -Fxq "[page] PROFILE_OK $mode" "$result"
    ! grep -q 'PROFILE_FAIL' "$result"
}

dpkg -i /old.deb >/dev/null
install -d -o nobody /legacy
run seed /legacy
legacy=/legacy/data/$profile
if grep -q schemaVersion "$legacy/library.json" "$legacy/state.json"; then
    echo "The legacy package already uses versioned profiles." >&2
    exit 1
fi
printf '%s' '{"account":{"url":"http://localhost:1","name":"Legacy test server","username":"t","userId":1,"deviceId":1,"deviceName":"legacy"},"cursor":12}' > "$legacy/server.json"
printf '%s' '{"geometry":{"main":{"width":900,"height":600}},"zoom":1.1,"session":["/"]}' > "$legacy/windows.json"
chown nobody "$legacy/server.json" "$legacy/windows.json"

dpkg -i /new.deb >/dev/null
dpkg-query -W libwebkit2gtk-4.1-0
cp -a /legacy /upgrade
run upgrade /upgrade
grep -Fxq '[page] PROFILE_PEER_OK' /tmp/profile-upgrade.log
grep -q '"schemaVersion":1' "/upgrade/data/$profile/state.json"

cp -a /legacy /readonly
chmod 0555 "/readonly/data/$profile"
run readonly /readonly
cmp "$legacy/state.json" "/readonly/data/$profile/state.json"

cp -a /legacy/data /full/data
chown nobody /full
dd if=/dev/zero of=/full/fill bs=4096 2>/tmp/disk-full.log && exit 1
grep -q 'No space left on device' /tmp/disk-full.log
# Runtime and cache must stay on a writable volume so WebKitGTK still starts.
install -d -o nobody /space
ln -s /full/data /space/data
run full /space
cmp "$legacy/state.json" "/full/data/$profile/state.json"

broken=/upgrade/data/$profile/state.json
cp "$legacy/state.json" "$broken.bak"
printf '{broken' > "$broken"
run recover /upgrade
grep -Fxq '{broken' "$broken.broken"
grep -q '"schemaVersion":1' "$broken"
run reopened /upgrade

future=/upgrade/data/$profile/windows.json
printf '%s' '{"schemaVersion":999,"futureData":true}' > "$future"
cp "$future" /tmp/future.expected
run future /upgrade
cmp "$future" /tmp/future.expected
TEST
