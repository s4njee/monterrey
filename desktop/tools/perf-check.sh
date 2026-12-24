#!/usr/bin/env bash
# Run the reader performance suite in fresh profiles on Linux. Use Xvfb on CI.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
case_name=all
build=1
while (($#)); do
  case $1 in
    --no-build) build=0 ;;
    --case) shift; case_name=${1:?missing benchmark case} ;;
    *) echo 'usage: perf-check.sh [--no-build] [--case all|epub|pdf|cbz|cbr|cycles]' >&2; exit 2 ;;
  esac
  shift
done
case $case_name in all|epub|pdf|cbz|cbr|cycles) ;; *) echo "unknown benchmark case: $case_name" >&2; exit 2 ;; esac
runs=${PERF_RUNS:-3}
[[ $runs =~ ^[1-9][0-9]*$ ]] || { echo 'PERF_RUNS must be positive' >&2; exit 2; }

book=${PERF_BOOK:-$here/../tools/sample-library/books/Books/george-eliot_middlemarch.epub}
if [[ $case_name == all || $case_name == epub ]] && [[ ! -f $book ]]; then
  echo "perf-check: no $book (run tools/sample-library/fetch.sh)" >&2
  exit 2
fi

target=$here/target/perf
bin=${PERF_BINARY:-$target/release/monterrey}
if ((build)) && [[ -z ${PERF_BINARY:-} ]]; then
  npm --prefix "$here/../web" run build -- --mode desktop >/dev/null
  (cd "$here" && CARGO_TARGET_DIR=$target cargo build --release -p monterrey-desktop --features perf)
fi
[[ -x $bin ]] || { echo "perf-check: no instrumented binary at $bin" >&2; exit 2; }

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export LANG=C.UTF-8
natives() {
  local profile=$1 mode=$2 result=$3
  shift 3
  mkdir -p "$profile"
  if ! XDG_DATA_HOME="$profile/data" XDG_CACHE_HOME="$profile/cache" XDG_CONFIG_HOME="$profile/config" \
    MONTERREY_PERF="$mode" MONTERREY_PERF_OUT="$result" MONTERREY_PERF_T0="$(date +%s%N)" \
    timeout 150s "$bin" "$@" >"$profile/log" 2>&1; then
    cat "$profile/log" >&2
    return 1
  fi
  if [[ -n $result && ! -s $result ]]; then
    cat "$profile/log" >&2
    echo "perf-check: missing benchmark result ($result)" >&2
    return 1
  fi
}
run_epub() {
  mkdir -p "$scratch/results/epub"
  natives "$scratch/epub-profile" prepare '' "$book"
  for ((i=1; i<=runs; i++)); do
    echo "perf-check: EPUB resume $i of $runs" >&2
    natives "$scratch/epub-profile" measure "$scratch/results/epub/$i.json"
  done
}
fixtures=${PERF_FIXTURES:-$scratch/fixtures}
run_paged() {
  local format=$1 i
  export MONTERREY_PERF_FILES
  MONTERREY_PERF_FILES=$(python3 - "$fixtures" "$format" <<'PY'
from pathlib import Path
import json, sys
source = Path(sys.argv[1]).resolve()
files = dict(pdf=source/'scan.pdf', cbz=source/'issue.cbz', cbr=source/'issue.cbr')
keys = files if sys.argv[2]=='cycles' else [sys.argv[2]]
assert all(files[key].is_file() for key in keys), 'missing generated benchmark fixture'
print(json.dumps({key: str(files[key]) for key in keys}))
PY
)
  mkdir -p "$scratch/results/$format"
  if [[ $format == cycles ]]; then
    echo 'perf-check: 20 open/turn/close rounds across PDF, CBZ and CBR' >&2
    natives "$scratch/cycles-profile" cycles "$scratch/results/cycles/1.json"
  else
    for ((i=1; i<=runs; i++)); do
      echo "perf-check: ${format^^} first page $i of $runs" >&2
      natives "$scratch/$format-$i-profile" paged "$scratch/results/$format/$i.json"
    done
  fi
  unset MONTERREY_PERF_FILES
}
mkdir -p "$scratch/results"
if [[ $case_name != epub && -z ${PERF_FIXTURES:-} ]]; then
  python3 "$here/tools/perf-fixtures.py" "$fixtures"
fi
if [[ $case_name == all || $case_name == epub ]]; then run_epub; fi
if [[ $case_name == all ]]; then
  for format in pdf cbz cbr cycles; do run_paged "$format"; done
elif [[ $case_name != epub ]]; then
  run_paged "$case_name"
fi
python3 "$here/tools/perf-report.py" "$scratch/results"
