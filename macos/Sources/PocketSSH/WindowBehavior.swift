import AppKit
import SwiftUI

enum MainWindowActions {
    static var reopen: (() -> Void)?
    static func restoreIfNeeded(hasVisibleWindows: Bool) {
        if !hasVisibleWindows { reopen?() }
    }
}

/// Keep the same observer while the unlock screen gives way to the workspace.
struct MainWindowSize: NSViewRepresentable {
    func makeNSView(context: Context) -> MainWindowSizeAnchor { MainWindowSizeAnchor() }
    func updateNSView(_ view: MainWindowSizeAnchor, context: Context) {}
}

final class MainWindowSizeAnchor: NSView {
    var defaults = UserDefaults.standard
    private let key = "workspace.windowSize"
    private var transitioning = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        transitioning = false
        guard let window else { return }
        center.addObserver(self, selector: #selector(saveSize), name: NSWindow.didEndLiveResizeNotification, object: window)
        center.addObserver(self, selector: #selector(closeWindow), name: NSWindow.willCloseNotification, object: window)
        center.addObserver(self, selector: #selector(saveSize), name: NSApplication.willTerminateNotification, object: NSApp)
        center.addObserver(self, selector: #selector(enterFullScreen), name: NSWindow.willEnterFullScreenNotification, object: window)
        center.addObserver(self, selector: #selector(exitFullScreen), name: NSWindow.didExitFullScreenNotification, object: window)
        // Let SwiftUI finish applying the initial scene frame before restoring the size.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            self.restoreSize(window)
        }
    }

    @objc private func closeWindow() {
        saveSize()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func enterFullScreen() {
        saveSize()
        transitioning = true
    }
    @objc private func exitFullScreen() { transitioning = false }

    @objc private func saveSize() {
        guard let window, !transitioning, !window.styleMask.contains(.fullScreen) else { return }
        let size = window.frame.size
        defaults.set([size.width, size.height], forKey: key)
    }

    private func restoreSize(_ window: NSWindow) {
        guard !transitioning, !window.styleMask.contains(.fullScreen),
              let values = defaults.array(forKey: key) as? [Double], values.count == 2,
              values.allSatisfy({ $0.isFinite && $0 > 0 }),
              let screen = window.screen ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        var frame = window.frame
        let top = frame.maxY
        frame.size.width = min(bounds.width, max(window.minSize.width, values[0]))
        frame.size.height = min(bounds.height, max(window.minSize.height, values[1]))
        frame.origin.x = max(bounds.minX, min(frame.minX, bounds.maxX - frame.width))
        frame.origin.y = max(bounds.minY, min(top, bounds.maxY) - frame.height)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }
}

/// Handle the shortcut before AppKit dispatches its default Close Window command.
struct SessionWindowShortcuts: NSViewRepresentable {
    var closeSession: () -> Bool
    var switchSession: (Int) -> Void
    var focusSearch: () -> Void
    func makeNSView(context: Context) -> SessionShortcutAnchor { SessionShortcutAnchor() }
    func updateNSView(_ view: SessionShortcutAnchor, context: Context) { view.closeSession = closeSession; view.switchSession = switchSession; view.focusSearch = focusSearch }
    static func dismantleNSView(_ view: SessionShortcutAnchor, coordinator: ()) { view.stopMonitoring() }
}
final class SessionShortcutAnchor: NSView {
    var closeSession: () -> Bool = { false }
    var switchSession: (Int) -> Void = { _ in }
    var focusSearch: () -> Void = {}
    private var monitor: Any?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock,.numericPad,.function])
        guard let window, event.window === window, window.attachedSheet == nil,
              NSApplication.shared.modalWindow == nil else { return false }
        if event.keyCode == 48 && (flags == .control || flags == [.control,.shift]) {
            switchSession(flags.contains(.shift) ? -1 : 1)
            return true
        }
        guard flags == .command else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if key == "k" { focusSearch(); return true }
        guard key == "w" else { return false }
        if !closeSession() { window.performClose(nil) }
        return true
    }
    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    }
    deinit { stopMonitoring() }
}

/// Keep Escape available when settings controls do not participate in SwiftUI focus.
struct SettingsWindowShortcuts: NSViewRepresentable {
    func makeNSView(context: Context) -> SettingsShortcutAnchor { SettingsShortcutAnchor() }
    func updateNSView(_ view: SettingsShortcutAnchor, context: Context) {}
    static func dismantleNSView(_ view: SettingsShortcutAnchor, coordinator: ()) { view.stopMonitoring() }
}
final class SettingsShortcutAnchor: NSView {
    private var monitor: Any?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command,.control,.option,.shift])
        guard event.keyCode == 53, flags.isEmpty, let window, event.window === window,
              window.attachedSheet == nil, NSApplication.shared.modalWindow == nil else { return false }
        window.performClose(nil)
        return true
    }
    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    }
    deinit { stopMonitoring() }
}

@MainActor
enum SessionConfirmation {
    static func run(_ alert: NSAlert, action: String) -> Bool {
        let confirm = alert.addButton(withTitle:action)
        let cancel = alert.addButton(withTitle:L("取消"))
        confirm.keyEquivalent = "\r"
        cancel.keyEquivalent = "\u{1b}"
        let panel = alert.window
        panel.initialFirstResponder = confirm
        panel.defaultButtonCell = confirm.cell as? NSButtonCell
        NSApp.activate()
        // The menu or terminal can still own focus until the modal loop starts.
        RunLoop.main.perform(inModes:[.modalPanel]) { [weak panel, weak confirm] in
            guard let panel, let confirm, NSApp.modalWindow === panel else { return }
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(confirm)
        }
        return alert.runModal() == .alertFirstButtonReturn
    }
}
