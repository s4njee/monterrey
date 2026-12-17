# Desktop reader performance

## GitHub-hosted reference run

On December 16, 2026 the suite ran for the first time on a GitHub-hosted runner (image
`ubuntu-24.04`, version 20261129.29) with WebKitGTK 2.52.6 and software rendering on a
1440 × 1024 Xvfb display. CI's memory limits come from this run: about 20% over the
largest single sample of each case, the method the local reference below used.

| Case | Time, median | Settled RSS, median (runs) | Memory limit |
|---|---:|---:|---:|
| EPUB, Middlemarch resume | 1,264 ms | 594 MiB (603, 594, 581) | 720 MiB |
| PDF, 48-page 53 MB image scan | 969 ms | 764 MiB (760, 820, 764) | 980 MiB |
| CBZ, 16 × 1,200 × 1,800-pixel JPEG pages | 1,008 ms | 803 MiB (803, 809, 799) | 970 MiB |
| CBR, same pages in a cold solid RAR5 | 1,015 ms | 709 MiB (709, 712, 700) | 850 MiB |

EPUB turns measured 63 fps, with a 59 ms median turn and 98 ms p95. The 60 open, turn and
close cycles peaked at 1,200 MiB after close (limit 1,440 MiB) and grew 30 MiB after warmup.
All 21 workers terminated, and the derived cache peaked at 25.5 MiB.
Timing stays report-only on CI; EPUB resume, at 1,264 ms, is over its 1,000 ms budget.

The hosted runner uses about 110 MiB more than the local reference below for EPUB, and 180 to
230 MiB more for each paged format. The local limits would have failed every paged case.

### Growth after warmup

The growth gate compares the median after-close RSS of rounds 16–20 with that of rounds 6–10,
about 30 book opens apart. Six hosted runs from December 16 to 17 measured 30, 11, 42, 13, 79
and 53 MiB. The 79 MiB run failed the first limit, 64 MiB, and passed when run again. The
samples show memory rising 1 to 5 MiB a round, with occasional jumps: in the 53 MiB run every
format rose about 50 MiB at once at round 16, where the second window starts. That is the web
process growing its heap, not a leak each time a book closes. The limit is now 96 MiB, about
20% over the largest sample. A leak of 3.5 MiB per open, added to the quietest run's
samples, still fails it (108 MiB), while 3 MiB just passes (95 MiB). A smaller leak can't be
told from this noise in 60 cycles. The after-close peak limit (1,440 MiB) bounds
the total either way.

## Ubuntu 24.04 reference run

The suite ran offline on December 4, 2026 in Ubuntu 24.04 with WebKitGTK 2.52.6 and software rendering on a 1440 × 1024 Xvfb display. The confirmation container was limited to two CPUs and 8 GiB. This is a local reference, not a GitHub-hosted measurement.

| Case | Time, median | Settled RSS, median | Reference limits |
|---|---:|---:|---|
| EPUB, Middlemarch resume | 982 ms | 487 MiB | 1,000 ms, 55 fps minimum, 600 MiB |
| PDF, 48-page 53 MB image scan | 1,148 ms | 583 MiB | 1,400 ms, 720 MiB |
| CBZ, 16 × 1,200 × 1,800-pixel JPEG pages | 834 ms | 576 MiB | 1,100 ms, 700 MiB |
| CBR, same pages in a cold solid RAR5 | 1,105 ms | 500 MiB | 2,000 ms, 625 MiB |

Each row is the median of three runs. EPUB resume includes launching the process. The other timings start when opening the already indexed book from the library and end after the first page is painted. CBR starts with no extracted pages. These PDF times include loading the reader interface and are not comparable to the parser-only timings in the original PDF spike. EPUB animated turns measured 63 fps on the confirmation run.

RSS sums the app and its WebKit descendants, so shared mappings can be counted more than once. EPUB settles after 20 page turns. The other cases settle after the first page, with a 1.5-second pause and no active solid RAR writer. The memory limits allow roughly 20% over the largest single-format sample from the two local runs. On CI, timing and frame rate are report-only.

## Repeated opens and cache pressure

One webview performed 20 open, page-turn and close rounds for each paged format, 60 cycles in total. The PDF inspector and readers created 21 native workers. All 21 terminated and no worker was live after any close. Derived cache use levelled off at 25.4 MiB against the 2 GiB cap. After-close RSS warmed up over the first few rounds and reached a peak of 877 MiB. The median for rounds 16–20 was 10 MiB higher than for rounds 6–10. The probe gates the after-close peak at 1,050 MiB and the post-warmup median growth at 64 MiB (CI now uses the hosted limits above).

The separate [cache-pressure smoke](tools/cache-budget-smoke-linux.sh) passed startup eviction with more than 2 GiB of synthetic cache entries, re-extraction, and cleanup on removal.

## Typography checks

On December 5, a Linux WebKitGTK 2.54.4 run of the [typography smoke](tools/typography-smoke.js)
observed the spacing preview in about 3 ms and the size change with the target passage
visible within 76–235 ms across three runs. Rapid preview inputs did not save preferences,
and the reflows did not write intermediate reading positions. The elapsed times are
probe observations, not frame timings or release thresholds.

The same day's [EPUB benchmark](tools/perf-check.sh) used two CPU cores and the local
Middlemarch fixture offline. Across three runs in the Ubuntu 24.04 runtime container
(8 GiB), median resume was 940 ms, settled RSS 311 MiB, and page-turn animation 91 fps.
All three medians met the reference limits above. A separate report-only run on the
CachyOS host measured 1,029 ms, 326 MiB, and 91 fps. It is not directly comparable to
the Ubuntu reference.

## Running and recalibrating

Use an X11 display or run under `dbus-run-session -- xvfb-run -a -s '-screen 0 1440x1024x24'`. The suite builds a release binary with the `perf` feature in a separate target directory. `--no-build` reuses it, and `--case epub|pdf|cbz|cbr|cycles` runs a single workload. Set `PERF_RESULTS` to save the raw runs. `PERF_REPORT_ONLY=1` reports time and fps without failing on either. The shipped app is built without the measuring feature.

The Desktop job uploads `desktop-performance` with the raw samples. Its limits are provisional until the same workload has run on a hosted runner. The repository's last GitHub Actions run did not start any runner jobs. GitHub reported a billing or spending-limit problem. Keep the local reference separate from the hosted calibration. [GitHub Actions run](https://github.com/s4njee/monterrey/actions/runs/45287297592)
