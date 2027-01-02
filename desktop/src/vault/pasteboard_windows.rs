use std::{mem::size_of_val, ptr, sync::Mutex, thread, time::Duration};
use tauri::WebviewWindow;
use windows_sys::Win32::{
    Foundation::{GlobalFree, HGLOBAL, HWND},
    System::{
        DataExchange::{
            CloseClipboard, EmptyClipboard, GetClipboardOwner, GetClipboardSequenceNumber,
            OpenClipboard, RegisterClipboardFormatW, SetClipboardData,
        },
        Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE},
        Ole::CF_UNICODETEXT,
    },
};
use zeroize::Zeroizing;

const COPY_ERROR: &str = "无法复制";
const EXCLUDE_FORMAT: &str = "ExcludeClipboardContentFromMonitorProcessing";
type ClipboardVersion = (usize, u32);
static LAST_WRITE: Mutex<Option<ClipboardVersion>> = Mutex::new(None);

struct Clipboard;

impl Clipboard {
    fn open(owner: HWND) -> Option<Self> {
        (unsafe { OpenClipboard(owner) } != 0).then(|| Self)
    }

    fn empty(&self) -> Result<(), String> {
        if unsafe { EmptyClipboard() } == 0 {
            return Err(COPY_ERROR.into());
        }
        Ok(())
    }
}

impl Drop for Clipboard {
    fn drop(&mut self) {
        unsafe { CloseClipboard() };
    }
}

struct ClipboardData(HGLOBAL);

impl ClipboardData {
    fn new(units: &[u16]) -> Result<Self, String> {
        let handle = unsafe { GlobalAlloc(GMEM_MOVEABLE, size_of_val(units)) };
        if handle.is_null() {
            return Err(COPY_ERROR.into());
        }
        let data = Self(handle);
        let destination = unsafe { GlobalLock(data.0) }.cast::<u16>();
        if destination.is_null() {
            return Err(COPY_ERROR.into());
        }
        unsafe {
            ptr::copy_nonoverlapping(units.as_ptr(), destination, units.len());
            GlobalUnlock(data.0);
        }
        Ok(data)
    }

    fn publish(mut self, _clipboard: &Clipboard, format: u32) -> Result<(), String> {
        if unsafe { SetClipboardData(format, self.0) }.is_null() {
            return Err(COPY_ERROR.into());
        }
        // Windows owns the allocation after SetClipboardData succeeds.
        self.0 = ptr::null_mut();
        Ok(())
    }
}

impl Drop for ClipboardData {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe { GlobalFree(self.0) };
        }
    }
}

fn unicode_text(value: &str) -> Result<Zeroizing<Vec<u16>>, String> {
    if value.contains('\0') {
        return Err(COPY_ERROR.into());
    }
    let mut units = Zeroizing::new(Vec::with_capacity(value.len() + 1));
    units.extend(value.encode_utf16());
    units.push(0);
    Ok(units)
}

fn write(owner: HWND, value: &str) -> Result<u32, String> {
    let name: Vec<_> = EXCLUDE_FORMAT.encode_utf16().chain([0]).collect();
    let exclude_format = unsafe { RegisterClipboardFormatW(name.as_ptr()) };
    if exclude_format == 0 {
        return Err(COPY_ERROR.into());
    }

    let exclusion = ClipboardData::new(&[0, 0])?;
    let units = unicode_text(value)?;
    let text = ClipboardData::new(&units)?;
    let clipboard = Clipboard::open(owner).ok_or(COPY_ERROR)?;
    // Prepare the exclusion before changing the clipboard. Publish text only
    // after Windows has accepted the exclusion for history and cloud sync.
    clipboard.empty()?;
    exclusion.publish(&clipboard, exclude_format)?;
    text.publish(&clipboard, CF_UNICODETEXT.into())?;
    // Capture the sequence before releasing exclusive access.
    let sequence = unsafe { GetClipboardSequenceNumber() };
    if sequence == 0 {
        clipboard.empty()?;
        return Err(COPY_ERROR.into());
    }
    Ok(sequence)
}

fn clear_if_unchanged(version: ClipboardVersion, retries: usize) {
    let (owner, sequence) = version;
    for attempt in 0..=retries {
        {
            let Ok(mut last) = LAST_WRITE.lock() else {
                return;
            };
            if *last != Some(version) {
                return;
            }
            if let Some(clipboard) = Clipboard::open(ptr::null_mut()) {
                // Check under the same clipboard lock used to clear.
                let current_owner = unsafe { GetClipboardOwner() };
                let replaced = unsafe { GetClipboardSequenceNumber() } != sequence
                    || (!current_owner.is_null() && current_owner as usize != owner);
                if replaced || clipboard.empty().is_ok() {
                    *last = None;
                    return;
                }
            }
        }
        if attempt < retries {
            thread::sleep(Duration::from_millis(50));
        }
    }
}

pub(super) fn copy(window: &WebviewWindow, value: &str) -> Result<(), String> {
    let owner = window.hwnd().map_err(|_| COPY_ERROR)?.0;
    let version = {
        let mut last = LAST_WRITE.lock().map_err(|_| COPY_ERROR)?;
        let sequence = write(owner, value)?;
        let version = (owner as usize, sequence);
        *last = Some(version);
        version
    };
    thread::spawn(move || {
        thread::sleep(Duration::from_secs(30));
        clear_if_unchanged(version, 200);
    });
    Ok(())
}

pub(crate) fn clear_before_exit() {
    let last = LAST_WRITE.lock().ok().and_then(|last| *last);
    if let Some(version) = last {
        clear_if_unchanged(version, 40);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_unicode_with_a_single_terminator() {
        let encoded = unicode_text("fixture 测 🧪").unwrap();
        assert_eq!(
            &encoded[..],
            &[102, 105, 120, 116, 117, 114, 101, 32, 0x6d4b, 32, 0xd83e, 0xddea, 0]
        );
        assert!(unicode_text("fixture\0suffix").is_err());
    }
}
