use std::fs;
use std::path::Path;
use std::time::{Duration, Instant};

use monterrey_core::{Core, Request, Response, Store};
use serde_json::{Value, json};

fn request(core: &Core, method: &str, url: &str, body: Value) -> Response {
    let (path, query) = url.split_once('?').unwrap_or((url, ""));
    core.handle(&Request { method, path, query, body: &serde_json::to_vec(&body).unwrap() })
}

fn get(core: &Core, path: &str) -> Value {
    let response = request(core, "GET", path, Value::Null);
    assert_eq!(response.status, 200, "{}", String::from_utf8_lossy(&response.body));
    serde_json::from_slice(&response.body).unwrap()
}

fn read_page(core: &Core, id: &str, index: usize, width: u32) -> Response {
    let deadline = Instant::now() + Duration::from_secs(8);
    let path = format!("/api/books/{id}/pages/{index}?w={width}");
    loop {
        let response = request(core, "GET", &path, Value::Null);
        if response.status != 409 || Instant::now() > deadline {
            return response;
        }
        std::thread::sleep(Duration::from_millis(25));
    }
}

fn fixtures() -> &'static Path {
    Path::new(concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/comics"))
}

#[test]
fn archives_and_folders_navigate_in_natural_order_and_preserve_comic_view() {
    let temp = tempfile::tempdir().unwrap();
    let reopen = || Core::new(Store::open(temp.path().join("profile"), temp.path().join("cache")));
    let core = reopen();
    let mut id = core.store.add_file(&fixtures().join("Issue 2.cb7"), None).unwrap();
    let first = id.clone();
    for kind in ["CB7", "CBT", "Image folder", "CBR"] {
        assert_eq!(get(&core, &format!("/api/books/{id}"))["format"], "cbz");
        let book = get(&core, &format!("/api/books/{id}/pages"));
        assert_eq!(book["comicSource"], kind);
        let pages = book["pages"].as_array().unwrap();
        let names: Vec<_> = pages.iter().map(|p| p["href"].as_str().unwrap().rsplit('/').next().unwrap()).collect();
        assert_eq!(names, ["1.png", "2.png", "3.png", "10.png", "11.png"]);
        let spread = read_page(&core, &id, 2, 320);
        assert_eq!(spread.status, 200, "{}", String::from_utf8_lossy(&spread.body));
        let size = imagesize::blob_size(&spread.body).unwrap();
        assert_eq!((size.width, size.height), (320, 120));
        if matches!(kind, "CBR" | "CB7") {
            let info = get(&core, &format!("/api/local/comics/{id}/geometry"));
            assert_eq!(info["sizes"][2], json!([640, 240]));
        }
        if kind != "CBR" {
            let response =
                request(&core, "POST", &format!("/api/local/comics/{id}/siblings"), json!({"direction":"next"}));
            assert_eq!(response.status, 200);
            let next: Value = serde_json::from_slice(&response.body).unwrap();
            id = next["id"].as_str().unwrap().to_owned();
        }
    }
    let path = format!("/api/local/comics/{first}/view");
    let view = json!({"layout":"spread","direction":"rtl","fit":"height","zoom":1.25});
    assert_eq!(request(&core, "PUT", &path, view.clone()).status, 204);
    assert_eq!(request(&core, "PUT", &path, json!({"layout":"all","zoom":99})).status, 400);
    // Wait for extraction to finish so a reopened profile can reuse the sidecar.
    let deadline = Instant::now() + Duration::from_secs(5);
    let geometry = format!("/api/local/comics/{id}/geometry");
    while get(&core, &geometry)["pending"] == true && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(25));
    }
    assert_eq!(get(&core, &geometry)["pending"], false);
    drop(core);
    let core = reopen();
    assert_eq!(get(&core, &path), view);
    assert_eq!(get(&core, &geometry)["sizes"][2], json!([640, 240]));
}

#[test]
fn archive_and_raster_limits_and_format_errors_are_observable() {
    let temp = tempfile::tempdir().unwrap();
    let core = Core::new(Store::open(temp.path().join("profile"), temp.path().join("cache")));
    assert!(core.store.add_file(&fixtures().join("too-many.cb7"), None).unwrap_err().contains("entry limit"));
    let tar = temp.path().join("too-large.cbt");
    let mut header = tar::Header::new_ustar();
    header.set_path("page.png").unwrap();
    header.set_size((64 << 20) + 1);
    header.set_cksum();
    fs::write(&tar, header.as_bytes()).unwrap();
    assert!(core.store.add_file(&tar, None).unwrap_err().contains("64 MiB"));

    let id = core.store.add_file(&fixtures().join("Formats.cbz"), None).unwrap();
    let bmp = read_page(&core, &id, 1, 320);
    assert_eq!((bmp.status, bmp.mime.as_str()), (200, "image/jpeg"));
    assert_eq!(imagesize::blob_size(&bmp.body).unwrap().width, 320);
    let tiff = read_page(&core, &id, 2, 320);
    assert_eq!(tiff.status, 422);
    assert!(String::from_utf8_lossy(&tiff.body).contains("TIFF images are not supported"));
    assert_eq!(read_page(&core, &id, 3, 320).status, 200);
}
