import AppKit
import SwiftUI

enum MainWindowActions {
    static var reopen: (() -> Void)?
    static func restoreIfNeeded(hasVisibleWindows: Bool) {
        if !hasVisibleWindows { reopen?() }
    }
}

/// Handle the shortcut before AppKit dispatches its default Close Window command.
struct SessionWindowShortcuts: NSViewRepresentable {
    var closeSession: () -> Bool
    var switchSession: (Int) -> Void
    func makeNSView(context: Context) -> SessionShortcutAnchor { SessionShortcutAnchor() }
    func updateNSView(_ view: SessionShortcutAnchor, context: Context) { view.closeSession = closeSession; view.switchSession = switchSession }
    static func dismantleNSView(_ view: SessionShortcutAnchor, coordinator: ()) { view.stopMonitoring() }
}
final class SessionShortcutAnchor: NSView {
    var closeSession: () -> Bool = { false }
    var switchSession: (Int) -> Void = { _ in }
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
        guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" else { return false }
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
