import AppKit

private final class FocusWindow: NSWindow {
    var testKey = true
    var testSheet: NSWindow?
    override var attachedSheet: NSWindow? { testSheet }
    override var isKeyWindow: Bool { testKey }
}
private final class TrackingCanvas: TerminalCanvas {
    var invalidatedRects: [NSRect] = []
    override func setNeedsDisplay(_ invalidRect: NSRect) {
        invalidatedRects.append(invalidRect)
        super.setNeedsDisplay(invalidRect)
    }
}
private final class OtherInput: NSView {
    override var acceptsFirstResponder: Bool { true }
}
private func settle() { RunLoop.main.run(until:Date().addingTimeInterval(0.03)) }
private func require(_ value: Bool, _ message: String) throws {
    if !value { throw NSError(domain:"PocketSSH.FocusTests",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
}
@main struct TerminalFocusChecks {
    static func main() throws {
        _ = NSApplication.shared
        let window = FocusWindow(contentRect:NSRect(x:0,y:0,width:640,height:480),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = NSView(frame:NSRect(x:0,y:0,width:640,height:480))
        let canvas = TrackingCanvas(frame:root.bounds)
        let other = OtherInput(frame:NSRect(x:0,y:0,width:20,height:20))
        window.contentView = root; root.addSubview(canvas); root.addSubview(other)
        let first = UUID()
        canvas.requestKeyboardFocus(first); settle()
        try require(window.firstResponder === canvas,"New terminal did not receive focus")
        _ = window.makeFirstResponder(other)
        canvas.snapshot = ["text":"output refresh"]
        canvas.requestKeyboardFocus(first); settle()
        try require(window.firstResponder === other,"Frame refresh stole focus from another input")
        canvas.requestKeyboardFocus(UUID()); settle()
        try require(window.firstResponder === canvas,"Explicit tab activation did not restore focus")
        _ = window.makeFirstResponder(other)
        window.testSheet = NSWindow(contentRect:.zero,styleMask:[],backing:.buffered,defer:false)
        canvas.requestKeyboardFocus(UUID()); settle()
        try require(window.firstResponder === other,"Terminal stole focus while a sheet was open")
        window.testSheet = nil
        NotificationCenter.default.post(name:NSWindow.didEndSheetNotification,object:window); settle()
        try require(window.firstResponder === canvas,"Terminal did not receive focus after sheet dismissal")
        _ = window.makeFirstResponder(other); window.testKey = false
        canvas.requestKeyboardFocus(UUID()); settle()
        try require(window.firstResponder === other,"Terminal focused an inactive window")
        window.testKey = true
        NotificationCenter.default.post(name:NSWindow.didBecomeKeyNotification,object:window); settle()
        try require(window.firstResponder === canvas,"Pending focus was lost before window activation")
        var frame: [String:Any] = ["revision":UInt64(1),"rows":2,"cols":10,"cursor":[0,0],"hideCursor":false,
                                  "cells":[[0,0,"A",0xe5e5e5,0x12151c,false,false,false],
                                           [1,0,"中",0xe5e5e5,0x12151c,true,true,true]]]
        canvas.snapshot = frame
        canvas.needsDisplay = false; canvas.invalidatedRects.removeAll()
        canvas.snapshot = frame
        try require(!canvas.needsDisplay,"Identical revision caused a repaint")
        frame["revision"] = UInt64(2); frame["status"] = "metadata update"
        canvas.snapshot = frame
        try require(!canvas.needsDisplay,"Metadata-only update caused a repaint")
        frame["revision"] = UInt64(3)
        frame["cells"] = [[0,0,"B",0xe5e5e5,0x12151c,false,false,false],
                          [1,0,"中",0xe5e5e5,0x12151c,true,true,true]]
        canvas.snapshot = frame
        try require(canvas.invalidatedRects.contains { $0.minY == 0 && $0.height == 19 },"Changed text did not invalidate its row")
        try require(!canvas.invalidatedRects.contains { $0.minY == 19 },"Unchanged row was invalidated")
        canvas.needsDisplay = false; canvas.invalidatedRects.removeAll()
        frame["revision"] = UInt64(4); frame["cursor"] = [1,2]
        canvas.snapshot = frame
        try require(canvas.invalidatedRects.count == 2,"Cursor movement did not invalidate its rows")
        canvas.needsDisplay = false; canvas.invalidatedRects.removeAll()
        var sent = ""
        canvas.input = { text,_,_ in sent += text }
        canvas.insertText("test",replacementRange:NSRange(location:NSNotFound,length:0))
        try require(sent == "test" && !canvas.needsDisplay,"Input without composition forced a repaint")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:100,pixelsHigh:100,
                                      bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
                                      colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let context = NSGraphicsContext(bitmapImageRep:bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.magenta.setFill(); NSRect(x:0,y:0,width:100,height:100).fill()
        let drawing = TerminalCanvas(frame:NSRect(x:0,y:0,width:50,height:50))
        drawing.draw(NSRect(x:-20,y:-20,width:120,height:120))
        NSGraphicsContext.restoreGraphicsState()
        let outside = bitmap.colorAt(x:75,y:75)!.usingColorSpace(.deviceRGB)!
        try require(outside.redComponent > 0.9 && outside.blueComponent > 0.9 && outside.greenComponent < 0.1,
                    "Terminal drew outside its bounds and covered neighboring controls")
        print("PASS: new terminal, output refresh, tab activation, sheet dismissal, inactive window, deferred focus, unchanged frames, dirty rows, cursor, input, drawing bounds")
    }
}
