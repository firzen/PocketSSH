use objc2_app_kit::{NSPasteboard, NSPasteboardContentsOptions, NSPasteboardTypeString};
use objc2_foundation::{NSData, NSString};
use std::time::Duration;
use tauri::AppHandle;

fn write(board: &NSPasteboard, value: &str, concealed: bool) -> Result<isize, String> {
    if concealed {
        board.prepareForNewContentsWithOptions(NSPasteboardContentsOptions::CurrentHostOnly);
        board.setData_forType(
            Some(&NSData::new()),
            &NSString::from_str("org.nspasteboard.ConcealedType"),
        );
    } else {
        board.clearContents();
    }
    if !board.setString_forType(&NSString::from_str(value), unsafe {
        NSPasteboardTypeString
    }) {
        return Err("无法复制".into());
    }
    Ok(board.changeCount())
}

fn clear_if_unchanged(board: &NSPasteboard, change: isize) {
    if board.changeCount() == change {
        board.clearContents();
    }
}

pub(super) fn copy(app: &AppHandle, value: &str, concealed: bool) -> Result<(), String> {
    let change = write(&NSPasteboard::generalPasteboard(), value, concealed)?;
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
        let initial = write(&board, "fixture", true).unwrap();
        assert!(board
            .dataForType(&NSString::from_str("org.nspasteboard.ConcealedType"))
            .is_some());
        let replacement = write(&board, "replacement", false).unwrap();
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
