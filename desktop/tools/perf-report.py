"""Check and export measurements from perf-check.sh."""

import json
import os
from pathlib import Path
import platform
import statistics
import sys


def limit(env, default):
    return float(os.environ.get(env, default))


root = Path(sys.argv[1])
# Use dedicated memory limits per format. PERF_MEMORY_MB is the legacy name
# for the EPUB budget. RSS has always been measured in MiB. The memory limits are
# about 20% over the largest sample of the first GitHub-hosted run (PERFORMANCE.md).
budgets = {
    'epub': (limit('PERF_FIRST_PAGE_MS', 1000), limit('PERF_MEMORY_MB', 720)),
    'pdf': (limit('PERF_PDF_FIRST_PAGE_MS', 1400), limit('PERF_PDF_MEMORY_MIB', 980)),
    'cbz': (limit('PERF_CBZ_FIRST_PAGE_MS', 1100), limit('PERF_CBZ_MEMORY_MIB', 970)),
    'cbr': (limit('PERF_CBR_FIRST_PAGE_MS', 2000), limit('PERF_CBR_MEMORY_MIB', 850)),
}
record = {
    'environment': {'platform': platform.platform(), 'runner': os.environ.get('RUNNER_OS'),
                    'runId': os.environ.get('GITHUB_RUN_ID'), 'imageVersion': os.environ.get('ImageVersion')},
    'cases': {},
}
results_only = os.environ.get('PERF_REPORT_ONLY') == '1'
memory_report = os.environ.get('PERF_MEMORY_REPORT_ONLY') == '1'
failed = False


def row(name, value, unit, bound, minimum=False, report=False):
    global failed
    ok = value >= bound if minimum else value <= bound
    failed |= not ok and not report
    note = 'ok' if ok else 'over (reported only)' if report else 'OVER'
    print(f"{name:44} {value:6.0f} {unit:4}  {'≥' if minimum else '≤'} {bound:.0f}  {note}")


print(f"{'measure':44} {'median':>8}  budget")
for case, (time_max, memory_max) in budgets.items():
    if not (root / case).exists():
        continue
    samples = [json.loads(p.read_text()) for p in sorted((root / case).glob('*.json'), key=lambda p: int(p.stem))]
    if not samples or any('error' in r or (case != 'epub' and r.get('format') != case) for r in samples):
        raise SystemExit(f'no valid {case} measurements')
    med = lambda k: statistics.median(r[k] for r in samples)
    memory = med('memoryMb') if case == 'epub' else statistics.median(r['settled']['memoryMiB'] for r in samples)
    row(f'{case.upper()} {"start to last-read page" if case == "epub" else "first painted page"}',
        med('firstPageMs'), 'ms', time_max, report=results_only)
    row(f'{case.upper()} settled process-tree RSS', memory, 'MiB', memory_max, report=memory_report)
    if case == 'epub':
        row('EPUB page-turn animation', med('fps'), 'fps', limit('PERF_MIN_FPS', 55), minimum=True, report=results_only)
        print(f"     startup {med('webviewMs'):.0f} ms to the webview, {med('pageMs'):.0f} ms to the page. "
              f"Turn median {med('turnMedianMs'):.0f} ms, p95 {med('turnP95Ms'):.0f} ms.")
    record['cases'][case] = {'firstPageMs': med('firstPageMs'), 'memoryMiB': memory,
                             'timeBudgetMs': time_max, 'memoryBudgetMiB': memory_max, 'runs': samples}
    print(f"     runs: {', '.join(str(r['memoryMb'] if case == 'epub' else r['settled']['memoryMiB']) for r in samples)} MiB")

reopen = root / 'cycles/1.json'
if reopen.exists():
    result = json.loads(reopen.read_text())
    cycles = result['cycles']
    expected = {(n, case) for n in range(1, 21) for case in ('pdf', 'cbz', 'cbr')}
    if (len(cycles) != len(expected) or {(row['n'], row['format']) for row in cycles} != expected or
            any(row['liveWorkers'] or row['rarWriting'] or row['cacheDiskBytes'] > row['cacheCapBytes'] or
                row['cacheBytes'] > row['cacheCapBytes'] for row in cycles) or
            result['workersStarted'] != result['workersTerminated'] or result['workersStarted'] < 21):
        raise SystemExit('reopen cycles did not verify worker termination and disk limits')
    peak = max(row['cacheDiskBytes'] for row in cycles)
    settled_memory = [row['memoryMiB'] for row in cycles]
    warmed = [row for row in cycles if 6 <= row['n'] <= 10]
    late = [row for row in cycles if row['n'] > 15]
    drift = max(0, statistics.median(row['memoryMiB'] for row in late) - statistics.median(row['memoryMiB'] for row in warmed))
    row('Open/close peak RSS', max(settled_memory), 'MiB', limit('PERF_CYCLE_MEMORY_MIB', 1440), report=memory_report)
    # About 20% over the largest hosted sample, like the other memory limits (PERFORMANCE.md):
    # still fails a leak of 3.5 MiB per open, added to the quietest hosted run's samples.
    row('Open/close RSS drift after warmup', drift, 'MiB', limit('PERF_CYCLE_DRIFT_MIB', 96), report=memory_report)
    print(f"{len(cycles)} open/turn/close cycles in one webview. {result['workersTerminated']} workers terminated, none live.")
    print(f"Managed cache peaked at {peak / (1 << 20):.1f} MiB of {cycles[-1]['cacheCapBytes'] / (1 << 20):.0f} MiB. "
          f"After close RSS {settled_memory[0]:.0f}–{max(settled_memory):.0f} MiB, last {settled_memory[-1]:.0f} MiB.")
    record['cycles'] = {**result, 'peakMemoryMiB': max(settled_memory), 'warmDriftMiB': drift, 'peakCacheDiskBytes': peak}

if output := os.environ.get('PERF_RESULTS'):
    path = Path(output)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(record, indent=2) + '\n')
sys.exit(int(failed))
