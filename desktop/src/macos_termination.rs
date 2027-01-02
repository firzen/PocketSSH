use block2::RcBlock;
use objc2::runtime::{AnyClass, AnyObject, Imp, Sel};
use objc2::{ffi, sel, MainThreadMarker};
use objc2_app_kit::{
    NSAlert, NSAlertSecondButtonReturn, NSApplication, NSApplicationTerminateReply,
};
use objc2_foundation::{NSOperationQueue, NSString};
use std::io;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    OnceLock,
};
use tauri::{Manager, WebviewWindow};

static APP: OnceLock<tauri::AppHandle> = OnceLock::new();
static PENDING: AtomicBool = AtomicBool::new(false);

pub(crate) fn install(window: &WebviewWindow) -> io::Result<()> {
    let unavailable = || io::Error::other("无法设置 macOS 退出回调");
    let mtm = MainThreadMarker::new().ok_or_else(unavailable)?;
    let delegate = NSApplication::sharedApplication(mtm)
        .delegate()
        .ok_or_else(unavailable)?;
    let delegate: &AnyObject = delegate.as_ref();
    let class = delegate.class();
    let selector = sel!(applicationShouldTerminate:);
    if class.instance_method(selector).is_some() {
        return Err(unavailable());
    }
    APP.set(window.app_handle().clone())
        .map_err(|_| unavailable())?;
    // Tao supplies the delegate and its other callbacks. Add only the missing
    // AppKit termination callback without replacing the delegate.
    let callback: unsafe extern "C-unwind" fn(
        &AnyObject,
        Sel,
        &NSApplication,
    ) -> NSApplicationTerminateReply = should_terminate;
    let installed = unsafe {
        ffi::class_addMethod(
            (class as *const AnyClass).cast_mut(),
            selector,
            std::mem::transmute::<_, Imp>(callback),
            c"Q@:@".as_ptr(),
        )
    };
    installed.as_bool().then_some(()).ok_or_else(unavailable)
}

unsafe extern "C-unwind" fn should_terminate(
    _: &AnyObject,
    _: Sel,
    _: &NSApplication,
) -> NSApplicationTerminateReply {
    if PENDING.swap(true, Ordering::AcqRel) {
        return NSApplicationTerminateReply::TerminateLater;
    }
    if let Some(window) = APP.get().and_then(|app| app.get_webview_window("main")) {
        let script = concat!(
            "if (window.flushNotesBeforeExit) window.flushNotesBeforeExit(); ",
            "else window.__TAURI__.core.invoke('finish_workspace_exit', { proceed: true });"
        );
        if window.eval(script).is_ok() {
            return NSApplicationTerminateReply::TerminateLater;
        }
    }
    PENDING.store(false, Ordering::Release);
    NSApplicationTerminateReply::TerminateCancel
}

// AppKit can run its own event loop while a system quit is pending.
// Schedule native UI on Cocoa's main queue instead of Tao's event queue.
fn on_main(action: impl Fn() + Send + Sync + 'static) {
    let block = RcBlock::new(action);
    unsafe { NSOperationQueue::mainQueue().addOperationWithBlock(&block) };
}

pub(crate) fn complete(proceed: bool) -> bool {
    if !PENDING.load(Ordering::Acquire) {
        return false;
    }
    on_main(move || {
        if let Some(mtm) = MainThreadMarker::new() {
            PENDING.store(false, Ordering::Release);
            NSApplication::sharedApplication(mtm).replyToApplicationShouldTerminate(proceed);
        }
    });
    true
}

pub(crate) fn confirm_sync_exit(reason: String, english: bool) -> Result<bool, String> {
    let (send, receive) = std::sync::mpsc::channel();
    on_main(move || {
        let Some(mtm) = MainThreadMarker::new() else {
            let _ = send.send(false);
            return;
        };
        let (title, preserved, cancel, quit) = if english {
            (
                "Sync on quit failed",
                "Local data has been preserved.",
                "Cancel quit",
                "Quit anyway",
            )
        } else {
            ("退出同步失败", "本机资料已保留。", "取消退出", "仍然退出")
        };
        let alert = NSAlert::new(mtm);
        alert.setMessageText(&NSString::from_str(title));
        alert.setInformativeText(&NSString::from_str(&format!("{reason}\n{preserved}")));
        alert.addButtonWithTitle(&NSString::from_str(cancel));
        alert.addButtonWithTitle(&NSString::from_str(quit));
        NSApplication::sharedApplication(mtm).activate();
        let result = alert.runModal();
        let _ = send.send(result == NSAlertSecondButtonReturn);
    });
    receive.recv().map_err(|_| "退出确认中断".into())
}
