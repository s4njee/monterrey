//! Times a library scan: `cargo run --release -p monterrey-core --example scan -- <folder>`
//! More folders are scanned after the first. `SCAN_DECADES=1` prints the comics of each
//! decade, to compare with the server's (backlog B9.1).
use monterrey_core::{Core, Request, Store};

#[cfg(target_os = "linux")]
unsafe extern "C" {
    fn setlocale(category: i32, locale: *const std::ffi::c_char) -> *const std::ffi::c_char;
}

fn main() {
    // UnRAR needs a UTF-8 locale to open names with accents. GTK sets the reader's in the app.
    #[cfg(target_os = "linux")]
    unsafe {
        setlocale(0, c"C.UTF-8".as_ptr()); // 0: LC_CTYPE
    }
    let folder = std::env::args().nth(1).expect("usage: scan <folder>");
    let tmp = std::env::temp_dir().join(format!("monterrey-scan-{}", std::process::id()));
    let store = Store::open(tmp.join("data"), tmp.join("cache"));
    let t = std::time::Instant::now();
    let mut r = store.add_folder(std::path::Path::new(&folder)).expect("scan");
    let first = t.elapsed();
    let t = std::time::Instant::now();
    let again = store.scan_folder(&std::path::Path::new(&folder).canonicalize().unwrap());
    println!(
        "{} books in {:.2?} ({} failed); rescan of unchanged files: {:.2?} ({} books)",
        r.added,
        first,
        r.failed.len(),
        t.elapsed(),
        again.updated
    );
    if std::env::var_os("SCAN_DETAIL").is_some() {
        let mut slow: Vec<(std::time::Duration, String)> = store
            .books()
            .iter()
            .map(|b| {
                let t = std::time::Instant::now();
                let _ = store.add_file(&b.path, b.folder.as_deref());
                (t.elapsed(), b.path.display().to_string())
            })
            .collect();
        slow.sort();
        for (d, p) in slow.iter().rev().take(5) {
            println!("  {d:.2?} {p}");
        }
    }
    for more in std::env::args().skip(2) {
        let t = std::time::Instant::now();
        let next = store.add_folder(std::path::Path::new(&more)).expect("scan");
        println!("{} books in {:.2?} ({} failed)", next.added, t.elapsed(), next.failed.len());
        r.failed.extend(next.failed);
    }
    for (p, e) in &r.failed {
        println!("  failed: {}: {e}", p.display());
    }
    if std::env::var_os("SCAN_DECADES").is_some() {
        if std::env::var_os("SCAN_DETAIL").is_some() {
            store.books().iter().for_each(|b| println!("  read: {}", b.path.display()));
        }
        let request = Request { method: "GET", path: "/api/books/decades", query: "", body: b"" };
        println!("{}", String::from_utf8_lossy(&Core::new(store).handle(&request).body));
    }
    let _ = std::fs::remove_dir_all(&tmp);
}
