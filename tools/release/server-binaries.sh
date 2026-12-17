#!/usr/bin/env bash
# Builds the server for Linux and macOS, Intel and ARM, as release files:
#   tools/release/server-binaries.sh <version> <commit> <out-dir>
#   → <out-dir>/cafe-server_<version>_linux_amd64, …_linux_arm64, …_macos_amd64, …_macos_arm64
# The server has no C code, so one machine cross-compiles all four.
set -euo pipefail
version=${1:?usage: server-binaries.sh <version> <commit> <out-dir>}
commit=${2?usage: server-binaries.sh <version> <commit> <out-dir>}
out=${3:?usage: server-binaries.sh <version> <commit> <out-dir>}
root=$(cd "$(dirname "$0")/../.." && pwd)
mkdir -p "$out"
out=$(cd "$out" && pwd)
pkg=monterrey/server/internal/httpapi
cd "$root/server"
for target in linux/amd64 linux/arm64 darwin/amd64 darwin/arm64; do
    os=${target%/*} arch=${target#*/}
    name=cafe-server_${version}_${os/darwin/macos}_$arch
    CGO_ENABLED=0 GOOS=$os GOARCH=$arch go build -trimpath -tags=readium_nocloud,nodynamic \
        -ldflags "-s -w -X $pkg.Version=$version -X $pkg.Commit=$commit" -o "$out/$name" ./cmd/monterrey
    echo "$out/$name"
done
