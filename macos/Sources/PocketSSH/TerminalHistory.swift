import SwiftUI

struct TerminalHistory: View {
    @ObservedObject var session: SessionModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var query = ""
    @State private var matches: [NSRange] = []
    @State private var position = 0
    @State private var loading = true
    @State private var fallback = false
    @State private var attempt = 0
    @FocusState private var focused: Bool

    private func search() {
        position = 0
        matches = []
        guard !query.isEmpty else { return }
        let source = text as NSString
        var start = 0
        var found: [NSRange] = []
        while start < source.length {
            let hit = source.range(of:query,options:.caseInsensitive,range:NSRange(location:start,length:source.length-start))
            guard hit.location != NSNotFound, hit.length > 0 else { break }
            found.append(hit)
            start = NSMaxRange(hit)
        }
        matches = found
    }
    private func move(_ step: Int) {
        guard !matches.isEmpty else { return }
        position = (position + step + matches.count) % matches.count
    }
    var body: some View {
        VStack(spacing:12) {
            HStack {
                Text(session.title).font(.headline)
                Text(L("终端历史快照")).foregroundStyle(.secondary)
                Spacer()
                Button(L("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                TextField(L("搜索终端内容"),text:$query).focused($focused)
                    .onSubmit { move(1) }.onChange(of:query) { search() }
                Text("\(matches.isEmpty ? 0 : position + 1) / \(matches.count)").monospacedDigit()
                Button { move(-1) } label: { Image(systemName:"chevron.up") }
                    .keyboardShortcut("g",modifiers:[.command,.shift]).help(L("上一个匹配项"))
                Button { move(1) } label: { Image(systemName:"chevron.down") }
                    .keyboardShortcut("g").help(L("下一个匹配项"))
            }
            if fallback {
                HStack {
                    Text(L("历史记录读取失败，当前仅显示屏幕内容")).foregroundStyle(.orange)
                    Spacer()
                    Button(L("重试")) { loading = true; attempt += 1 }.disabled(loading)
                }
            }
            HistoryText(text:text,hit:matches.indices.contains(position) ? matches[position] : nil)
                .overlay { if loading { DelayedProgress() } }
        }.padding(16).frame(width:720,height:460)
        .task(id:attempt) {
            focused = true
            let id = session.handle
            let lines = await Task.detached {
                (try? Core.call(["op":"history","id":id]))?["lines"] as? [String]
            }.value
            guard !Task.isCancelled else { return }
            fallback = lines == nil
            text = lines?.joined(separator:"\n") ?? session.snapshot["text"] as? String ?? ""
            loading = false
            search()
        }
    }
}

private struct HistoryText: NSViewRepresentable {
    let text: String
    let hit: NSRange?
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.isEditable = false
        view.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        view.textContainerInset = NSSize(width:8,height:8)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text {
            view.string = text
            view.scrollToEndOfDocument(nil)
        }
        view.layoutManager?.removeTemporaryAttribute(.backgroundColor,forCharacterRange:NSRange(location:0,length:view.string.utf16.count))
        if let hit {
            view.layoutManager?.addTemporaryAttribute(.backgroundColor,value:NSColor.systemOrange.withAlphaComponent(0.55),forCharacterRange:hit)
            view.scrollRangeToVisible(hit)
        }
    }
}
