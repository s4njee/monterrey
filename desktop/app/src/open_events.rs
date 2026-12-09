//! A dismissible, process-local history shared by library windows. Navigation
//! is separate, so reloading the library does not re-open a book.

use std::collections::HashMap;
use std::sync::Mutex;

use monterrey_core::Response;
use monterrey_core::open::{OpenReport, Opened};
use serde::Serialize;
use serde_json::json;
use tauri::{AppHandle, Manager};

#[derive(Serialize)]
struct Batch {
    seq: u64,
    entries: Vec<Opened>,
}

#[derive(Serialize)]
struct Navigation {
    seq: u64,
    page: String,
}

#[derive(Default)]
struct History {
    next: u64,
    batches: Vec<Batch>,
    navigation: HashMap<String, u64>,
}

#[derive(Default)]
pub struct OpenEvents(Mutex<History>);

impl OpenEvents {
    fn push(&self, label: &str, report: OpenReport, navigate: bool) {
        if report.entries.is_empty() {
            return;
        }
        let mut state = self.0.lock().unwrap();
        state.next += 1;
        let seq = state.next;
        if navigate {
            state.navigation.insert(label.to_string(), seq);
        }
        state.batches.push(Batch { seq, entries: report.entries });
    }

    pub fn snapshot(&self, label: &str, resolve: impl Fn(&Opened) -> Opened) -> Response {
        let state = self.0.lock().unwrap();
        let batches: Vec<_> = state
            .batches
            .iter()
            .map(|batch| Batch { seq: batch.seq, entries: batch.entries.iter().map(&resolve).collect() })
            .collect();
        let navigation = state.navigation.get(label).and_then(|seq| {
            let entries = &batches.iter().find(|batch| batch.seq == *seq)?.entries;
            start_page(entries).map(|page| Navigation { seq: *seq, page })
        });
        Response { cache: Some("no-store"), ..Response::json(&json!({ "batches": batches, "navigation": navigation })) }
    }

    pub fn seen(&self, label: &str, seq: u64) {
        let mut state = self.0.lock().unwrap();
        if state.navigation.get(label) == Some(&seq) {
            state.navigation.remove(label);
        }
    }

    pub fn discard_navigation(&self, label: &str) {
        self.0.lock().unwrap().navigation.remove(label);
    }

    pub fn dismiss(&self, through: u64) {
        let mut state = self.0.lock().unwrap();
        state.batches.retain(|batch| batch.seq > through);
        state.navigation.retain(|_, seq| *seq > through);
    }
}

pub fn start_page(entries: &[Opened]) -> Option<String> {
    let mut first_folder = None;
    for entry in entries {
        match entry {
            Opened::Book { id, .. } => return Some(format!("/read/{id}")),
            // Wait rather than skipping the first selected PDF or opening it
            // before we know whether it can be read.
            Opened::CheckingPdf { .. } => return None,
            Opened::Folder { id, .. } => {
                first_folder.get_or_insert(id);
            }
            _ => {}
        }
    }
    let shelf = if entries.iter().any(|entry| matches!(entry, Opened::Failed { .. })) { "/#open-failure" } else { "/" };
    Some(first_folder.map_or_else(|| shelf.into(), |id| format!("/?folder={id}")))
}

pub fn publish(app: &AppHandle, label: &str, report: OpenReport, navigate: bool) {
    if report.entries.is_empty() {
        return;
    }
    app.state::<OpenEvents>().push(label, report, navigate);
    notify(app);
}

pub fn notify(app: &AppHandle) {
    for window in app.webview_windows().values() {
        let _ = window.eval("window.dispatchEvent(new Event('monterrey:opened'))");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    fn book(id: &str) -> OpenReport {
        OpenReport { entries: vec![Opened::Book { id: id.into(), name: format!("{id}.epub"), path: id.into() }] }
    }

    fn snapshot(events: &OpenEvents, label: &str) -> Value {
        serde_json::from_slice(&events.snapshot(label, Opened::clone).body).unwrap()
    }

    #[test]
    fn reports_survive_navigation_and_are_visible_to_other_windows() {
        let events = OpenEvents::default();
        events.push("main", book("cold"), false);
        assert!(snapshot(&events, "main")["navigation"].is_null(), "cold launch already chose its route");
        events.push("w2", book("next"), true);
        assert!(snapshot(&events, "main")["navigation"].is_null());
        assert_eq!(snapshot(&events, "w2")["navigation"]["page"], "/read/next");
        events.seen("w2", 2);
        assert!(snapshot(&events, "w2")["navigation"].is_null());
        events.discard_navigation("w2");
        assert_eq!(snapshot(&events, "main")["batches"].as_array().unwrap().len(), 2);
    }

    #[test]
    fn late_acknowledgement_or_dismissal_does_not_consume_a_newer_open() {
        let events = OpenEvents::default();
        events.push("main", book("first"), true);
        events.push("main", book("second"), true);
        events.seen("main", 1);
        events.dismiss(1);
        let remaining = snapshot(&events, "main");
        assert_eq!(remaining["batches"].as_array().unwrap().len(), 1);
        assert_eq!(remaining["navigation"]["seq"], 2);
        events.dismiss(2);
        assert!(snapshot(&events, "main")["batches"].as_array().unwrap().is_empty());
    }

    #[test]
    fn wait_for_a_leading_pdf_before_choosing_the_first_readable_book() {
        let events = OpenEvents::default();
        let mut report = book("epub");
        report.entries.insert(0, Opened::CheckingPdf { id: "pdf".into(), name: "x.pdf".into(), path: "x.pdf".into() });
        events.push("main", report, true);
        assert!(snapshot(&events, "main")["navigation"].is_null());
        let reply = events.snapshot("main", |entry| match entry {
            Opened::CheckingPdf { name, path, .. } => {
                Opened::Failed { name: name.clone(), path: path.clone(), error: "bad PDF".into(), retry_id: None }
            }
            _ => entry.clone(),
        });
        let resolved: Value = serde_json::from_slice(&reply.body).unwrap();
        assert_eq!(resolved["navigation"]["page"], "/read/epub");
        assert_eq!(resolved["batches"][0]["entries"][0]["error"], "bad PDF");
    }

    #[test]
    fn folder_only_targets_the_first_imported_folder_without_changing_file_opens() {
        let folder = |id: &str| Opened::Folder {
            id: id.into(),
            name: id.into(),
            path: id.into(),
            added: 0,
            updated: 0,
            removed: 0,
        };
        let mut entries = vec![folder("one"), folder("two")];
        assert_eq!(start_page(&entries).as_deref(), Some("/?folder=one"));
        entries.extend(book("comic").entries);
        assert_eq!(start_page(&entries).as_deref(), Some("/read/comic"));
    }

    #[test]
    fn failure_only_open_targets_the_recovery_controls() {
        let report = OpenReport::rejected(&["invalid.pdf".into()], "could not open");
        assert_eq!(start_page(&report.entries).as_deref(), Some("/#open-failure"));
    }
}
