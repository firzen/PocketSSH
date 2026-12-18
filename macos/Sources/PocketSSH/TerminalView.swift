import AppKit
import SwiftUI

struct TerminalView: NSViewRepresentable {
    @ObservedObject private var prefs = AppPreferences.shared
    var acceptsFiles = true
    var filesDropped: ([URL]) -> Bool = { _ in false }
    var frame: [String: Any]
    var focusRequest: UUID
    var input: (String, Bool, Bool) -> Void
    var resize: (Int, Int) -> Void
    var scroll: (Int) -> Void
    func makeNSView(context: Context) -> TerminalCanvas {
        let view = TerminalCanvas(); view.clipsToBounds = true; view.input = input; view.resize = resize; view.scroll = scroll; view.acceptsFiles = acceptsFiles; view.filesDropped = filesDropped; view.registerForDraggedTypes([.fileURL]); return view
    }
    func updateNSView(_ view: TerminalCanvas, context: Context) {
        view.configure(prefs); view.acceptsFiles = acceptsFiles; view.filesDropped = filesDropped; view.snapshot = frame; view.input = input; view.resize = resize; view.scroll = scroll
        view.requestKeyboardFocus(focusRequest)
    }
}
class TerminalCanvas: NSView, NSTextInputClient {
    var snapshot: [String: Any] = [:] {
        didSet { updateDisplay(previous:oldValue) }
    }
    var acceptsFiles = true
    var filesDropped: ([URL]) -> Bool = { _ in false }
    private var dragActive = false { didSet { needsDisplay = true } }
    private func draggedFiles(_ sender: NSDraggingInfo) -> [URL] {
        (sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL]) ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragActive = acceptsFiles && !draggedFiles(sender).isEmpty; return dragActive ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { dragActive = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dragActive = false; return acceptsFiles && filesDropped(draggedFiles(sender))
    }
    private struct Cell: Equatable {
        let col: Int; let text: String; let fg: Int; let bg: Int
        let bold: Bool; let underline: Bool; let wide: Bool
    }
    private struct Style: Hashable { let fg: Int; let bold: Bool; let underline: Bool }
    private var selectionAnchor: Int?
    private var selectionEnd: Int?
    private var selectionRange: Range<Int>? {
        guard let anchor = selectionAnchor, let end = selectionEnd, anchor != end else { return nil }
        return min(anchor,end)..<max(anchor,end)
    }
    private func clearSelection() {
        selectionAnchor = nil; selectionEnd = nil; needsDisplay = true
    }
    private var renderedRows: [[Cell]] = []
    private var attributes: [Style:[NSAttributedString.Key:Any]] = [:]
    private var colors: [Int:NSColor] = [:]
    private func invalidateRow(_ row: Int) {
        guard row >= 0 else { return }
        setNeedsDisplay(NSRect(x:0,y:CGFloat(row)*lineHeight,width:bounds.width,height:lineHeight))
    }
    private func invalidateCursor() {
        if let cursor = snapshot["cursor"] as? [Int], cursor.count == 2 { invalidateRow(cursor[0]) }
    }
    private func updateDisplay(previous: [String:Any]) {
        if let revision = snapshot["revision"] as? UInt64,
           let old = previous["revision"] as? UInt64, revision == old { return }
        // A selection belongs to the displayed content, not future terminal output.
        if snapshot["text"] as? String != previous["text"] as? String ||
            snapshot["cols"] as? Int != previous["cols"] as? Int ||
            snapshot["rows"] as? Int != previous["rows"] as? Int { clearSelection() }
        let count = min(120,max(0,snapshot["rows"] as? Int ?? 0))
        var rows = Array(repeating:[Cell](),count:count)
        for raw in snapshot["cells"] as? [[Any]] ?? [] {
            guard raw.count >= 8, let row = raw[0] as? Int, row >= 0, row < count,
                  let col = raw[1] as? Int, let text = raw[2] as? String else { continue }
            rows[row].append(Cell(col:col,text:text,fg:(raw[3] as? NSNumber)?.intValue ?? 0xe5e5e5,
                                  bg:(raw[4] as? NSNumber)?.intValue ?? 0x12151c,
                                  bold:raw[5] as? Bool == true,underline:raw[6] as? Bool == true,wide:raw[7] as? Bool == true))
        }
        if rows.count != renderedRows.count || snapshot["cols"] as? Int != previous["cols"] as? Int {
            renderedRows = rows; needsDisplay = true
        } else {
            for row in rows.indices where rows[row] != renderedRows[row] { invalidateRow(row) }
            renderedRows = rows
        }
        if snapshot["cursor"] as? [Int] != previous["cursor"] as? [Int] ||
            snapshot["hideCursor"] as? Bool != previous["hideCursor"] as? Bool {
            if let cursor = previous["cursor"] as? [Int], cursor.count == 2 { invalidateRow(cursor[0]) }
            invalidateCursor()
        }
    }
    var input: (String, Bool, Bool) -> Void = { _,_,_ in }
    var resize: (Int, Int) -> Void = { _,_ in }
    var scroll: (Int) -> Void = { _ in }
    private var focusToken: UUID?
    private var focusPending = false
    private var focusObservers: [NSObjectProtocol] = []
    func requestKeyboardFocus(_ token: UUID) {
        guard focusToken != token else { return }
        focusToken = token; focusPending = true
        scheduleFocus()
    }
    private func scheduleFocus() {
        DispatchQueue.main.async { [weak self] in self?.applyPendingFocus() }
    }
    private func applyPendingFocus() {
        guard focusPending, let window, window.isKeyWindow,
              window.attachedSheet == nil, NSApplication.shared.modalWindow == nil else { return }
        if window.makeFirstResponder(self) { focusPending = false }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        focusObservers.removeAll()
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didEndSheetNotification] {
            focusObservers.append(NotificationCenter.default.addObserver(forName:name,object:window,queue:.main) { [weak self] _ in
                self?.scheduleFocus()
            })
        }
        scheduleFocus()
    }
    deinit { for observer in focusObservers { NotificationCenter.default.removeObserver(observer) } }
    private var marked = NSAttributedString(string: "")
    private var font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private var lastSize = ""
    private lazy var characterWidth: CGFloat = ("M" as NSString).size(withAttributes:[.font:font]).width
    private var boldFont = NSFont.monospacedSystemFont(ofSize:14,weight:.bold)
    override var isOpaque: Bool { true }
    private var lineHeight: CGFloat = 19
    private var preferenceKey = ""
    private var terminalBackground = 0x12151c
    private var terminalForeground = 0xe5e5e5
    func configure(_ prefs:AppPreferences) {
        let key = "\(prefs.terminalSize):\(prefs.terminalFont):\(prefs.appearance)"
        guard key != preferenceKey else { return }; preferenceKey = key
        font = prefs.terminalFont == "System" ? NSFont.monospacedSystemFont(ofSize:prefs.terminalSize,weight:.regular) : NSFont(name:prefs.terminalFont,size:prefs.terminalSize) ?? NSFont.monospacedSystemFont(ofSize:prefs.terminalSize,weight:.regular)
        boldFont = NSFontManager.shared.convert(font,toHaveTrait:.boldFontMask)
        characterWidth = ("M" as NSString).size(withAttributes:[.font:font]).width
        lineHeight = ceil(font.ascender - font.descender + font.leading + 2)
        terminalBackground = prefs.terminalBackground; terminalForeground = prefs.terminalForeground
        attributes.removeAll(); colors.removeAll(); needsDisplay = true; needsLayout = true
    }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var scrollRemainder: CGFloat = 0
    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        if !event.hasPreciseScrollingDeltas { scroll(delta > 0 ? 3 : -3); return }
        if event.phase == .began || delta * scrollRemainder < 0 { scrollRemainder = 0 }
        scrollRemainder += delta
        let lines = Int(scrollRemainder / max(lineHeight,1))
        if lines != 0 { scrollRemainder -= CGFloat(lines) * max(lineHeight,1); scroll(lines) }
    }
    private func selectionPosition(_ event: NSEvent) -> Int {
        let point = convert(event.locationInWindow,from:nil)
        let cols = max(1,snapshot["cols"] as? Int ?? 1)
        let row = min(max(0,Int(floor(point.y / lineHeight))),max(0,renderedRows.count - 1))
        var col = min(cols,max(0,Int((point.x / characterWidth).rounded())))
        if row < renderedRows.count,
           let cell = renderedRows[row].first(where: { $0.wide && col == $0.col + 1 }) {
            col = point.x / characterWidth < CGFloat(cell.col + 1) ? cell.col : cell.col + 2
        }
        return row * cols + col
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        selectionAnchor = selectionPosition(event); selectionEnd = selectionAnchor; needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        selectionEnd = selectionPosition(event); needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        selectionEnd = selectionPosition(event); needsDisplay = true
    }
    override func layout() {
        super.layout()
        let cols = min(300,max(10,Int(bounds.width / characterWidth)))
        let rows = min(120,max(2,Int(bounds.height / lineHeight)))
        let value = "\(rows):\(cols)"
        if value != lastSize { lastSize = value; resize(rows,cols) }
    }
    private var accentColor: NSColor { color(terminalBackground == 0xfafbf7 ? 0x4d7d2d : 0x78d9b8) }
    private func color(_ n: Int) -> NSColor {
        if let cached = colors[n] { return cached }
        let value = n == 0x12151c ? terminalBackground : n == 0xe5e5e5 ? terminalForeground : n
        let result = NSColor(red:CGFloat((value >> 16) & 255)/255,green:CGFloat((value >> 8) & 255)/255,blue:CGFloat(value & 255)/255,alpha:1)
        if colors.count >= 512 { colors.removeAll(keepingCapacity:true) }
        colors[n] = result
        return result
    }
    private func textAttributes(_ cell: Cell) -> [NSAttributedString.Key:Any] {
        let style = Style(fg:cell.fg,bold:cell.bold,underline:cell.underline)
        if let cached = attributes[style] { return cached }
        var result: [NSAttributedString.Key:Any] = [.font:cell.bold ? boldFont : font,.foregroundColor:color(cell.fg)]
        if cell.underline { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if attributes.count >= 512 { attributes.removeAll(keepingCapacity:true) }
        attributes[style] = result
        return result
    }
    override func draw(_ dirtyRect: NSRect) {
        // AppKit may supply a dirty rect extending beyond this NSView's bounds.
        // Never paint over the sibling toolbar, session tabs or status header.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect:bounds).addClip()
        defer {
            if dragActive {
                accentColor.setStroke()
                let border = NSBezierPath(rect:bounds.insetBy(dx:2,dy:2)); border.lineWidth = 3; border.stroke()
                (L("松开以上传文件") as NSString).draw(at:NSPoint(x:20,y:20),withAttributes:[.font:NSFont.systemFont(ofSize:16),.foregroundColor:accentColor,.backgroundColor:color(0x12151c)])
            }
        }
        color(0x12151c).setFill(); dirtyRect.intersection(bounds).fill()
        for (row,cells) in renderedRows.enumerated() {
            let y = CGFloat(row)*lineHeight
            guard needsToDraw(NSRect(x:0,y:y,width:bounds.width,height:lineHeight)) else { continue }
            for cell in cells {
                let x = CGFloat(cell.col)*characterWidth
                if cell.bg != 0x12151c {
                    color(cell.bg).setFill()
                    NSRect(x:x,y:y,width:characterWidth * (cell.wide ? 2 : 1),height:lineHeight).fill()
                }
                if let range = selectionRange {
                    let start = row * max(1,snapshot["cols"] as? Int ?? 1) + cell.col
                    if range.overlaps(start..<(start + (cell.wide ? 2 : 1))) {
                        NSColor.selectedTextBackgroundColor.setFill()
                        NSRect(x:x,y:y,width:characterWidth * (cell.wide ? 2 : 1),height:lineHeight).fill()
                    }
                }
                if !cell.text.isEmpty && (cell.text != " " || cell.underline) {
                    (cell.text as NSString).draw(at:NSPoint(x:x,y:y),withAttributes:textAttributes(cell))
                }
            }
        }
        if snapshot["hideCursor"] as? Bool != true, let cursor = snapshot["cursor"] as? [Int], cursor.count == 2 {
            accentColor.setStroke(); NSBezierPath(rect:NSRect(x:CGFloat(cursor[1])*characterWidth,y:CGFloat(cursor[0])*lineHeight,width:characterWidth,height:lineHeight)).stroke()
            if marked.length > 0 { marked.draw(at:NSPoint(x:CGFloat(cursor[1])*characterWidth,y:CGFloat(cursor[0])*lineHeight)) }
        }
    }
    @objc func copy(_ sender: Any?) {
        guard let range = selectionRange else { return }
        let cols = max(1,snapshot["cols"] as? Int ?? 1)
        var lines: [String] = []
        for row in (range.lowerBound / cols)...min((range.upperBound - 1) / cols,renderedRows.count - 1) {
            let start = max(0,range.lowerBound - row * cols)
            let end = min(cols,range.upperBound - row * cols)
            var text = ""
            var column = start
            for cell in renderedRows[row].sorted(by: { $0.col < $1.col }) {
                let cellEnd = cell.col + (cell.wide ? 2 : 1)
                guard cell.col < end, cellEnd > start else { continue }
                if cell.col > column { text += String(repeating:" ",count:cell.col - column) }
                text += cell.text.isEmpty ? " " : cell.text
                column = cellEnd
            }
            while text.last == " " { text.removeLast() }
            lines.append(text)
        }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(lines.joined(separator:"\n"),forType:.string)
    }
    @objc func paste(_ sender: Any?) {
        guard var text = NSPasteboard.general.string(forType:.string) else { return }
        if text.contains(where: \.isNewline), UserDefaults.standard.object(forKey:"confirmPaste") as? Bool != false {
            let alert = NSAlert()
            alert.messageText = L("粘贴内容包含换行，可能直接执行命令")
            alert.informativeText = String(text.prefix(400)) + (text.count > 400 ? "…" : "")
            alert.addButton(withTitle:L("取消"))
            alert.addButton(withTitle:L("粘贴"))
            if text.last?.isNewline == true { alert.addButton(withTitle:L("移除末尾换行并粘贴")) }
            switch alert.runModal() {
            case .alertSecondButtonReturn: break
            case .alertThirdButtonReturn: while text.last?.isNewline == true { text.removeLast() }
            default: return
            }
        }
        if !text.isEmpty { input(text,false,true) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with:event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": copy(nil); return true
        case "v": paste(nil); return true
        default: return super.performKeyEquivalent(with:event)
        }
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
        if marked.length > 0 { invalidateCursor() }
        marked = NSAttributedString(string:""); input(text,false,false)
    }
    override func doCommand(by selector: Selector) { }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString) ?? NSAttributedString(string:string as? String ?? "",attributes:[.font:font,.foregroundColor:accentColor]); invalidateCursor()
    }
    func unmarkText() { marked = NSAttributedString(string:""); invalidateCursor() }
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
