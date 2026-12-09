//! Compare lopdf's Info-only and full-document paths against the PDF.js probe.

use std::fs::{self, File};
use std::io::{self, Read};
use std::time::Instant;

use lopdf::{Document, Object, ObjectId, decode_text_string};

struct Counted(File, u64);

impl Read for Counted {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let count = self.0.read(buffer)?;
        self.1 += count as u64;
        Ok(count)
    }
}

fn inherited<'a>(doc: &'a Document, mut id: ObjectId, key: &[u8]) -> Option<&'a Object> {
    for _ in 0..64 {
        let page = doc.get_dictionary(id).ok()?;
        if let Ok(value) = page.get_deref(key, doc) {
            return Some(value);
        }
        id = page.get(b"Parent").ok()?.as_reference().ok()?;
    }
    None
}

fn box_values(value: &Object) -> Option<[f32; 4]> {
    let [left, bottom, right, top] = value.as_array().ok()?.as_slice() else { return None };
    Some([left.as_float().ok()?, bottom.as_float().ok()?, right.as_float().ok()?, top.as_float().ok()?])
}

fn geometry(doc: &Document, id: ObjectId) -> Option<(f32, f32, i64)> {
    let [left, bottom, right, top] = box_values(inherited(doc, id, b"MediaBox")?)?;
    let [crop_left, crop_bottom, crop_right, crop_top] =
        inherited(doc, id, b"CropBox").and_then(box_values).unwrap_or([left, bottom, right, top]);
    let unit =
        doc.get_dictionary(id).ok()?.get_deref(b"UserUnit", doc).ok().and_then(|n| n.as_float().ok()).unwrap_or(1.0);
    let rotation = inherited(doc, id, b"Rotate").and_then(|n| n.as_i64().ok()).unwrap_or(0).rem_euclid(360);
    let width = (right.min(crop_right) - left.max(crop_left)) * unit;
    let height = (top.min(crop_top) - bottom.max(crop_bottom)) * unit;
    Some(if rotation == 90 || rotation == 270 { (height, width, rotation) } else { (width, height, rotation) })
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = std::env::args_os().skip(1);
    let mode = args.next().ok_or("expected info or full")?;
    let path = args.next().ok_or("expected a PDF path")?;
    let mut file = Counted(File::open(path)?, 0);
    let start = Instant::now();
    if mode == "info" {
        let info = Document::load_metadata_from(&mut file)?;
        println!("pages={} title={:?}", info.page_count, info.title);
    } else if mode == "full" {
        let doc = Document::load_from(&mut file)?;
        let title = doc
            .trailer
            .get_deref(b"Info", &doc)
            .ok()
            .and_then(|info| info.as_dict().ok())
            .and_then(|info| info.get_deref(b"Title", &doc).ok())
            .and_then(|title| decode_text_string(title).ok());
        let outline = doc.get_toc().ok().map_or(0, |toc| toc.toc.len());
        let pages: Option<Vec<_>> = doc.get_pages().into_values().map(|id| geometry(&doc, id)).collect();
        let pages = pages.ok_or("page geometry unavailable")?;
        println!(
            "pages={} title={title:?} outline={outline} first={:?} second={:?}",
            pages.len(),
            pages.first(),
            pages.get(1)
        );
    } else {
        return Err("expected info or full".into());
    }
    let ms = start.elapsed().as_secs_f64() * 1000.0;
    let status = fs::read_to_string("/proc/self/status")?;
    let rss = status.lines().find(|line| line.starts_with("VmHWM:")).unwrap_or("VmHWM unavailable");
    println!("mode={} bytes={} ms={ms:.1} {rss}", mode.to_string_lossy(), file.1);
    Ok(())
}
