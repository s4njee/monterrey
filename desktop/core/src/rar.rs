//! A bounded reader for the UnRAR DLL's in-memory output mode.

use std::path::Path;
use std::ptr::{self, NonNull};
use std::sync::atomic::{AtomicBool, Ordering};

use unrar_sys as sys;
use widestring::{WideCStr, WideCString};

use crate::archive::{ArchiveBudget, MAX_ENTRY, check_size, extend_bounded};

const MAX_DICTIONARY_KIB: u32 = 64 * 1024;

pub(crate) struct Rar(NonNull<sys::Handle>, ArchiveBudget);

pub(crate) struct Entry {
    pub(crate) name: String,
    pub(crate) directory: bool,
    size: u64,
}

impl Rar {
    pub(crate) fn open(path: &Path, unpack: bool) -> Result<Self, String> {
        let name = WideCString::from_os_str(path).map_err(|_| "Invalid RAR filename.")?;
        let mut data = sys::OpenArchiveDataEx {
            archive_name: ptr::null(),
            archive_name_w: name.as_ptr().cast(),
            open_mode: if unpack { sys::RAR_OM_EXTRACT } else { sys::RAR_OM_LIST },
            open_result: 0,
            comment_buffer: ptr::null_mut(),
            comment_buffer_size: 0,
            comment_size: 0,
            comment_state: 0,
            flags: 0,
            callback: Some(output),
            user_data: 0,
            op_flags: 0,
            comment_buffer_w: ptr::null_mut(),
            reserved: [0; 25],
        };
        // The DLL reads the terminated path and writes the result into `data` during this call.
        let raw = unsafe { sys::RAROpenArchiveEx(ptr::addr_of_mut!(data)) };
        let handle = NonNull::new(raw.cast_mut()).map(|p| Self(p, ArchiveBudget::default()));
        check("open", data.open_result as i32)?;
        let handle = handle.ok_or("Could not open this RAR archive.")?;
        if data.flags & sys::ROADF_VOLUME != 0 {
            return Err("Choose a single-volume CBR archive.".into());
        }
        Ok(handle)
    }

    pub(crate) fn next(&mut self) -> Result<Option<Entry>, String> {
        let mut data = sys::HeaderDataEx::default();
        // `data` is writable for the duration of this call and the handle is owned by `self`.
        let result = unsafe { sys::RARReadHeaderEx(self.0.as_ptr(), ptr::addr_of_mut!(data)) };
        if result == sys::ERAR_END_ARCHIVE {
            return Ok(None);
        }
        check("list", result)?;
        let size = (u64::from(data.unp_size_high) << 32) | u64::from(data.unp_size);
        self.1.add(size)?;
        if data.dict_size > MAX_DICTIONARY_KIB {
            return Err("This CBR requires a decompression dictionary larger than 64 MiB.".into());
        }
        if data.flags & sys::RHDF_ENCRYPTED != 0 {
            return Err("Open an unencrypted copy of this CBR.".into());
        }
        let name = WideCStr::from_slice_truncate(&data.filename_w.map(|word| word as _))
            .map_err(|_| "Invalid filename in this CBR.")?
            .to_string_lossy();
        let directory = data.flags & sys::RHDF_DIRECTORY != 0;
        Ok(Some(Entry { name, directory, size }))
    }

    pub(crate) fn skip(&mut self) -> Result<(), String> {
        self.skip_until(None)
    }

    pub(crate) fn read(&mut self, entry: &Entry, limit: u64) -> Result<Vec<u8>, String> {
        self.read_until(entry, limit, None)
    }

    pub(crate) fn skip_until(&mut self, cancelled: Option<&AtomicBool>) -> Result<(), String> {
        self.process(sys::RAR_SKIP, MAX_ENTRY, false, cancelled).map(|_| ())
    }

    pub(crate) fn read_until(
        &mut self,
        entry: &Entry,
        limit: u64,
        cancelled: Option<&AtomicBool>,
    ) -> Result<Vec<u8>, String> {
        check_size(entry.size, limit)?;
        self.process(sys::RAR_TEST, limit.min(entry.size), true, cancelled)
    }

    fn process(
        &mut self,
        operation: i32,
        limit: u64,
        collect: bool,
        cancelled: Option<&AtomicBool>,
    ) -> Result<Vec<u8>, String> {
        if cancelled.is_some_and(|flag| flag.load(Ordering::Relaxed)) {
            return Err("Extraction cancelled.".into());
        }
        let mut sink = Output { limit, count: 0, collect, data: Vec::new(), error: None, cancelled };
        // UnRAR invokes the callback synchronously during processing. The pointer is cleared
        // before `sink` goes out of scope, and no archive filename is passed as a write target.
        let result = unsafe {
            sys::RARSetCallback(self.0.as_ptr(), Some(output), ptr::addr_of_mut!(sink) as sys::LPARAM);
            let result = sys::RARProcessFileW(self.0.as_ptr(), operation, ptr::null(), ptr::null());
            sys::RARSetCallback(self.0.as_ptr(), Some(output), 0);
            result
        };
        if let Some(error) = sink.error {
            return Err(error);
        }
        check("read", result)?;
        Ok(sink.data)
    }
}

impl Drop for Rar {
    fn drop(&mut self) {
        // The handle is closed exactly once, by its owner.
        unsafe { sys::RARCloseArchive(self.0.as_ptr()) };
    }
}

struct Output<'a> {
    limit: u64,
    count: u64,
    collect: bool,
    data: Vec<u8>,
    error: Option<String>,
    cancelled: Option<&'a AtomicBool>,
}

extern "C" fn output(msg: sys::UINT, state: sys::LPARAM, buffer: sys::LPARAM, len: sys::LPARAM) -> i32 {
    if msg == sys::UCM_CHANGEVOLUME
        || msg == sys::UCM_CHANGEVOLUMEW
        || msg == sys::UCM_NEEDPASSWORD
        || msg == sys::UCM_NEEDPASSWORDW
    {
        return -1;
    }
    if msg != sys::UCM_PROCESSDATA || state == 0 || len == 0 {
        return 0;
    }
    if len < 0 || buffer == 0 {
        return -1;
    }
    // These are the live buffer and user-data pointer supplied for this synchronous callback.
    let state = unsafe { &mut *(state as *mut Output) };
    if state.cancelled.is_some_and(|flag| flag.load(Ordering::Relaxed)) {
        state.error = Some("Extraction cancelled.".into());
        return -1;
    }
    state.count = state.count.saturating_add(len as u64);
    let result = check_size(state.count, state.limit).and_then(|()| {
        if state.collect {
            let bytes = unsafe { std::slice::from_raw_parts(buffer as *const u8, len as usize) };
            extend_bounded(&mut state.data, bytes, state.limit)?;
        }
        Ok(())
    });
    match result {
        Ok(()) => 0,
        Err(error) => {
            state.error = Some(error);
            -1
        }
    }
}

fn check(operation: &str, code: i32) -> Result<(), String> {
    match code {
        sys::ERAR_SUCCESS => Ok(()),
        sys::ERAR_MISSING_PASSWORD | sys::ERAR_BAD_PASSWORD => Err("Open an unencrypted copy of this CBR.".into()),
        sys::ERAR_BAD_DATA | sys::ERAR_BAD_ARCHIVE | sys::ERAR_UNKNOWN_FORMAT => {
            Err("This CBR is damaged or incomplete. Open an intact copy if retrying does not help.".into())
        }
        sys::ERAR_EOPEN | sys::ERAR_EREAD => {
            Err("Could not read the CBR. Check that its drive is connected and the file is complete.".into())
        }
        _ => Err(format!("Could not {operation} the RAR archive (UnRAR error {code}).")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_active_decoder_stops_collecting_after_cancellation() {
        let cancelled = AtomicBool::new(false);
        let mut sink =
            Output { limit: 1024, count: 0, collect: true, data: Vec::new(), error: None, cancelled: Some(&cancelled) };
        let bytes = b"test output";
        let state = ptr::addr_of_mut!(sink) as sys::LPARAM;
        let data = bytes.as_ptr() as sys::LPARAM;
        assert_eq!(output(sys::UCM_PROCESSDATA, state, data, bytes.len() as sys::LPARAM), 0);
        cancelled.store(true, Ordering::Relaxed);
        assert_eq!(output(sys::UCM_PROCESSDATA, state, data, bytes.len() as sys::LPARAM), -1);
        assert_eq!(sink.data, bytes);
        assert_eq!(sink.error.as_deref(), Some("Extraction cancelled."));
    }
}
