import AppKit
import SwiftUI

struct TerminalView: NSViewRepresentable {
    var frame: [String: Any]
    var input: (String, Bool, Bool) -> Void
    var resize: (Int, Int) -> Void
    var scroll: (Int) -> Void
    func makeNSView(context: Context) -> TerminalCanvas {
        let view = TerminalCanvas(); view.input = input; view.resize = resize; view.scroll = scroll; return view
    }
    func updateNSView(_ view: TerminalCanvas, context: Context) {
        view.snapshot = frame; view.input = input; view.resize = resize; view.scroll = scroll; view.needsDisplay = true
    }
}
final class TerminalCanvas: NSView, NSTextInputClient {
    var snapshot: [String: Any] = [:]
    var input: (String, Bool, Bool) -> Void = { _,_,_ in }
    var resize: (Int, Int) -> Void = { _,_ in }
    var scroll: (Int) -> Void = { _ in }
    private var marked = NSAttributedString(string: "")
    private let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private var lastSize = ""
    private var characterWidth: CGFloat { ("M" as NSString).size(withAttributes: [.font: font]).width }
    private let lineHeight: CGFloat = 19
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func scrollWheel(with event: NSEvent) { scroll(Int(event.scrollingDeltaY > 0 ? 3 : -3)) }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func layout() {
        super.layout()
        let cols = min(300,max(10,Int(bounds.width / characterWidth)))
        let rows = min(120,max(2,Int(bounds.height / lineHeight)))
        let value = "\(rows):\(cols)"
        if value != lastSize { lastSize = value; resize(rows,cols) }
    }
    private func color(_ raw: Any?) -> NSColor {
        let n = (raw as? NSNumber)?.intValue ?? 0xe5e5e5
        return NSColor(red: CGFloat((n >> 16) & 255)/255, green: CGFloat((n >> 8) & 255)/255, blue: CGFloat(n & 255)/255, alpha: 1)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(red:0.07,green:0.08,blue:0.11,alpha:1).setFill(); bounds.fill()
        for cell in snapshot["cells"] as? [[Any]] ?? [] {
            guard cell.count >= 8, let row = cell[0] as? Int, let col = cell[1] as? Int, let text = cell[2] as? String else { continue }
            let x = CGFloat(col)*characterWidth; let y = CGFloat(row)*lineHeight
            let width = characterWidth * ((cell[7] as? Bool == true) ? 2 : 1)
            color(cell[4]).setFill(); NSRect(x:x,y:y,width:width,height:lineHeight).fill()
            var attrs: [NSAttributedString.Key:Any] = [.font: (cell[5] as? Bool == true ? NSFont.monospacedSystemFont(ofSize:14,weight:.bold) : font), .foregroundColor:color(cell[3])]
            if cell[6] as? Bool == true { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            (text as NSString).draw(at: NSPoint(x:x,y:y),withAttributes:attrs)
        }
        if snapshot["hideCursor"] as? Bool != true, let cursor = snapshot["cursor"] as? [Int], cursor.count == 2 {
            NSColor.systemMint.setStroke(); NSBezierPath(rect:NSRect(x:CGFloat(cursor[1])*characterWidth,y:CGFloat(cursor[0])*lineHeight,width:characterWidth,height:lineHeight)).stroke()
            if marked.length > 0 { marked.draw(at:NSPoint(x:CGFloat(cursor[1])*characterWidth,y:CGFloat(cursor[0])*lineHeight)) }
        }
    }
    @objc func copy(_ sender: Any?) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(snapshot["text"] as? String ?? "",forType:.string)
    }
    @objc func paste(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType:.string) { input(text,false,true) }
    }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            if event.charactersIgnoringModifiers == "c" { copy(nil); return }
            if event.charactersIgnoringModifiers == "v" { paste(nil); return }
            super.keyDown(with:event); return
        }
        let special: [UInt16:String] = [126:"up",125:"down",123:"left",124:"right",115:"home",119:"end",117:"delete",116:"pageup",121:"pagedown"]
        if let key = special[event.keyCode] { input(key,true,false); return }
        if event.modifierFlags.contains(.control), let value = event.charactersIgnoringModifiers?.unicodeScalars.first, value.value >= 64 && value.value <= 127 {
            input(String(UnicodeScalar(value.value & 31)!),false,false); return
        }
        if event.keyCode == 53 { input("\u{1b}",false,false); return }
        if event.keyCode == 36 { input("\r",false,false); return }
        if event.keyCode == 48 { input("\t",false,false); return }
        if event.keyCode == 51 { input("\u{7f}",false,false); return }
        if event.modifierFlags.contains(.option), let text = event.characters { input("\u{1b}"+text,false,false); return }
        interpretKeyEvents([event])
    }
    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String ?? "")
        marked = NSAttributedString(string:""); input(text,false,false); needsDisplay = true
    }
    override func doCommand(by selector: Selector) { }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString) ?? NSAttributedString(string:string as? String ?? "",attributes:[.font:font,.foregroundColor:NSColor.systemMint]); needsDisplay = true
    }
    func unmarkText() { marked = NSAttributedString(string:""); needsDisplay = true }
    func selectedRange() -> NSRange { NSRange(location:0,length:0) }
    func markedRange() -> NSRange { NSRange(location:marked.length > 0 ? 0 : NSNotFound,length:marked.length) }
    func hasMarkedText() -> Bool { marked.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [.font,.foregroundColor,.underlineStyle] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let cursor = snapshot["cursor"] as? [Int] ?? [0,0]
        let rect = convert(NSRect(x:CGFloat(cursor[1])*characterWidth,y:CGFloat(cursor[0]+1)*lineHeight,width:characterWidth,height:lineHeight),to:nil)
        return window?.convertToScreen(rect) ?? rect
    }
    func characterIndex(for point: NSPoint) -> Int { 0 }
}
