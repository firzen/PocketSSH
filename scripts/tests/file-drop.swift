import AppKit

private final class FileDrag: NSObject, NSDraggingInfo {
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey:Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    deinit { draggingPasteboard.releaseGlobally() }
}
private func require(_ value: Bool, _ message: String) throws {
    if !value { throw NSError(domain:"PocketSSH.FileDropTests",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
}
@main struct FileDropChecks {
    static func main() throws {
        _ = NSApplication.shared
        let canvas = TerminalCanvas(frame:NSRect(x:0,y:0,width:640,height:480))
        let drag = FileDrag()
        let files = [URL(fileURLWithPath:"/tmp/中文 空格.txt"),URL(fileURLWithPath:"/tmp/second.bin")]
        drag.draggingPasteboard.writeObjects(files as [NSURL])
        var received: [URL] = []
        var inputReceived = false
        canvas.input = { _,_,_ in inputReceived = true }
        canvas.filesDropped = { received = $0; return true }
        try require(canvas.draggingEntered(drag) == .copy,"File drag was rejected")
        try require(canvas.prepareForDragOperation(drag),"Drop preparation was refused")
        try require(canvas.performDragOperation(drag),"File drop was rejected")
        try require(received == files,"Dropped file URLs changed or multiple files were lost")
        try require(!inputReceived,"File drag injected terminal input")
        received = []; canvas.acceptsFiles = false
        try require(canvas.draggingEntered(drag).isEmpty,"Inactive session accepted drag")
        try require(!canvas.performDragOperation(drag) && received.isEmpty,"Inactive session received files")
        canvas.acceptsFiles = true
        drag.draggingPasteboard.clearContents(); drag.draggingPasteboard.setString("plain text",forType:.string)
        try require(canvas.draggingEntered(drag).isEmpty,"Text was mistaken for a file")
        print("PASS: native file pasteboard, multiple URLs, Unicode paths, inactive sessions, text rejection, no terminal input")
    }
}
