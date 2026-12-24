//! Shared publication limits. A ZIP is indexed incrementally so the entry
//! count is checked before retaining its central directory in memory.

use std::fs::File;
use std::io::{BufReader, Read, Seek, SeekFrom};
use std::path::Path;

use zip::unstable::read::ZipIterable;
use zip::{CompressionMethod, ZipArchive, result::ZipError};

pub(crate) const MAX_ENTRIES: usize = 8192;
pub(crate) const MAX_ENTRY: u64 = 64 << 20;
pub(crate) const MAX_MARKUP: u64 = 8 << 20;
pub(crate) const MAX_EXPANDED: u64 = 2 << 30;
const MAX_METADATA: u64 = 16 << 20;

pub(crate) fn check_size(size: u64, limit: u64) -> Result<(), String> {
    if size <= limit {
        return Ok(());
    }
    let cap = if limit >= 1 << 20 && limit.is_multiple_of(1 << 20) {
        format!("{} MiB", limit >> 20)
    } else {
        format!("{limit} bytes")
    };
    Err(format!("An archive entry exceeds its size limit of {cap}."))
}

pub(crate) fn read_bounded(mut reader: impl Read, limit: u64) -> Result<Vec<u8>, String> {
    let mut data = Vec::new();
    let mut part = [0; 16 << 10];
    loop {
        let n = match reader.read(&mut part) {
            Ok(n) => n,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e.to_string()),
        };
        if n == 0 {
            return Ok(data);
        }
        extend_bounded(&mut data, &part[..n], limit)?;
    }
}

pub(crate) fn extend_bounded(data: &mut Vec<u8>, part: &[u8], limit: u64) -> Result<(), String> {
    let len = data.len().saturating_add(part.len());
    check_size(len as u64, limit)?;
    if len > data.capacity() {
        let capacity = len.max(data.capacity().saturating_mul(2)).min(limit as usize);
        data.try_reserve_exact(capacity - data.len()).map_err(|_| "Not enough memory to read this entry.")?;
    }
    data.extend_from_slice(part);
    Ok(())
}

#[derive(Default)]
pub(crate) struct ArchiveBudget {
    entries: usize,
    expanded: u64,
}

impl ArchiveBudget {
    pub(crate) fn add(&mut self, bytes: u64) -> Result<(), String> {
        self.add_with_entry_limit(bytes, MAX_ENTRIES)
    }

    pub(crate) fn add_with_entry_limit(&mut self, bytes: u64, max_entries: usize) -> Result<(), String> {
        self.entries += 1;
        if self.entries > max_entries {
            return Err(format!("The archive has more than {max_entries} entries."));
        }
        check_size(bytes, MAX_ENTRY)?;
        self.expanded = self.expanded.saturating_add(bytes);
        if self.expanded > MAX_EXPANDED {
            return Err("The archive exceeds the 2 GiB expanded size limit.".into());
        }
        Ok(())
    }
}

pub(crate) struct Zip(ZipArchive<BufReader<File>>);

impl Zip {
    pub(crate) fn open(path: &Path) -> Result<Self, String> {
        Self::open_with_entry_limit(path, MAX_ENTRIES)
    }

    pub(crate) fn open_with_entry_limit(path: &Path, max_entries: usize) -> Result<Self, String> {
        let mut file = BufReader::new(File::open(path).map_err(|e| e.to_string())?);
        check_zip64_footer(&mut file)?;
        let mut archive = ZipIterable::try_new(&mut file, Default::default()).map_err(|e| e.to_string())?;
        if archive.len() > max_entries {
            return Err(format!("The archive has more than {max_entries} entries."));
        }
        let files = archive.files().map_err(|e| e.to_string())?;
        let start = files.reader_mut().stream_position().map_err(|e| e.to_string())?;
        let mut budget = ArchiveBudget::default();
        while let Some(entry) = files.next() {
            let entry = entry.map_err(|e| e.to_string())?;
            let pos = files.reader_mut().stream_position().map_err(|e| e.to_string())?;
            if pos.saturating_sub(start) > MAX_METADATA {
                return Err("The archive directory exceeds the 16 MiB size limit.".into());
            }
            // What isn't compressed, such as sound and film, takes no more room than the archive
            // itself; it's still read a bounded part at a time.
            let packed = entry.compression() != CompressionMethod::Stored || entry.size() != entry.compressed_size();
            budget.add_with_entry_limit(if packed { entry.size() } else { 0 }, max_entries)?;
            entry.name().map_err(|e| e.to_string())?;
        }
        Ok(Self(ZipArchive::new(file).map_err(|e| e.to_string())?))
    }

    pub(crate) fn names(&self) -> impl Iterator<Item = std::borrow::Cow<'_, str>> {
        self.0.file_names().filter_map(Result::ok)
    }

    pub(crate) fn compressed_size(&mut self, name: &str) -> u64 {
        self.0.by_name(name).map_or(0, |entry| entry.compressed_size())
    }

    pub(crate) fn size(&mut self, name: &str) -> u64 {
        self.0.by_name(name).map_or(0, |entry| entry.size())
    }

    pub(crate) fn entry(&mut self, name: &str) -> Result<Option<zip::read::ZipFile<'_, BufReader<File>>>, String> {
        match self.0.by_name(name) {
            Ok(entry) => Ok(Some(entry)),
            Err(ZipError::FileNotFound) => Ok(None),
            Err(e) => Err(e.to_string()),
        }
    }

    pub(crate) fn read(&mut self, name: &str, limit: u64) -> Result<Option<Vec<u8>>, String> {
        let Some(entry) = self.entry(name)? else { return Ok(None) };
        check_size(entry.size(), limit)?;
        read_bounded(entry, limit).map(Some)
    }
}

/// Part of an entry, and the size of all of it. Sound and film are usually stored as they are, and
/// a player asks for them piece by piece: those are read from where the piece begins.
pub(crate) fn read_part(path: &Path, name: &str, part: Part) -> Result<Option<(u64, u64, Vec<u8>)>, String> {
    let mut zip = Zip::open(path)?;
    let Some(entry) = zip.entry(name)? else { return Ok(None) };
    let size = entry.size();
    let Some((start, end)) = part.of(size) else { return Ok(Some((0, size, Vec::new()))) };
    let place =
        (entry.compression() == CompressionMethod::Stored && !entry.encrypted()).then(|| entry.data_start()).flatten();
    let data = match place {
        Some(at) => {
            drop(entry);
            let mut file = File::open(path).map_err(|e| e.to_string())?;
            file.seek(SeekFrom::Start(at + start)).map_err(|e| e.to_string())?;
            read_bounded(file.take(end - start), MAX_PART)?
        }
        None => {
            check_size(size, MAX_ENTRY)?;
            let data = read_bounded(entry, MAX_ENTRY)?;
            data.get(start as usize..end as usize).ok_or("The archive entry is damaged.")?.to_vec()
        }
    };
    Ok(Some((start, size, data)))
}

/// The most that's read of an entry for one request.
const MAX_PART: u64 = 2 << 20;

/// What a Range header asks for: from one byte to another or on to the end, or the last few.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum Part {
    From(u64, Option<u64>),
    Last(u64),
}

impl Part {
    pub(crate) fn parse(range: &str) -> Option<Self> {
        let (start, end) = range.strip_prefix("bytes=")?.split_once('-')?;
        if start.is_empty() {
            return end.parse().ok().map(Self::Last);
        }
        Some(Self::From(start.parse().ok()?, if end.is_empty() { None } else { Some(end.parse().ok()?) }))
    }

    /// The piece that's answered with, up to but not including its end: the whole of it or its
    /// first [`MAX_PART`] bytes. None when there's nothing there.
    fn of(self, size: u64) -> Option<(u64, u64)> {
        let (start, end) = match self {
            Self::From(start, end) => (start, end.map_or(size, |end| end.saturating_add(1)).min(size)),
            Self::Last(count) => (size.saturating_sub(count), size),
        };
        (start < end).then(|| (start, end.min(start.saturating_add(MAX_PART))))
    }
}

/// The ZIP parser loads ZIP64's optional end-record extension before it can
/// inspect the entry count. Check that record's extent first.
fn check_zip64_footer(file: &mut (impl Read + Seek)) -> Result<(), String> {
    const END: &[u8; 4] = b"PK\x05\x06";
    const LOCATOR: &[u8; 4] = b"PK\x06\x07";
    const END64: &[u8; 4] = b"PK\x06\x06";
    const TAIL_SIZE: u64 = u16::MAX as u64 + 22 + 20;
    let invalid = "This ZIP has an invalid ZIP64 directory locator.";
    let length = file.seek(SeekFrom::End(0)).map_err(|e| e.to_string())?;
    let start = length.saturating_sub(TAIL_SIZE);
    file.seek(SeekFrom::Start(start)).map_err(|e| e.to_string())?;
    let tail = read_bounded(file.take(length - start), TAIL_SIZE)?;
    for (locator_pos, data) in tail.windows(42).enumerate() {
        if &data[..4] != LOCATOR || &data[20..24] != END {
            continue;
        }
        let record_pos = u64::from_le_bytes(data[8..16].try_into().map_err(|_| invalid)?);
        file.seek(SeekFrom::Start(record_pos)).map_err(|_| invalid)?;
        let mut prefix = [0; 12];
        file.read_exact(&mut prefix).map_err(|_| invalid)?;
        if &prefix[..4] != END64 {
            return Err(invalid.into());
        }
        let size = u64::from_le_bytes(prefix[4..].try_into().map_err(|_| invalid)?);
        if size > MAX_METADATA {
            return Err("The ZIP64 end record exceeds the 16 MiB size limit.".into());
        }
        if record_pos.checked_add(12).and_then(|end| end.checked_add(size)) != Some(start + locator_pos as u64) {
            return Err(invalid.into());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn checks_entry_count_and_actual_bytes_at_the_boundary() {
        let file = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/low-limit.cbz");
        let Err(error) = Zip::open_with_entry_limit(&file, 8) else { panic!("accepted too many entries") };
        assert!(error.contains("more than 8 entries"));
        assert_eq!(Zip::open_with_entry_limit(&file, 9).unwrap().names().count(), 9);
        assert!(read_bounded(&b"12345"[..], 4).is_err());
        assert_eq!(read_bounded(&b"1234"[..], 4).unwrap(), b"1234");
    }

    #[test]
    fn parts_of_stored_and_compressed_entries() {
        use std::io::Write;

        let sound: Vec<u8> = (0..3_000_000u32).map(|i| ((i * 31) >> 3) as u8).collect();
        let folder = std::env::temp_dir().join(format!("cafe-parts-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let file = folder.join("sound.zip");
        let mut zip = zip::ZipWriter::new(File::create(&file).unwrap());
        for (name, how) in [("stored", CompressionMethod::Stored), ("packed", CompressionMethod::Deflated)] {
            zip.start_file(name, zip::write::SimpleFileOptions::default().compression_method(how)).unwrap();
            zip.write_all(&sound).unwrap();
        }
        zip.finish().unwrap();
        let part = |name, range| read_part(&file, name, Part::parse(range).unwrap()).unwrap();
        for name in ["stored", "packed"] {
            assert_eq!(part(name, "bytes=5-9"), Some((5, 3_000_000, sound[5..10].to_vec())));
            assert_eq!(part(name, "bytes=-4"), Some((2_999_996, 3_000_000, sound[2_999_996..].to_vec())));
            assert_eq!(part(name, "bytes=2999990-4000000").unwrap().2, sound[2_999_990..]);
            // A player asks again for what comes after the first of it.
            assert_eq!(part(name, "bytes=0-").unwrap().2, sound[..MAX_PART as usize]);
            assert_eq!(part(name, "bytes=3000000-"), Some((0, 3_000_000, Vec::new())));
        }
        assert_eq!(part("none", "bytes=0-"), None);
        assert!(["bytes=", "bytes=a-b", "items=0-5", "bytes=-"].iter().all(|range| Part::parse(range).is_none()));
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn rejects_declared_entry_and_total_sizes_before_reading() {
        let mut archive = ArchiveBudget::default();
        assert!(archive.add(MAX_ENTRY + 1).unwrap_err().contains("64 MiB"));
        for _ in 0..MAX_EXPANDED / MAX_ENTRY {
            archive.add(MAX_ENTRY).unwrap();
        }
        assert!(archive.add(1).unwrap_err().contains("2 GiB"));
    }

    #[test]
    fn accepts_a_standard_zip64_footer_with_a_small_extension() {
        use std::io::{Cursor, Write};

        let mut zip = zip::ZipWriter::new(Cursor::new(Vec::new()));
        zip.start_file("note.txt", zip::write::SimpleFileOptions::default()).unwrap();
        zip.write_all(b"ZIP64 fixture note").unwrap();
        zip.set_raw_zip64_extensible_data_sector(Box::from(&b"fixture extension"[..]));
        let mut file = zip.finish().unwrap();
        assert!(file.get_ref().windows(4).any(|part| part == b"PK\x06\x07"));
        check_zip64_footer(&mut file).unwrap();
        assert_eq!(ZipArchive::new(file).unwrap().len(), 1);
    }
}
