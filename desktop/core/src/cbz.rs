//! Writes any comic as a CBZ (B17.6): the pages as they are, in reading order, and the
//! comic's own ComicInfo.xml. What was written is read back before it counts as saved.

use std::collections::HashMap;
use std::fs::File;
use std::io::{BufWriter, Seek, Write};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};

use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

use crate::archive::{MAX_ENTRY, MAX_MARKUP, Zip, read_bounded};
use crate::comic::{header_size, is_comic_info};
use crate::comic_sources::{folder_file, tar_index, unpack_cb7};
use crate::model::{Book, Kind};
use crate::rar::Rar;

pub(crate) const STOPPED: &str = "Stopped.";
const INFO: &str = "ComicInfo.xml";

/// Whether the ComicInfo at `name` is of this book: an archive of several issues has one in
/// each issue's folder.
fn info_of(book: &Book, name: &str) -> bool {
    is_comic_info(name)
        && (book.part.is_empty()
            || name.replace('\\', "/").strip_prefix(&book.part).is_some_and(|rest| rest.starts_with('/')))
}

/// Gives each file that is wanted to `visit`, in whatever order the archive has them.
fn each(
    book: &Book,
    wanted: impl Fn(&str) -> bool,
    mut visit: impl FnMut(&str, Vec<u8>) -> Result<(), String>,
) -> Result<(), String> {
    let limit = |name: &str| if is_comic_info(name) { MAX_MARKUP } else { MAX_ENTRY };
    match book.kind {
        Kind::Cbz => {
            let mut zip = Zip::open(&book.path)?;
            let names: Vec<String> = zip.names().filter(|n| wanted(n)).map(|n| n.into_owned()).collect();
            for name in names {
                if let Some(data) = zip.read(&name, limit(&name))? {
                    visit(&name, data)?;
                }
            }
        }
        Kind::Cbt => {
            for (name, member) in tar_index(&book.path)?.iter().filter(|(name, _)| wanted(name)) {
                visit(name, member.read(&book.path, limit(name))?)?;
            }
        }
        Kind::ImageFolder => {
            for entry in std::fs::read_dir(&book.path).map_err(|e| e.to_string())?.flatten() {
                if let Ok(name) = entry.file_name().into_string()
                    && wanted(&name)
                {
                    visit(&name, read_bounded(folder_file(&book.path, &name)?, limit(&name))?)?;
                }
            }
        }
        Kind::Cbr => {
            let mut rar = Rar::open(&book.path, true)?;
            while let Some(entry) = rar.next()? {
                if entry.directory || !wanted(&entry.name) {
                    rar.skip()?;
                } else {
                    let data = rar.read(&entry, limit(&entry.name))?;
                    visit(&entry.name, data)?;
                }
            }
        }
        Kind::Cb7 => {
            unpack_cb7(
                &book.path,
                |name, file, _| {
                    if wanted(name) { visit(name, read_bounded(file, limit(name))?) } else { Ok(()) }
                },
            )?
        }
        Kind::Epub | Kind::Pdf => return Err("This isn’t a comic.".into()),
    }
    Ok(())
}

/// Saves the comic to `out`, and says how many of its pages were damaged already.
/// `progress` is told how many pages are written.
pub(crate) fn save(book: &Book, out: &Path, stop: &AtomicBool, progress: impl Fn(usize)) -> Result<usize, String> {
    let pages: HashMap<&str, usize> = book.pages.iter().enumerate().map(|(i, p)| (p.name.as_str(), i)).collect();
    let digits = pages.len().to_string().len().max(3);
    let mut zip = ZipWriter::new(BufWriter::new(File::create(out).map_err(|e| e.to_string())?));
    let mut written = HashMap::new();
    let mut damaged = 0;
    let mut info = false;
    each(
        book,
        |name| pages.contains_key(name) || info_of(book, name),
        |name, data| {
            if stop.load(Ordering::Relaxed) {
                return Err(STOPPED.into());
            }
            if let Some(&at) = pages.get(name) {
                let ext = name.rsplit_once('.').map_or_else(|| "jpg".into(), |(_, ext)| ext.to_lowercase());
                damaged += usize::from(!matches!(header_size(data.as_slice()), Ok(Some(_))));
                let page = format!("{:0digits$}.{ext}", at + 1);
                put(&mut zip, &page, &data, CompressionMethod::Stored)?;
                written.insert(page, data.len() as u64);
                progress(written.len());
            } else if !info {
                info = true;
                put(&mut zip, INFO, &data, CompressionMethod::Deflated)?;
            }
            Ok(())
        },
    )?;
    if written.len() != pages.len() || pages.is_empty() {
        return Err(format!("Only {} of its {} pages could be read.", written.len(), pages.len()));
    }
    zip.finish().and_then(|mut w| Ok(w.flush()?)).map_err(|e| e.to_string())?;
    check(out, &written)?;
    Ok(damaged)
}

pub(crate) fn put<W: Write + Seek>(
    zip: &mut ZipWriter<W>,
    name: &str,
    data: &[u8],
    method: CompressionMethod,
) -> Result<(), String> {
    // No date, so the same comic always makes the same file.
    let options = SimpleFileOptions::DEFAULT.compression_method(method);
    zip.start_file(name, options).map_err(|e| e.to_string())?;
    zip.write_all(data).map_err(|e| e.to_string())
}

/// Reads every page back; the ZIP reader compares each with its checksum.
fn check(out: &Path, written: &HashMap<String, u64>) -> Result<(), String> {
    let mut zip = Zip::open(out)?;
    for (name, size) in written {
        let page = zip.read(name, MAX_ENTRY).map_err(|e| format!("The new file didn’t pass its check: {e}"))?;
        if page.is_none_or(|page| page.len() as u64 != *size) {
            return Err("The new file didn’t pass its check: a page is missing.".into());
        }
    }
    Ok(())
}
