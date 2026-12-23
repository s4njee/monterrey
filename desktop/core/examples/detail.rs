//! Prints the local API's book details for files, one JSON object per line:
//! `cargo run -p monterrey-core --example detail -- a.epub b.cbz`
use monterrey_core::{Core, Request, Store};

fn main() {
    let tmp = std::env::temp_dir().join(format!("monterrey-detail-{}", std::process::id()));
    let core = Core::new(Store::open(tmp.join("data"), tmp.join("cache")));
    for path in std::env::args().skip(1) {
        match core.store.add_file(std::path::Path::new(&path), None) {
            Ok(id) => {
                let r =
                    core.handle(&Request { method: "GET", path: &format!("/api/books/{id}"), query: "", body: b"" });
                println!("{}", String::from_utf8_lossy(&r.body));
            }
            Err(e) => eprintln!("{path}: {e}"),
        }
    }
    let _ = std::fs::remove_dir_all(&tmp);
}
