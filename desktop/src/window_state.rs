use block2::RcBlock;
use objc2::{rc::Retained, MainThreadMarker};
use objc2_app_kit::{
    NSScreen, NSWindow, NSWindowDidEndLiveResizeNotification,
    NSWindowDidExitFullScreenNotification, NSWindowStyleMask,
    NSWindowWillEnterFullScreenNotification,
};
use objc2_foundation::{
    NSNotification, NSNotificationCenter, NSNotificationName, NSOperationQueue, NSRect,
};
use std::{
    fs::{self, OpenOptions},
    io::Write,
    path::Path,
    ptr::NonNull,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
};
use tauri::{AppHandle, Manager, WebviewWindow};

#[derive(Default)]
struct FrameState {
    transitioning: AtomicBool,
}

fn store_size(window: &NSWindow, path: &Path, state: &FrameState) {
    if state.transitioning.load(Ordering::Relaxed)
        || window.styleMask().contains(NSWindowStyleMask::FullScreen)
        || window.isMiniaturized()
    {
        return;
    }
    let size = window.frame().size;
    if let Ok(saved) = serde_json::to_vec(&[size.width, size.height]) {
        let _ = replace_size(path, &saved);
    }
}

fn replace_size(path: &Path, content: &[u8]) -> std::io::Result<()> {
    let directory = path.parent().ok_or(std::io::ErrorKind::InvalidInput)?;
    fs::create_dir_all(directory)?;
    let temporary = directory.join(format!(".window-size-{}.tmp", uuid::Uuid::new_v4()));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temporary)?;
    let written = file.write_all(content).and_then(|()| file.sync_all());
    drop(file);
    let result = written.and_then(|()| fs::rename(&temporary, path));
    if result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    result
}

fn restored_frame(mut frame: NSRect, bounds: NSRect, minimum: [f64; 2], size: [f64; 2]) -> NSRect {
    let top = frame.origin.y + frame.size.height;
    frame.size.width = size[0].max(minimum[0]).min(bounds.size.width);
    frame.size.height = size[1].max(minimum[1]).min(bounds.size.height);
    frame.origin.x = frame.origin.x.clamp(
        bounds.origin.x,
        bounds.origin.x + bounds.size.width - frame.size.width,
    );
    frame.origin.y =
        (top.min(bounds.origin.y + bounds.size.height) - frame.size.height).max(bounds.origin.y);
    frame
}

fn restore_size(window: &NSWindow, path: &Path, main: MainThreadMarker) {
    if window.styleMask().contains(NSWindowStyleMask::FullScreen) {
        return;
    }
    let Some(size) = fs::read(path)
        .ok()
        .and_then(|bytes| serde_json::from_slice::<[f64; 2]>(&bytes).ok())
        .filter(|values| values.iter().all(|value| value.is_finite() && *value > 0.0))
    else {
        return;
    };
    let Some(screen) = window.screen().or_else(|| NSScreen::mainScreen(main)) else {
        return;
    };
    let minimum = window.minSize();
    let frame = restored_frame(
        window.frame(),
        screen.visibleFrame(),
        [minimum.width, minimum.height],
        size,
    );
    if frame != window.frame() {
        window.setFrame_display(frame, true);
    }
}

fn path(app: &AppHandle) -> Option<std::path::PathBuf> {
    app.path()
        .app_data_dir()
        .ok()
        .map(|directory| directory.join("workspace-window-size.json"))
}

fn native_window(window: &WebviewWindow, _main: MainThreadMarker) -> Option<Retained<NSWindow>> {
    let raw = window.ns_window().ok()?.cast::<NSWindow>();
    // Tauri provides the main-thread NSWindow pointer for this webview.
    unsafe { Retained::retain(raw) }
}

pub(crate) fn install(window: &WebviewWindow) {
    let Some(path) = path(window.app_handle()) else {
        return;
    };
    let state = Arc::new(FrameState::default());
    window.app_handle().manage(state.clone());
    let handle = window.clone();
    let _ = window.run_on_main_thread(move || {
        let Some(main) = MainThreadMarker::new() else {
            return;
        };
        let Some(window) = native_window(&handle, main) else {
            return;
        };
        restore_size(&window, &path, main);
        let center = NSNotificationCenter::defaultCenter();
        for (name, phase) in [
            (unsafe { NSWindowDidEndLiveResizeNotification }, 0),
            (unsafe { NSWindowWillEnterFullScreenNotification }, 1),
            (unsafe { NSWindowDidExitFullScreenNotification }, 2),
        ] {
            let name: &NSNotificationName = name;
            let path = path.clone();
            let state = state.clone();
            let block = RcBlock::new(move |event: NonNull<NSNotification>| {
                let Some(_) = MainThreadMarker::new() else {
                    return;
                };
                // The observer is registered only for the native main window below.
                let Some(window) = (unsafe { event.as_ref().object() })
                    .and_then(|object| object.downcast::<NSWindow>().ok())
                else {
                    return;
                };
                match phase {
                    1 => {
                        store_size(&window, &path, &state);
                        state.transitioning.store(true, Ordering::Relaxed);
                    }
                    2 => state.transitioning.store(false, Ordering::Relaxed),
                    _ => store_size(&window, &path, &state),
                }
            });
            // The notification center owns the block for this process-lifetime main window.
            let _observer = unsafe {
                center.addObserverForName_object_queue_usingBlock(
                    Some(name),
                    Some(&window),
                    Some(&NSOperationQueue::mainQueue()),
                    &block,
                )
            };
        }
    });
}

pub(crate) fn remember(app: &AppHandle) {
    let (Some(main), Some(path), Some(state), Some(window)) = (
        MainThreadMarker::new(),
        path(app),
        app.try_state::<Arc<FrameState>>(),
        app.get_webview_window("main"),
    ) else {
        return;
    };
    if let Some(window) = native_window(&window, main) {
        store_size(&window, &path, state.inner());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use objc2_foundation::{NSPoint, NSSize};

    #[test]
    fn restored_window_clamps_to_current_visible_bounds() {
        let bounds = NSRect::new(NSPoint::new(100.0, 25.0), NSSize::new(1400.0, 900.0));
        let baseline = NSRect::new(NSPoint::new(1300.0, 725.0), NSSize::new(1120.0, 740.0));
        let frame = restored_frame(baseline, bounds, [900.0, 600.0], [1600.0, 300.0]);
        assert_eq!(frame.size, NSSize::new(1400.0, 600.0));
        assert_eq!(frame.origin, NSPoint::new(100.0, 325.0));
    }
}
