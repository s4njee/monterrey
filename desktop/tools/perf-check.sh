#!/usr/bin/env bash
# Checks Monterrey Desktop's performance budgets (plan SD3.4) on this machine:
#
#   - start to the last-read page (the app reopens it), in ms;
#   - EPUB page turns: frames per second during the turn animation;
#   - memory at rest after 20 turns (the app and WebKit's processes), in MB.
#
# Builds a release binary with the `perf` feature into target/perf (the shipped
# binary has no measuring code), reads Middlemarch to a page and quits, then
# starts it PERF_RUNS times without arguments and takes the median of each.
#
#   desktop/tools/perf-check.sh [--no-build]
#
# Budgets (override for slower machines, e.g. CI):
#   PERF_FIRST_PAGE_MS  start to the last-read page        (default 1000)
#   PERF_MIN_FPS        frames per second during turns      (default 55)
#   PERF_MEMORY_MB      memory at rest; the D0 baseline was
#                       339 MB, plus 20%                     (default 407)
#   PERF_REPORT_ONLY    set to 1 to report without failing on time and fps
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
book=${PERF_BOOK:-$here/../tools/sample-library/books/Books/george-eliot_middlemarch.epub}
runs=${PERF_RUNS:-3}
first_page_ms=${PERF_FIRST_PAGE_MS:-1000}
min_fps=${PERF_MIN_FPS:-55}
memory_mb=${PERF_MEMORY_MB:-407}
target=$here/target/perf

if [[ ! -f $book ]]; then
  echo "perf-check: no $book (run tools/sample-library/fetch.sh)" >&2
  exit 2
fi
if [[ ${1:-} != --no-build ]]; then
  if command -v npm >/dev/null; then
    npm --prefix "$here/../web" run build >/dev/null
  elif [[ ! -f $here/../web/dist/index.html ]]; then
    echo "perf-check: no web/dist and no npm to build it" >&2
    exit 2
  fi
  (cd "$here" && CARGO_TARGET_DIR=$target cargo build --release -p monterrey-desktop --features perf)
fi
bin=$target/release/monterrey

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export XDG_DATA_HOME=$scratch/data XDG_CACHE_HOME=$scratch/cache

# Open the book, read a few pages, quit: the next start reopens that page.
MONTERREY_PERF=prepare timeout 120 "$bin" "$book" >/dev/null 2>&1

for i in $(seq 1 "$runs"); do
  MONTERREY_PERF=measure MONTERREY_PERF_OUT=$scratch/run$i.json MONTERREY_PERF_T0=$(date +%s%N) \
    timeout 120 "$bin" >/dev/null 2>&1 || true
  if [[ ! -s $scratch/run$i.json ]]; then
    echo "perf-check: run $i didn't finish" >&2
    exit 1
  fi
done

python3 - "$scratch" "$runs" "$first_page_ms" "$min_fps" "$memory_mb" "${PERF_REPORT_ONLY:-0}" <<'EOF'
import json, statistics, sys
scratch, runs, first_ms, min_fps, memory_mb, report_only = sys.argv[1], int(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4]), float(sys.argv[5]), sys.argv[6] == "1"
results = [json.load(open(f"{scratch}/run{i}.json")) for i in range(1, runs + 1)]
med = lambda k: statistics.median(r[k] for r in results if r.get(k) is not None)
rows = [
    ("Start to the last-read page", med("firstPageMs"), "ms", first_ms, "max", True),
    ("Frames per second while turning", med("fps"), "fps", min_fps, "min", True),
    ("Memory at rest after 20 turns", med("memoryMb"), "MB", memory_mb, "max", False),
]
print(f"{'measure':34} {'median':>8}  budget")
failed = False
for name, value, unit, budget, kind, timing in rows:
    ok = value <= budget if kind == "max" else value >= budget
    note = "ok" if ok else ("over (reported only)" if timing and report_only else "OVER")
    failed |= not ok and not (timing and report_only)
    print(f"{name:34} {value:6.0f} {unit:3}  {'≤' if kind == 'max' else '≥'} {budget:.0f}  {note}")
print(f"start: {med('webviewMs'):.0f} ms until the page starts loading (app and webview), {med('pageMs'):.0f} ms for the page")
print(f"turns: median {med('turnMedianMs'):.0f} ms, p95 {med('turnP95Ms'):.0f} ms; "
      f"frame p95 {med('frameP95Ms'):.1f} ms; late frames {[r['lateFrames'] for r in results]} of {[r['frames'] for r in results]}")
print("runs:", json.dumps(results))
sys.exit(1 if failed else 0)
EOF
