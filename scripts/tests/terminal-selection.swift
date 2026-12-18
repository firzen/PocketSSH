import AppKit

@main struct TerminalSelectionTests {
    static func main() {
        let app = NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:400,height:200),styleMask:[.titled],backing:.buffered,defer:false)
        let canvas = TerminalCanvas(frame:NSRect(x:0,y:0,width:400,height:200))
        window.contentView = canvas
        window.makeFirstResponder(canvas)
        canvas.snapshot = ["rows":2,"cols":10,"text":"abc中\nxyz","cells":[
            [0,0,"a",0,0,false,false,false],[0,1,"b",0,0,false,false,false],
            [0,2,"c",0,0,false,false,false],[0,3,"中",0,0,false,false,true],
            [1,0,"x",0,0,false,false,false],[1,1,"y",0,0,false,false,false],[1,2,"z",0,0,false,false,false]
        ]]
        let width = ("M" as NSString).size(withAttributes:[.font:NSFont.monospacedSystemFont(ofSize:14,weight:.regular)]).width
        func mouse(_ type: NSEvent.EventType, _ col: CGFloat, _ row: CGFloat) -> NSEvent {
            let point = canvas.convert(NSPoint(x:col * width,y:row * 19 + 5),to:nil)
            return NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        }
        func select(_ start: CGFloat, _ row: CGFloat, _ end: CGFloat, _ endRow: CGFloat) {
            canvas.mouseDown(with:mouse(.leftMouseDown,start,row))
            canvas.mouseDragged(with:mouse(.leftMouseDragged,end,endRow))
            canvas.mouseUp(with:mouse(.leftMouseUp,end,endRow))
        }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString("keep",forType:.string)
        canvas.copy(nil)
        precondition(NSPasteboard.general.string(forType:.string) == "keep")
        select(1,0,5,0); canvas.copy(nil)
        precondition(NSPasteboard.general.string(forType:.string) == "bc中")
        select(2,1,1,0); canvas.copy(nil)
        precondition(NSPasteboard.general.string(forType:.string) == "bc中\nxy")
        var pasted = ""
        canvas.input = { text,key,paste in precondition(!key && paste); pasted = text }
        let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"v",charactersIgnoringModifiers:"v",isARepeat:false,keyCode:9)!
        func paste(answer: NSApplication.ModalResponse) {
            let timer = Timer(timeInterval:0.1,repeats:true) { _ in
                if NSApp.modalWindow != nil { NSApp.stopModal(withCode:answer) }
            }
            RunLoop.main.add(timer,forMode:.modalPanel)
            defer { timer.invalidate() }
            window.makeFirstResponder(canvas)
            precondition(canvas.performKeyEquivalent(with:event))
        }
        paste(answer:.alertFirstButtonReturn)
        precondition(pasted.isEmpty)
        paste(answer:.alertSecondButtonReturn)
        precondition(pasted == "bc中\nxy")
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString("abc\r\n",forType:.string)
        paste(answer:.alertThirdButtonReturn)
        precondition(pasted == "abc")
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString("bc中\nxy",forType:.string)
        canvas.snapshot = ["rows":2,"cols":10,"text":"new"]
        canvas.copy(nil)
        precondition(NSPasteboard.general.string(forType:.string) == "bc中\nxy")
        _ = app
        print("PASS: empty selection, forward and reverse drag, wide characters, multiline copy, Cmd+V paste, output invalidation")
    }
}
