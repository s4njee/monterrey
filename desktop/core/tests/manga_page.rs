//! The Manga page through the local API: the built-in list, the reader's country
//! and followed series, which survive a restart.

use monterrey_core::{Core, Request, Store};
use serde_json::{Value, json};

fn call(core: &Core, method: &str, path: &str, body: Value) -> (u16, Value) {
    let body = if body.is_null() { Vec::new() } else { serde_json::to_vec(&body).unwrap() };
    let r = core.handle(&Request { method, path, query: "", body: &body });
    (r.status, serde_json::from_slice(&r.body).unwrap_or(Value::Null))
}

fn titles(page: &Value) -> Vec<&str> {
    page["series"].as_array().unwrap().iter().map(|s| s["title"].as_str().unwrap()).collect()
}

fn service<'a>(page: &'a Value, name: &str) -> &'a Value {
    page["services"].as_array().unwrap().iter().find(|s| s["name"] == name).unwrap()
}

#[test]
fn country_and_follows_shape_the_page_and_are_kept() {
    let tmp = tempfile::tempdir().unwrap();
    let open = || Core::new(Store::open(tmp.path().join("data"), tmp.path().join("cache")));
    let core = open();

    let (status, page) = call(&core, "GET", "/api/local/manga", Value::Null);
    assert_eq!(status, 200);
    assert_eq!(page["country"], "");
    assert!(titles(&page).len() >= 40);
    assert!(titles(&page).contains(&"One Piece"));
    assert_eq!(service(&page, "VIZ Shonen Jump")["available"], true, "nothing hidden until a country is chosen");
    assert!(page["countries"].as_array().unwrap().contains(&json!("GB")));

    // VIZ's free chapters aren't offered in France: its shelf goes, but series also on
    // MANGA Plus stay, without VIZ among their services.
    let (status, page) = call(&core, "POST", "/api/local/manga/country", json!({ "country": "FR" }));
    assert_eq!(status, 200);
    assert_eq!(service(&page, "VIZ Shonen Jump")["available"], false);
    let one_piece = page["series"].as_array().unwrap().iter().find(|s| s["title"] == "One Piece").unwrap();
    assert_eq!(one_piece["services"], json!(["MANGA Plus"]));
    let id = one_piece["id"].as_u64().unwrap();

    assert_eq!(call(&core, "POST", "/api/local/manga/country", json!({ "country": "france" })).0, 400);
    assert_eq!(call(&core, "POST", "/api/local/manga/follow", json!({ "id": 1 })).0, 404);

    let (status, page) = call(&core, "POST", "/api/local/manga/follow", json!({ "id": id, "follow": true }));
    assert_eq!(status, 200);
    assert_eq!(page["follows"], json!([id]));
    drop(core);

    let core = open();
    let (_, page) = call(&core, "GET", "/api/local/manga", Value::Null);
    assert_eq!(page["country"], "FR");
    assert_eq!(page["follows"], json!([id]));
    let (_, page) = call(&core, "POST", "/api/local/manga/follow", json!({ "id": id, "follow": false }));
    assert_eq!(page["follows"], json!([]));

    // Covers come only from the list's AniList addresses, so unknown ids never fetch.
    assert_eq!(call(&core, "GET", "/api/local/manga/cover/1", Value::Null).0, 404);
    assert_eq!(call(&core, "GET", "/api/local/manga/cover/abc", Value::Null).0, 404);
}

#[test]
fn links_open_only_listed_series_on_their_services() {
    let one_piece = 30013;
    assert_eq!(
        monterrey_core::manga::link(one_piece, "VIZ Shonen Jump").unwrap(),
        "https://www.viz.com/search?search=One%20Piece"
    );
    assert_eq!(
        monterrey_core::manga::link(one_piece, "MANGA Plus").unwrap(),
        "https://mangaplus.shueisha.co.jp/updates"
    );
    assert!(monterrey_core::manga::link(one_piece, "WEBTOON").is_none());
    assert!(monterrey_core::manga::link(1, "MANGA Plus").is_none());
}
