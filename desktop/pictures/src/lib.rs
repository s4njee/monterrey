//! Downscaling for covers and comic pages. The webview should only ever get
//! images about the size it shows them (ADR 0005: full-size comic pages cost
//! hundreds of MB in a webview).

use std::io::Cursor;

use image::codecs::jpeg::JpegEncoder;
use image::imageops::FilterType;
use image::{ImageReader, Limits};

/// Cover widths, as on the server.
pub const COVER_SIZES: [(&str, u32); 2] = [("sm", 260), ("md", 480)];

/// Requested page widths are rounded up to this step so the cache stays small.
pub const PAGE_WIDTH_STEP: u32 = 160;

const MAX_SIDE: u32 = 16_384;
const MAX_PIXELS: usize = 24_000_000;
const MAX_DECODE_ALLOC: u64 = 128 << 20;
const MAX_RESAMPLE_SCRATCH: u64 = 32 << 20;

pub fn dimensions(data: &[u8]) -> Result<Option<(u32, u32)>, String> {
    dimensions_with_limit(data, MAX_PIXELS)
}

fn dimensions_with_limit(data: &[u8], max_pixels: usize) -> Result<Option<(u32, u32)>, String> {
    let Ok(size) = imagesize::blob_size(data) else { return Ok(None) };
    if size.width == 0
        || size.height == 0
        || size.width > MAX_SIDE as usize
        || size.height > MAX_SIDE as usize
        || size.width.saturating_mul(size.height) > max_pixels
    {
        return Err(format!("An image exceeds the {MAX_SIDE}-pixel side or {max_pixels}-pixel area limit."));
    }
    Ok(Some((size.width as u32, size.height as u32)))
}

pub fn require_dimensions(data: &[u8]) -> Result<(u32, u32), String> {
    dimensions(data)?.ok_or_else(|| "This image has an unreadable header.".into())
}

/// Decodes `data`, scales it down to `width` (never up) and encodes a JPEG.
/// Returns `None` for formats handled only by the webview, such as AVIF.
pub fn resize_jpeg(data: &[u8], width: u32) -> Result<Option<Vec<u8>>, String> {
    if width == 0 {
        return Ok(None);
    }
    require_dimensions(data)?;
    let mut reader = ImageReader::new(Cursor::new(data)).with_guessed_format().map_err(|e| e.to_string())?;
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_SIDE);
    limits.max_image_height = Some(MAX_SIDE);
    limits.max_alloc = Some(MAX_DECODE_ALLOC);
    reader.limits(limits);
    let img = match reader.decode() {
        Ok(image) => image,
        Err(image::ImageError::Unsupported(_)) => return Ok(None),
        Err(error) => return Err(format!("Could not decode this comic image. {error}")),
    };
    let img = if img.width() > width {
        let height = ((img.height() as f64) * width as f64 / img.width() as f64).round().max(1.0) as u32;
        // The Catmull-Rom intermediate uses four floats per pixel at the original width.
        if u64::from(img.width()) * u64::from(height) * 16 > MAX_RESAMPLE_SCRATCH {
            img.thumbnail_exact(width, height)
        } else {
            img.resize_exact(width, height, FilterType::CatmullRom)
        }
    } else {
        img
    };
    let mut out = Vec::new();
    JpegEncoder::new_with_quality(&mut out, 85).encode_image(&img.into_rgb8()).map_err(|e| e.to_string())?;
    Ok(Some(out))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_a_real_image_above_the_configured_pixel_limit() {
        let archive = include_bytes!("../../core/tests/fixtures/low-limit.cbz");
        let mut zip = zip::ZipArchive::new(Cursor::new(archive)).unwrap();
        let mut image = Vec::new();
        std::io::Read::read_to_end(&mut zip.by_name("1.png").unwrap(), &mut image).unwrap();
        assert!(dimensions_with_limit(&image, 4096).is_err());
        assert_eq!(dimensions_with_limit(&image, 4225).unwrap(), Some((65, 65)));
    }
}
