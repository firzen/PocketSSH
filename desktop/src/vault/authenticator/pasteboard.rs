use objc2_app_kit::{NSPasteboard, NSPasteboardTypeString};
use objc2_foundation::NSString;
use std::time::Duration;
use tauri::AppHandle;

fn write(board: &NSPasteboard, code: &str) -> Result<isize, String> {
    let change = board.clearContents();
    if !board.setString_forType(&NSString::from_str(code), unsafe { NSPasteboardTypeString }) {
        return Err("无法复制验证码".into());
    }
    Ok(change)
}

fn clear_if_unchanged(board: &NSPasteboard, change: isize) {
    if board.changeCount() == change {
        board.clearContents();
    }
}

pub(super) fn copy(app: &AppHandle, code: &str) -> Result<(), String> {
    let change = write(&NSPasteboard::generalPasteboard(), code)?;
    let app = app.clone();
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_secs(30));
        let _ = app.run_on_main_thread(move || {
            clear_if_unchanged(&NSPasteboard::generalPasteboard(), change);
        });
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clears_only_its_unchanged_write() {
        let board = NSPasteboard::pasteboardWithUniqueName();
        let initial = write(&board, "fixture").unwrap();
        let replacement = write(&board, "replacement").unwrap();
        clear_if_unchanged(&board, initial);
        assert_eq!(board.changeCount(), replacement);
        assert!(board
            .stringForType(unsafe { NSPasteboardTypeString })
            .is_some());
        clear_if_unchanged(&board, replacement);
        assert_ne!(board.changeCount(), replacement);
        assert!(board
            .stringForType(unsafe { NSPasteboardTypeString })
            .is_none());
    }
}
