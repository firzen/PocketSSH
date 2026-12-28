import AppKit

private final class TestWindow: NSWindow {
    var closeCount = 0
    var testSheet: NSWindow?
    override var attachedSheet: NSWindow? { testSheet }
    override func performClose(_ sender: Any?) { closeCount += 1 }
}
private func require(_ value: Bool, _ message: String) throws {
    if !value { throw NSError(domain:"PocketSSH.WindowTests",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
}
@main struct WindowBehaviorChecks {
    static func main() throws {
        _ = NSApplication.shared
        let window = TestWindow(contentRect:NSRect(x:0,y:0,width:400,height:300),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let anchor = SessionShortcutAnchor(frame:.zero)
        window.contentView = anchor
        func event(_ text: String = "w", _ modifiers: NSEvent.ModifierFlags = .command, keyCode: UInt16 = 13) -> NSEvent {
            NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,timestamp:0,
                            windowNumber:window.windowNumber,context:nil,characters:text,
                            charactersIgnoringModifiers:text,isARepeat:false,keyCode:keyCode)!
        }
        var steps: [Int] = []
        anchor.switchSession = { steps.append($0) }
        try require(anchor.handle(event("\t",.control,keyCode:48)),"Ctrl+Tab was not handled")
        try require(anchor.handle(event("\t",[.control,.shift],keyCode:48)),"Ctrl+Shift+Tab was not handled")
        try require(steps == [1,-1],"Tab navigation direction was incorrect")
        try require(!anchor.handle(event("\t",[],keyCode:48)),"Plain Tab was intercepted")
        var searches = 0
        anchor.focusSearch = { searches += 1 }
        try require(anchor.handle(event("k",.command,keyCode:40)) && searches == 1,"Cmd+K did not focus search")
        try require(!anchor.handle(event("K",[.command,.shift],keyCode:40)),"Link shortcut intercepted")
        try require(!anchor.handle(event("k",[],keyCode:40)),"Typing K was intercepted")
        var sessions = 2
        anchor.closeSession = {
            if sessions == 0 { return false }
            sessions -= 1; return true
        }
        try require(anchor.handle(event()),"Cmd+W was not handled")
        try require(sessions == 1 && window.closeCount == 0,"First shortcut closed the window")
        try require(anchor.handle(event()),"Last session shortcut was not handled")
        try require(sessions == 0 && window.closeCount == 0,"Last session shortcut also closed the window")
        try require(anchor.handle(event()),"Empty window shortcut was not handled")
        try require(window.closeCount == 1,"Empty window was not closed")
        anchor.closeSession = { true } // Simulates cancelling the existing session-close confirmation.
        try require(anchor.handle(event()) && window.closeCount == 1,"Cancelling session close closed the window")
        try require(!anchor.handle(event("w",[.command,.shift])),"Cmd+Shift+W was intercepted")
        try require(!anchor.handle(event("w",[])),"Plain W was intercepted")
        try require(!anchor.handle(event("q")),"Another command was intercepted")
        window.testSheet = NSWindow(contentRect:.zero,styleMask:[],backing:.buffered,defer:false)
        try require(!anchor.handle(event("k",.command,keyCode:40)) && searches == 1,"Sheet search shortcut was intercepted")
        try require(!anchor.handle(event()),"Sheet shortcut was intercepted")
        try require(!anchor.handle(event("\t",.control,keyCode:48)),"Sheet tab shortcut was intercepted")
        window.testSheet = nil
        let settings = SettingsShortcutAnchor(frame:.zero)
        window.contentView = settings
        try require(settings.handle(event("\u{1b}",[],keyCode:53)),"Settings Escape was not handled")
        try require(window.closeCount == 2,"Settings Escape did not close its window")
        try require(!settings.handle(event("\u{1b}",.command,keyCode:53)),"Modified Escape was intercepted")
        window.testSheet = NSWindow(contentRect:.zero,styleMask:[],backing:.buffered,defer:false)
        try require(!settings.handle(event("\u{1b}",[],keyCode:53)),"Settings Escape intercepted a sheet")
        window.testSheet = nil
        settings.stopMonitoring()
        window.contentView = anchor
        NSApp.setActivationPolicy(.regular)
        NSApp.finishLaunching()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        RunLoop.main.run(until:Date().addingTimeInterval(0.35))
        for accept in [false,true] {
            let alert = NSAlert()
            alert.messageText = "Session focus test"
            var focused = false
            let timer = Timer(timeInterval:0.25,repeats:false) { _ in
                MainActor.assumeIsolated {
                    let panel = alert.window
                    focused = panel.isKeyWindow && NSApp.modalWindow === panel &&
                        panel.firstResponder === alert.buttons[0] && panel.defaultButtonCell === alert.buttons[0].cell && !anchor.handle(event())
                    let key = accept ? "\r" : "\u{1b}"
                    let press = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                        windowNumber:panel.windowNumber,context:nil,characters:key,
                        charactersIgnoringModifiers:key,isARepeat:false,keyCode:accept ? 36 : 53)!
                    NSApp.sendEvent(press)
                }
            }
            let timeout = Timer(timeInterval:2,repeats:false) { _ in MainActor.assumeIsolated { NSApp.abortModal() } }
            RunLoop.main.add(timer,forMode:.modalPanel)
            RunLoop.main.add(timeout,forMode:.modalPanel)
            let accepted = SessionConfirmation.run(alert,action:"Close")
            let expired = !timeout.isValid
            timeout.invalidate()
            try require(focused && !expired && accepted == accept,"Session alert keyboard focus failed accept=\(accept) accepted=\(accepted) timeout=\(expired)")
        }
        print("PASS: SSH alert key window, Return, Escape and modal shortcut isolation")
        var reopened = 0
        MainWindowActions.reopen = { reopened += 1 }
        MainWindowActions.restoreIfNeeded(hasVisibleWindows:true)
        try require(reopened == 0,"Reopen created another visible window")
        MainWindowActions.restoreIfNeeded(hasVisibleWindows:false)
        try require(reopened == 1,"Reopen did not request the main window")
        MainWindowActions.reopen = nil
        anchor.stopMonitoring()

        let suite = "PocketSSH.WindowTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        func mainWindow() -> NSWindow {
            let w = NSWindow(contentRect:NSRect(x:40,y:40,width:400,height:300),
                             styleMask:[.titled,.resizable,.closable],backing:.buffered,defer:false)
            w.isReleasedWhenClosed = false
            let sizeAnchor = MainWindowSizeAnchor()
            sizeAnchor.defaults = defaults
            w.contentView = sizeAnchor
            RunLoop.main.run(until:Date().addingTimeInterval(0.05))
            return w
        }
        let first = mainWindow()
        try require(first.frame.width == 400,"First open changed default width")
        first.setContentSize(NSSize(width:531,height:346))
        let expected = first.frame.size
        first.close()
        let second = mainWindow()
        try require(second.frame.size == expected,"Close and reopen lost the window size")
        second.setContentSize(NSSize(width:565,height:370))
        let normal = second.frame.size
        NotificationCenter.default.post(name:NSWindow.willEnterFullScreenNotification,object:second)
        second.setContentSize(NSSize(width:710,height:480))
        second.close()
        let third = mainWindow()
        try require(third.frame.size == normal,"Full screen overwrote normal window size")
        third.setContentSize(NSSize(width:615,height:385))
        let beforeQuit = third.frame.size
        NotificationCenter.default.post(name:NSApplication.willTerminateNotification,object:NSApp)
        third.contentView = nil
        third.close()
        let fourth = mainWindow()
        try require(fourth.frame.size == beforeQuit,"Quit lost the window size")
        fourth.close()
        print("PASS: default size, window close, full-screen guard, quit notification and reopen")
        print("PASS: active session, last session, empty window, cancellation, shortcut scope, sheet, Dock reopen")
    }
}
