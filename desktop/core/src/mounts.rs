//! Identify the mount that contains a source directory, including empty
//! mount-point directories that are still present after a drive disconnects.

use std::io;
use std::path::{Path, PathBuf};

pub(crate) struct Mounts {
    #[cfg(target_os = "linux")]
    paths: Vec<PathBuf>,
}

impl Mounts {
    pub(crate) fn read() -> Self {
        Self {
            #[cfg(target_os = "linux")]
            paths: std::fs::read("/proc/self/mountinfo").map_or_else(|_| Vec::new(), |data| mount_points(&data)),
        }
    }

    pub(crate) fn root(&self, path: &Path) -> io::Result<PathBuf> {
        #[cfg(target_os = "linux")]
        if let Some(root) = self.paths.iter().filter(|root| path.starts_with(root)).max_by_key(|p| p.as_os_str().len())
        {
            return Ok(root.clone());
        }
        volume_root(path)
    }
}

#[cfg(target_os = "linux")]
fn mount_points(data: &[u8]) -> Vec<PathBuf> {
    use std::ffi::OsString;
    use std::os::unix::ffi::OsStringExt;

    data.split(|&byte| byte == b'\n')
        .filter_map(|line| {
            let field = line.split(|&byte| byte == b' ').nth(4)?;
            let mut path = Vec::with_capacity(field.len());
            let mut pos = 0;
            while pos < field.len() {
                match field.get(pos..pos + 4) {
                    Some(b"\\040") => path.push(b' '),
                    Some(b"\\011") => path.push(b'\t'),
                    Some(b"\\012") => path.push(b'\n'),
                    Some(b"\\134") => path.push(b'\\'),
                    _ => {
                        path.push(field[pos]);
                        pos += 1;
                        continue;
                    }
                }
                pos += 4;
            }
            Some(PathBuf::from(OsString::from_vec(path)))
        })
        .collect()
}

#[cfg(unix)]
fn volume_root(path: &Path) -> io::Result<PathBuf> {
    use std::os::unix::fs::MetadataExt;

    let dev = std::fs::metadata(path)?.dev();
    let mut root = path;
    for ancestor in path.ancestors().skip(1) {
        if std::fs::metadata(ancestor).map_or(true, |meta| meta.dev() != dev) {
            break;
        }
        root = ancestor;
    }
    Ok(root.to_path_buf())
}

#[cfg(windows)]
fn volume_root(path: &Path) -> io::Result<PathBuf> {
    use std::ffi::OsString;
    use std::os::windows::ffi::{OsStrExt, OsStringExt};
    use windows_sys::Win32::Storage::FileSystem::GetVolumePathNameW;

    let wide: Vec<_> = path.as_os_str().encode_wide().chain([0]).collect();
    let mut root = vec![0; wide.len().max(261)];
    // SAFETY: wide is nul terminated. root is writable for the supplied length.
    let ok = unsafe { GetVolumePathNameW(wide.as_ptr(), root.as_mut_ptr(), root.len() as u32) };
    if ok == 0 {
        let error = io::Error::last_os_error();
        // SMB shares need not report Win32 volume roots. Their UNC share root
        // is still the meaningful boundary, and the directory probe has a
        // separate check for disconnected shares.
        use std::path::{Component, Prefix};
        if matches!(path.components().next(), Some(Component::Prefix(p))
            if matches!(p.kind(), Prefix::UNC(..) | Prefix::VerbatimUNC(..)))
        {
            return path.ancestors().filter(|p| p.has_root()).last().map(Path::to_path_buf).ok_or(error);
        }
        return Err(error);
    }
    let end = root.iter().position(|&unit| unit == 0).unwrap_or(root.len());
    Ok(PathBuf::from(OsString::from_wide(&root[..end])))
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;

    #[test]
    fn chooses_the_nearest_mount_including_bind_mounts_and_escaped_names() {
        let table =
            b"1 0 0:12 / / rw - overlay overlay rw\n2 1 0:12 /shelf /media/My\\040Drive rw - ext4 /dev/sdb rw\n";
        let mounts = Mounts { paths: mount_points(table) };
        assert_eq!(mounts.root(Path::new("/media/My Drive/Books")).unwrap(), Path::new("/media/My Drive"));
        assert_eq!(mounts.root(Path::new("/media/My Drive2")).unwrap(), Path::new("/"));
    }
}
