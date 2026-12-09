//! Performance budgets (D3, SD3.4), compiled only with `--features perf`
//! (desktop/tools/perf-check.sh). The shipped app has none of this.
//!
//! `MONTERREY_PERF=prepare`: once a book is showing, read a few pages, then quit
//! (the session is saved, so the next start reopens that page).
//! `MONTERREY_PERF=measure`: report the time from `MONTERREY_PERF_T0` (Unix ns,
//! taken just before starting the app) to the first page, turn 20 pages timing
//! each turn and every animation frame, rest, measure memory, write the result
//! to `MONTERREY_PERF_OUT` as JSON, and quit.

use serde_json::{Value, json};
use tauri::{AppHandle, Manager};

use crate::windows::Windows;
use monterrey_core::{Core, Response};
use std::sync::Arc;

pub fn script() -> Option<String> {
    let mode = std::env::var("MONTERREY_PERF").ok()?;
    if matches!(mode.as_str(), "paged" | "cycles") {
        let files = std::env::var("MONTERREY_PERF_FILES").ok().and_then(|raw| serde_json::from_str::<Value>(&raw).ok());
        let config = json!({"mode": mode, "files": files});
        return Some(format!("window.__MONTERREY_PAGED_PERF__ = {config};\n{}", include_str!("perf-paged.js")));
    }
    Some(format!("window.__MONTERREY_PERF__ = {};\n{SCRIPT}", json!(mode)))
}

const SCRIPT: &str = r#"
(() => {
  const mode = window.__MONTERREY_PERF__
  const post = (what, body) => fetch('/api/local/perf/' + what, { method: 'POST', body: JSON.stringify(body ?? {}) })
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
  const raf = () => new Promise((r) => requestAnimationFrame(r))
  const frames = () => [...document.querySelectorAll('iframe')].filter((f) => f.style.visibility !== 'hidden')
  // A chapter frame is showing, loaded, with text or its images decoded (a cover page has no text).
  const shown = () => frames().some((f) => {
    try {
      const d = f.contentDocument
      if (d?.readyState !== 'complete' || !d.body) return false
      const images = [...d.images]
      return d.body.innerText.trim().length > 0 || (images.length > 0 && images.every((i) => i.complete && i.naturalWidth > 0))
    } catch { return false }
  })
  // Which chapter frame shows and how far it's scrolled.
  const where = () => frames().map((f) => { try { const s = f.contentDocument.scrollingElement; return f.src + ':' + Math.round(s.scrollLeft) + ':' + Math.round(s.scrollTop) } catch { return '' } }).join('|')
  const turn = () => window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
  const ready = () => location.pathname.startsWith('/read/') && shown()
  const poll = setInterval(async () => {
    if (!ready()) return
    clearInterval(poll)
    const at = performance.timeOrigin + performance.now()
    if (mode === 'prepare') {
      await sleep(1000)
      for (let i = 0; i < 12; i++) { turn(); await sleep(400) }
      await sleep(5000) // the position is saved
      post('quit')
      return
    }
    await post('first-page', { at, origin: performance.timeOrigin })
    await sleep(1500)
    const turns = [], intervals = []
    for (let i = 0; i < 20; i++) {
      const before = where()
      const t = performance.now()
      let last = t, previous = before, steady = 0
      turn()
      // Until the page changed and held still for two frames (the animation ended).
      while (performance.now() - t < 3000) {
        await raf()
        const now = performance.now()
        intervals.push(now - last)
        last = now
        const here = where()
        if (here !== before && here === previous) { if (++steady >= 2) break } else steady = 0
        previous = here
      }
      turns.push(performance.now() - t)
      await sleep(150)
    }
    await sleep(3000) // at rest
    post('done', { turns, intervals })
  }, 10)
})()
"#;

fn percentile(values: &[f64], p: f64) -> f64 {
    if values.is_empty() {
        return 0.0;
    }
    let mut v = values.to_vec();
    v.sort_by(f64::total_cmp);
    v[((v.len() - 1) as f64 * p).round() as usize]
}

/// Answers `/api/local/perf/...`.
pub fn handle(app: &AppHandle, path: &str, body: &[u8]) -> Response {
    let body: Value = serde_json::from_slice(body).unwrap_or(Value::Null);
    let state = app.state::<Perf>();
    match path {
        "/api/local/perf/first-page" => {
            let t0 = std::env::var("MONTERREY_PERF_T0").ok().and_then(|t| t.parse::<f64>().ok()).unwrap_or(0.0) / 1e6;
            let at = body["at"].as_f64().unwrap_or(0.0);
            let origin = body["origin"].as_f64().unwrap_or(at);
            if let Ok(mut first) = state.first_page_ms.lock() {
                *first = (t0 > 0.0).then_some(at - t0);
            }
            if let Ok(mut page) = state.page_ms.lock() {
                *page = Some((origin - t0, at - origin));
            }
            Response::no_content()
        }
        "/api/local/perf/done" => {
            let num = |k: &str| -> Vec<f64> {
                body[k].as_array().map(|a| a.iter().filter_map(Value::as_f64).collect()).unwrap_or_default()
            };
            let (turns, intervals) = (num("turns"), num("intervals"));
            let frame_ms = percentile(&intervals, 0.5).max(1.0);
            // A frame counts as late when it took more than one and a half refreshes.
            let late = intervals.iter().filter(|i| **i > 1.5 * frame_ms.max(1000.0 / 60.0)).count();
            let result = json!({
                "firstPageMs": state.first_page_ms.lock().ok().and_then(|f| *f).map(f64::round),
                // Of which: until the page starts loading (app and webview), then the page.
                "webviewMs": state.page_ms.lock().ok().and_then(|p| *p).map(|p| p.0.round()),
                "pageMs": state.page_ms.lock().ok().and_then(|p| *p).map(|p| p.1.round()),
                "turnMedianMs": percentile(&turns, 0.5).round(),
                "turnP95Ms": percentile(&turns, 0.95).round(),
                "frameMedianMs": (frame_ms * 10.0).round() / 10.0,
                "frameP95Ms": (percentile(&intervals, 0.95) * 10.0).round() / 10.0,
                "fps": (1000.0 / frame_ms).round(),
                "lateFrames": late,
                "frames": intervals.len(),
                "memoryMb": tree_rss_mb().round(),
            });
            report(app, &result)
        }
        "/api/local/perf/paged-result" => report(app, &body),
        "/api/local/perf/sample" => {
            let core = app.state::<Arc<Core>>();
            let (used, cap, writing) = core.store.cache_usage();
            let rar = core.store.cache_dir().join("rar");
            // Independently verify the logical lengths on disk, including
            // staging files. Do not count covers or state outside the budget.
            let disk: u64 =
                ["rar", "pages", "server-covers"].iter().map(|dir| disk_bytes(&core.store.cache_dir().join(dir))).sum();
            let solid_caches = std::fs::read_dir(rar)
                .into_iter()
                .flatten()
                .flatten()
                .filter(|entry| entry.path().join("complete-v2").is_file())
                .count();
            Response::json(&json!({"memoryMiB": tree_rss_mb().round(), "cacheBytes": used,
                "cacheDiskBytes": disk, "cacheCapBytes": cap, "rarWriting": writing, "solidCaches": solid_caches}))
        }
        "/api/local/perf/quit" => {
            app.state::<Windows>().remember_session(app);
            app.exit(0);
            Response::no_content()
        }
        _ => Response::error(404, "not found"),
    }
}

fn disk_bytes(path: &std::path::Path) -> u64 {
    match path.symlink_metadata() {
        Ok(meta) if meta.is_file() => meta.len(),
        Ok(meta) if meta.is_dir() => {
            std::fs::read_dir(path).into_iter().flatten().flatten().map(|child| disk_bytes(&child.path())).sum()
        }
        _ => 0,
    }
}

fn report(app: &AppHandle, result: &Value) -> Response {
    if let Some(out) = std::env::var_os("MONTERREY_PERF_OUT")
        && let Err(error) = std::fs::write(out, serde_json::to_vec_pretty(result).expect("JSON benchmark result"))
    {
        eprintln!("Could not write the benchmark result: {error}");
        app.exit(1);
        return Response::error(500, &error.to_string());
    }
    println!("{result}");
    app.state::<Windows>().remember_session(app);
    app.exit(i32::from(result.get("error").is_some()));
    Response::no_content()
}

#[derive(Default)]
pub struct Perf {
    first_page_ms: std::sync::Mutex<Option<f64>>,
    page_ms: std::sync::Mutex<Option<(f64, f64)>>,
}

/// Resident memory of this process and its children (WebKit's web and network
/// processes), in MB. Linux only.
pub fn tree_rss_mb() -> f64 {
    let me = std::process::id();
    let mut parents = std::collections::HashMap::new();
    let mut rss = std::collections::HashMap::new();
    for entry in std::fs::read_dir("/proc").into_iter().flatten().flatten() {
        let Ok(pid) = entry.file_name().to_string_lossy().parse::<u32>() else { continue };
        let Ok(stat) = std::fs::read_to_string(format!("/proc/{pid}/stat")) else { continue };
        let ppid =
            stat.rsplit(')').next().and_then(|s| s.split_whitespace().nth(1)).and_then(|p| p.parse::<u32>().ok());
        let kb = std::fs::read_to_string(format!("/proc/{pid}/status")).ok().and_then(|s| {
            s.lines().find(|l| l.starts_with("VmRSS:")).and_then(|l| l.split_whitespace().nth(1)?.parse::<u64>().ok())
        });
        if let (Some(ppid), Some(kb)) = (ppid, kb) {
            parents.insert(pid, ppid);
            rss.insert(pid, kb);
        }
    }
    let mut total = 0;
    for (&pid, &kb) in &rss {
        let mut p = pid;
        while p != 0 && p != me {
            p = *parents.get(&p).unwrap_or(&0);
        }
        if p == me {
            total += kb;
        }
    }
    total as f64 / 1024.0
}
