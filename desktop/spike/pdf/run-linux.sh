#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
package=$(realpath "${1:?usage: run-linux.sh <pdf-spike.deb|rpm> [runs|reader|publication]}")
source "$here/../../tools/smoke-package-linux.sh"
smoke_package "$package"
runs=${2:-3}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
chmod 755 "$scratch"
if [[ $runs == publication ]]; then
    mkdir "$scratch/fixtures"
    cp "$here/../../core/tests/fixtures/"{scripted,epub3}.epub "$scratch/fixtures/"
    python3 - "$scratch/fixtures" <<'PY'
from pathlib import Path
import sys
from zipfile import ZipFile

fixtures = Path(sys.argv[1])
with ZipFile(fixtures / "scripted.epub") as book:
    (fixtures / "probe.png").write_bytes(book.read("OEBPS/local.png"))
PY
    smoke="$here/../../tools/publication-smoke.js"
elif [[ $runs == reader ]]; then
    python3 "$here/fixtures.py" "$scratch/fixtures" --reader
else
    python3 "$here/fixtures.py" "$scratch/fixtures"
fi
smoke=${smoke:-$here/reader-smoke.js}

image=monterrey-pdf-spike-runtime:22.04
if [[ $format == rpm ]]; then smoke_fedora_image; fi
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - <<'EOF'
FROM ubuntu:22.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/*
EOF
fi

docker run --rm --network none \
    -v "$package:/app.$format:ro" -v "$scratch/fixtures:/fixtures:ro" \
    -v "$here/../../tools/smoke-package-linux.sh:/install-package.sh:ro" \
    -v "$smoke:/reader-smoke.js:ro" "$image" \
    sh -ec '
        . /install-package.sh
        smoke_install_package
        wc -c /usr/bin/monterrey /app.*
        export LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1
        if [ "$1" = publication ]; then
            profile=$(mktemp -d)
            chown nobody "$profile"
            export XDG_DATA_HOME="$profile/data" XDG_CACHE_HOME="$profile/cache"
            export MONTERREY_DEV_SCRIPT=/reader-smoke.js
            timeout 45s runuser -u nobody -- dbus-run-session -- xvfb-run -a /usr/bin/monterrey /fixtures/scripted.epub /fixtures/epub3.epub
            exit
        fi
        if [ "$1" = reader ]; then
            profile=$(mktemp -d)
            chown nobody "$profile"
            export XDG_DATA_HOME="$profile/data" XDG_CACHE_HOME="$profile/cache"
            export MONTERREY_DEV_SCRIPT=/reader-smoke.js
            cp -r /fixtures /books
            timeout 45s runuser -u nobody -- dbus-run-session -- xvfb-run -a /usr/bin/monterrey \
                /books/field-guide.pdf /books/empty.pdf
            timeout 45s runuser -u nobody -- dbus-run-session -- xvfb-run -a /usr/bin/monterrey 2>&1 |
                while IFS= read -r line; do
                    printf "%s\n" "$line"
                    if [ "$line" = "[page] PDF_READER_REMOVE" ]; then
                        rm /books/field-guide.pdf
                    fi
                done
            exit
        fi
        export MONTERREY_PDF_FIXTURES=/fixtures
        for n in $(seq "$1"); do
            profile=$(mktemp -d)
            chown nobody "$profile"
            export XDG_DATA_HOME="$profile/data" XDG_CACHE_HOME="$profile/cache"
            timeout 40s runuser -u nobody -- dbus-run-session -- xvfb-run -a /usr/bin/monterrey
        done
    ' run-pdf-spike "$runs" 2>&1 | tee "$scratch/result.log"

if [[ $runs == publication ]]; then
    rg -xq '\[page\] PUBLICATION_SMOKE_OK' "$scratch/result.log"
    exit
elif [[ $runs == reader ]]; then
    test "$(awk '/^\[page\] PDF_READER_OK / {count++} END {print count+0}' "$scratch/result.log")" = 2
    exit
fi

python3 - "$scratch/result.log" "$runs" <<'PY'
import json
import sys
from pathlib import Path

results = [json.loads(line.removeprefix("PDF_SPIKE ")) for line in Path(sys.argv[1]).read_text().splitlines()
           if line.startswith("PDF_SPIKE ")]
if len(results) != int(sys.argv[2]) or any("error" in result for result in results):
    sys.exit("The PDF spike did not complete successfully on every run.")
PY
