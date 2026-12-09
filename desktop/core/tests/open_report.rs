use std::fs;
use std::path::Path;

use monterrey_core::open::Opened;
use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

#[test]
fn mixed_selection_retains_order_and_names_including_async_pdf_failure() {
    let root = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(root.path().join("data"), root.path().join("cache")));
    let books = root.path().join("A folder with spaces");
    fs::create_dir(&books).unwrap();
    let pdf = books.join("Échec différé.pdf");
    let epub = books.join("東京 Book.epub");
    let fixture = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/epub3.epub");
    fs::copy(fixture, &epub).unwrap();
    let mut damaged = b"%PDF-1.4\nnot a real PDF\n".to_vec();
    damaged.resize(700, b' ');
    fs::write(&pdf, damaged).unwrap();
    let missing = books.join("Missing book.cbz");
    let report = core.add_paths(&[pdf, missing, epub]);
    assert!(matches!(&report.entries[0], Opened::CheckingPdf { name, .. } if name == "Échec différé.pdf"));
    assert!(matches!(&report.entries[1], Opened::Failed { name, .. } if name == "Missing book.cbz"));
    assert!(matches!(&report.entries[2], Opened::Book { name, .. } if name == "東京 Book.epub"));
    assert!(matches!(report.entries[0].resolved(&core.store), Opened::CheckingPdf { .. }));
    let claim = core.handle(&Request { method: "POST", path: "/api/local/pdf/claim", query: "", body: b"{}" });
    let claim: Value = serde_json::from_slice(&claim.body).unwrap();
    let body = serde_json::to_vec(&json!({
        "token": claim["token"],
        "result": { "status": "failed", "message": "This PDF is damaged." }
    }))
    .unwrap();
    let complete = core.handle(&Request { method: "POST", path: "/api/local/pdf/complete", query: "", body: &body });
    assert_eq!(complete.status, 204);
    let resolved = report.entries[0].resolved(&core.store);
    assert!(matches!(&resolved,
        Opened::Failed { name, error, retry_id: Some(_), .. } if name == "Échec différé.pdf" && error == "This PDF is damaged."
    ));
    let Opened::CheckingPdf { id, .. } = &report.entries[0] else { unreachable!() };
    assert_eq!(serde_json::to_value(resolved).unwrap()["retryId"], id.as_str());
}
