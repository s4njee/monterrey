//! Bounded sources for additional local comic formats. Member names are labels,
//! not extraction paths; archives are never unpacked to a user directory.

use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{BufReader, Read, Seek, SeekFrom};
use std::path::{Component, Path, PathBuf};

use sevenz_rust2::{ArchiveReader, Error, Password};
use sha2::{Digest, Sha256};

use crate::archive::{ArchiveBudget, MAX_ENTRY, MAX_MARKUP, read_bounded};
use crate::comic::{ComicInfo, Scanned, header_size, is_comic_info, is_image};
use crate::images::dimensions;
use crate::model::PageInfo;
use crate::util::natural_key;

pub(crate) fn scan_cb7(path: &Path) -> Result<Scanned, String> {
    let mut archive = seven_zip(path)?;
    let mut names: Vec<_> = archive
        .archive()
        .files
        .iter()
        .filter(|entry| !entry.is_directory && is_image(&entry.name))
        .map(|entry| entry.name.clone())
        .collect();
    names.sort_by_cached_key(|name| (natural_key(name), name.clone()));
    let first = names.first().ok_or("No images in this CB7.")?;
    let metadata = archive.archive().files.iter().find(|entry| !entry.is_directory && is_comic_info(&entry.name));
    let info = if let Some(entry) = metadata {
        crate::archive::check_size(entry.size, MAX_MARKUP)?;
        let name = entry.name.clone();
        let data = archive.read_file(&name).map_err(seven_error)?;
        Some(ComicInfo::parse(&String::from_utf8_lossy(&data)))
    } else {
        None
    };
    let cover_at = info.as_ref().and_then(|info| info.front_cover).filter(|n| *n < names.len()).unwrap_or(0);
    let cover = archive.read_file(names.get(cover_at).unwrap_or(first)).map_err(seven_error)?;
    let size = dimensions(&cover).ok().flatten().unwrap_or_default();
    let pages = names
        .into_iter()
        .enumerate()
        .map(|(n, name)| {
            let (width, height) = if n == cover_at { size } else { (0, 0) };
            PageInfo { name, width, height }
        })
        .collect();
    Ok(Scanned { pages, info, cover: Some(cover) })
}

fn seven_zip(path: &Path) -> Result<ArchiveReader<BufReader<File>>, String> {
    let mut archive =
        ArchiveReader::new(BufReader::new(File::open(path).map_err(|e| e.to_string())?), Password::empty())
            .map_err(seven_error)?;
    archive.set_thread_count(1);
    let mut budget = ArchiveBudget::default();
    let mut names = HashSet::new();
    for entry in &archive.archive().files {
        budget.add(entry.size)?;
        if !entry.is_directory && !names.insert(entry.name.as_str()) {
            return Err("This CB7 contains duplicate member names.".into());
        }
    }
    if archive
        .archive()
        .blocks
        .iter()
        .try_fold(0u64, |size, block| size.checked_add(block.get_unpack_size()))
        .is_none_or(|size| size > crate::archive::MAX_EXPANDED)
    {
        return Err("The CB7 exceeds the 2 GiB expanded size limit.".into());
    }
    Ok(archive)
}

fn seven_error(error: Error) -> String {
    match error {
        Error::PasswordRequired => "Open an unencrypted copy of this CB7.".into(),
        error => format!("Could not read this CB7. {error}"),
    }
}

pub(crate) fn unpack_cb7(
    path: &Path,
    mut visit: impl FnMut(&str, &mut dyn Read, u64) -> Result<(), String>,
) -> Result<(), String> {
    let mut archive = seven_zip(path)?;
    archive
        .for_each_entries(|entry, file| {
            visit(&entry.name, file, entry.size).map_err(|message| Error::Other(message.into()))?;
            Ok(true)
        })
        .map_err(seven_error)
}

#[derive(Clone, Copy)]
pub(crate) struct TarMember {
    offset: u64,
    size: u64,
}

pub(crate) fn tar_index(path: &Path) -> Result<std::collections::HashMap<String, TarMember>, String> {
    let file = File::open(path).map_err(|e| e.to_string())?;
    let length = file.metadata().map_err(|e| e.to_string())?.len();
    let mut archive = tar::Archive::new(BufReader::new(file));
    let mut budget = ArchiveBudget::default();
    let mut members = std::collections::HashMap::new();
    let mut long_name = None;
    // Raw iteration keeps the size/count checks in front of GNU and PAX metadata.
    for entry in archive.entries_with_seek().map_err(tar_error)?.raw(true) {
        let entry = entry.map_err(tar_error)?;
        let size = entry.size();
        budget.add(size)?;
        let offset = entry.raw_file_position();
        if offset.checked_add(size).is_none_or(|end| end > length) {
            return Err("This CBT is truncated. Open a complete copy.".into());
        }
        let kind = entry.header().entry_type();
        if kind.is_gnu_longname() {
            let bytes = read_bounded(entry, 4096)?;
            long_name = Some(
                String::from_utf8_lossy(&bytes[..bytes.iter().position(|b| *b == 0).unwrap_or(bytes.len())])
                    .into_owned(),
            );
            continue;
        }
        let name = long_name.take().unwrap_or_else(|| String::from_utf8_lossy(&entry.path_bytes()).into_owned());
        if kind.is_file() && members.insert(name, TarMember { offset, size }).is_some() {
            return Err("This CBT contains duplicate member names.".into());
        }
    }
    Ok(members)
}

fn tar_error(error: std::io::Error) -> String {
    format!("Could not read this CBT. Choose an uncompressed TAR comic. {error}")
}

impl TarMember {
    pub(crate) fn open(self, path: &Path) -> Result<impl Read, String> {
        let mut file = File::open(path).map_err(tar_error)?;
        file.seek(SeekFrom::Start(self.offset)).map_err(tar_error)?;
        Ok(file.take(self.size))
    }

    pub(crate) fn read(self, path: &Path, limit: u64) -> Result<Vec<u8>, String> {
        crate::archive::check_size(self.size, limit)?;
        let bytes = read_bounded(self.open(path)?, limit)?;
        if bytes.len() as u64 != self.size {
            return Err("This CBT is truncated. Open a complete copy.".into());
        }
        Ok(bytes)
    }
}

pub(crate) fn scan_cbt(path: &Path) -> Result<Scanned, String> {
    let members = tar_index(path)?;
    let mut names: Vec<_> = members.keys().filter(|name| is_image(name)).cloned().collect();
    names.sort_by_cached_key(|name| (natural_key(name), name.clone()));
    scan_members(
        names,
        members.keys().find(|name| is_comic_info(name)).cloned(),
        |name| members[name].open(path),
        |name, limit| members[name].read(path, limit),
    )
}

fn scan_members<R: Read>(
    names: Vec<String>,
    metadata: Option<String>,
    open: impl Fn(&str) -> Result<R, String>,
    read: impl Fn(&str, u64) -> Result<Vec<u8>, String>,
) -> Result<Scanned, String> {
    if names.is_empty() {
        return Err("No images in this comic.".into());
    }
    let info = metadata
        .map(|name| read(&name, MAX_MARKUP).map(|data| ComicInfo::parse(&String::from_utf8_lossy(&data))))
        .transpose()?;
    let cover_at = info.as_ref().and_then(|info| info.front_cover).filter(|n| *n < names.len()).unwrap_or(0);
    let cover = read(&names[cover_at], MAX_ENTRY)?;
    let mut pages = Vec::with_capacity(names.len());
    for name in names {
        let (width, height) = header_size(open(&name)?).unwrap_or_default().unwrap_or_default();
        pages.push(PageInfo { name, width, height });
    }
    Ok(Scanned { pages, info, cover: Some(cover) })
}

pub(crate) fn image_folder(path: &Path) -> bool {
    if path.join("metadata.opf").is_file() {
        return false; // a book's folder in a Calibre library, whose picture is its cover
    }
    let Ok(entries) = fs::read_dir(path) else { return false };
    let mut images = false;
    for entry in entries.flatten() {
        let Ok(kind) = entry.file_type() else { continue };
        if !kind.is_file() {
            continue;
        }
        if crate::model::Kind::from_path(&entry.path()).is_some()
            && crate::convert::group(&entry.path()) != Some(crate::convert::Group::Text)
        {
            return false;
        }
        images |= entry.file_name().to_str().is_some_and(is_image);
    }
    images
}

pub(crate) fn scan_image_folder(path: &Path) -> Result<(Scanned, String, u64), String> {
    let mut names = Vec::new();
    let mut info = None;
    let mut budget = ArchiveBudget::default();
    let mut total = 0;
    for entry in fs::read_dir(path).map_err(|e| e.to_string())? {
        let entry = entry.map_err(|e| e.to_string())?;
        if !entry.file_type().map_err(|e| e.to_string())?.is_file() {
            continue;
        }
        let Some(name) = entry.file_name().into_string().ok() else { continue };
        if is_image(&name) || is_comic_info(&name) {
            let meta = entry.metadata().map_err(|e| e.to_string())?;
            budget.add(meta.len())?;
            total += meta.len();
            if is_image(&name) {
                names.push(name);
            } else {
                info = Some(name);
            }
        }
    }
    names.sort_by_cached_key(|name| (natural_key(name), name.clone()));
    let mut revision = Sha256::new();
    for name in names.iter().chain(info.iter()) {
        let meta = folder_file(path, name)?.metadata().map_err(|e| e.to_string())?;
        revision.update(name.as_bytes());
        revision.update(meta.len().to_le_bytes());
        revision.update(crate::pdf::modified(&meta).to_le_bytes());
    }
    let scanned = scan_members(
        names,
        info,
        |name| folder_file(path, name),
        |name, limit| read_bounded(folder_file(path, name)?, limit),
    )?;
    Ok((scanned, format!("{:x}", revision.finalize()), total))
}

pub(crate) fn folder_file(path: &Path, name: &str) -> Result<File, String> {
    let mut parts = Path::new(name).components();
    if !matches!(parts.next(), Some(Component::Normal(_))) || parts.next().is_some() {
        return Err("Invalid image folder entry.".into());
    }
    let candidate = path.join(name);
    if !candidate.symlink_metadata().is_ok_and(|meta| meta.is_file()) {
        return Err("This image is missing or is not a regular file.".into());
    }
    File::open(candidate).map_err(|e| e.to_string())
}

pub(crate) fn siblings(path: &Path) -> Result<(Option<PathBuf>, Option<PathBuf>), String> {
    let parent = path.parent().ok_or("This comic has no parent folder.")?;
    let mut entries = Vec::new();
    for entry in fs::read_dir(parent).map_err(|e| e.to_string())?.flatten() {
        let name = entry.file_name();
        if name.to_string_lossy().starts_with('.') {
            continue;
        }
        let Ok(ty) = entry.file_type() else { continue };
        let path = entry.path();
        if ty.is_file() && crate::model::Kind::from_path(&path).is_some_and(crate::model::Kind::is_comic)
            || ty.is_dir() && image_folder(&path)
        {
            entries.push(path);
        }
    }
    entries.sort_by_cached_key(|path| {
        (natural_key(&path.file_name().unwrap_or_default().to_string_lossy()), path.clone())
    });
    if let Some(index) = entries.iter().position(|candidate| candidate == path) {
        Ok((index.checked_sub(1).and_then(|i| entries.get(i).cloned()), entries.get(index + 1).cloned()))
    } else {
        Ok((None, None))
    }
}
