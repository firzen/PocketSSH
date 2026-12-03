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
        var reopened = 0
        MainWindowActions.reopen = { reopened += 1 }
        MainWindowActions.restoreIfNeeded(hasVisibleWindows:true)
        try require(reopened == 0,"Reopen created another visible window")
        MainWindowActions.restoreIfNeeded(hasVisibleWindows:false)
        try require(reopened == 1,"Reopen did not request the main window")
        MainWindowActions.reopen = nil
        anchor.stopMonitoring()
        print("PASS: active session, last session, empty window, cancellation, shortcut scope, sheet, Dock reopen")
    }
}
