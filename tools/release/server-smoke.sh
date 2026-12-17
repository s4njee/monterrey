#!/usr/bin/env bash
# Starts a server binary on an empty library and checks that it answers with its version:
#   tools/release/server-smoke.sh <binary> <version>
set -euo pipefail
binary=${1:?usage: server-smoke.sh <binary> <version>}
version=${2:?usage: server-smoke.sh <binary> <version>}
data=$(mktemp -d)
log=$data/server.log
MONTERREY_LISTEN=127.0.0.1:8099 MONTERREY_DATA_DIR="$data" MONTERREY_LIBRARY_ROOT="$data" \
    MONTERREY_DISCOVERY=false "$binary" >"$log" 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null || true; rm -rf "$data"' EXIT
for _ in $(seq 1 20); do curl -fs 127.0.0.1:8099/healthz >/dev/null && break; sleep 1; done
info=$(curl -fsS 127.0.0.1:8099/api/info) || { cat "$log" >&2; exit 1; }
echo "$info"
grep -q "\"version\":\"$version\"" <<<"$info" || { echo "expected version $version" >&2; exit 1; }
