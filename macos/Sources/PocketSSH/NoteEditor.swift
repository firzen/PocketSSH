import SwiftUI
import WebKit
import UniformTypeIdentifiers

enum NoteMode: String, CaseIterable {
    case live, source, split, read
    var title: String {
        switch self {
        case .live: return L("实时编辑")
        case .source: return L("源码")
        case .split: return L("分栏")
        case .read: return L("阅读")
        }
    }
}

@MainActor final class NoteEditor: NSObject, ObservableObject, WKNavigationDelegate {
    private final class Images: NSObject, WKURLSchemeHandler {
        let store:AttachmentStore
        init(_ store:AttachmentStore) { self.store = store }
        private var loads = [ObjectIdentifier:Task<Void,Never>]()
        func webView(_ webView:WKWebView,start task:WKURLSchemeTask) {
            let token = ObjectIdentifier(task)
            loads[token] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.loads[token] = nil }
                do {
                    guard let url = task.request.url,let id = url.host else { throw AttachmentStore.invalid }
                    try await self.store.ensureCached(id)
                    guard !Task.isCancelled else { return }
                    let data = try self.store.read(id)
                    let mime = try AttachmentStore.imageType(data).preferredMIMEType
                    task.didReceive(URLResponse(url:url,mimeType:mime,expectedContentLength:data.count,textEncodingName:nil))
                    task.didReceive(data)
                    task.didFinish()
                } catch { if !Task.isCancelled { task.didFailWithError(error) } }
            }
        }
        func webView(_ webView:WKWebView,stop task:WKURLSchemeTask) {
            loads.removeValue(forKey:ObjectIdentifier(task))?.cancel()
        }
    }
    private final class Receiver: NSObject, WKScriptMessageHandler {
        weak var owner: NoteEditor?
        func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String:Any],
                  let type = body["type"] as? String else { return }
            owner?.receive(type,body["value"])
        }
    }
    let id: UUID
    let generation: UUID?
    let web: WKWebView
    private let book: NoteBook
    private let page: URL?
    private var lastOptions: NSDictionary?
    @Published var mode: NoteMode {
        didSet { UserDefaults.standard.set(mode.rawValue,forKey:"noteMode"); configure() }
    }
    @Published var imageError = ""
    @Published var tableHint = false
    @Published private(set) var ready = false
    @Published private(set) var failed = false
    private(set) var initialFocus:Bool
    init(_ note:MarkdownNote, book:NoteBook, bundle:Bundle, initialFocus:Bool = true) {
        self.initialFocus=initialFocus
        id = note.id
        self.book = book
        generation = book.generation[id]
        let preferred = NoteMode(rawValue:UserDefaults.standard.string(forKey:"noteMode") ?? "") ?? .live
        mode = note.text.isEmpty && preferred == .read ? .live : preferred
        page = bundle.url(forResource:"index",withExtension:"html",subdirectory:"Editor")
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(Images(book.attachments),forURLScheme:"attachment")
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let receiver = Receiver()
        config.userContentController.add(receiver,name:"note")
        web = WKWebView(frame:.zero,configuration:config)
        super.init()
        receiver.owner = self
        web.navigationDelegate = self
        web.underPageBackgroundColor = NSColor(Chrome.background)
        load()
    }
    func load() {
        ready = false; failed = false; lastOptions = nil
        guard let page else { failed = true; return }
        web.loadFileURL(page,allowingReadAccessTo:page.deletingLastPathComponent())
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
        decisionHandler(action.request.url == page && action.navigationType == .other ? .allow : .cancel)
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { failed = true }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { failed = true }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) { ready = false; failed = true }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
        webView.evaluateJavaScript("typeof window.notes === 'object'") { [weak self] value,_ in
            if value as? Bool != true { self?.failed = true }
        }
    }
    private func receive(_ type:String,_ value:Any?) {
        guard generation == book.generation[id],let note = book.item(id) else { return }
        switch type {
        case "ready":
            var options = configuration()
            lastOptions = options as NSDictionary
            options["text"] = note.text
            options["position"] = book.positions[id] ?? [0,0,0]
            web.callAsyncJavaScript("window.notes.start(options)",arguments:["options":options],in:nil,in:.page) { [weak self] result in
                guard let self else { return }
                if case .failure = result { self.failed = true; return }
                self.ready = true
                self.configure()
                if self.initialFocus && self.web.window != nil { self.focus() }
            }
        case "edit":
            if let text = value as? String { book.edit(id,text:text) }
        case "position":
            if let values = value as? [Double], values.count == 3 { book.positions[id] = values }
        case "pickImage": if ready && mode != .read { chooseImage() }
        case "image":
            if let encoded = value as? String,let data = Data(base64Encoded:encoded) { insertImage(data) }
            else { imageError = AttachmentStore.badImage.localizedDescription }
        case "imageError": imageError = AttachmentStore.badImage.localizedDescription
        case "tableError": tableHint = true
        case "save": book.save()
        case "copy":
            if let text = value as? String { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text,forType:.string) }
        case "link":
            if let text = value as? String,let url = URL(string:text),["http","https"].contains(url.scheme?.lowercased() ?? ""),url.host != nil {
                NSWorkspace.shared.open(url)
            }
        default: break
        }
    }
    private func configuration() -> [String:Any] {
        let p = AppPreferences.shared
        let phrases = ["Find":"查找","Replace":"替换","next":"下一个","previous":"上一个","all":"全部","match case":"区分大小写","regexp":"正则表达式","by word":"全字匹配","replace":"替换","replace all":"全部替换","close":"关闭","Go to line":"转到行"]
        return ["mode":mode.rawValue,"light":p.isLight,"size":p.interfaceSize,"font":p.terminalFont,
                "labels":["image":L("图片"),"load":L("加载网络图片"),"copy":L("复制"),"copied":L("已复制"),"placeholder":L("开始编写 Markdown…"),
                         "undo":L("撤销"),
                         "redo":L("重做"),
                         "clear":L("清除格式"),
                         "heading":L("标题"),
                         "paragraph":L("正文"),
                         "bold":L("粗体"),
                         "italic":L("斜体"),
                         "strike":L("删除线"),
                         "inline":L("行内代码"),
                         "list":L("无序列表"),
                         "ordered":L("有序列表"),
                         "task":L("任务列表"),
                         "pickImage":L("插入图片"),
                         "table":L("插入表格"),
                         "align":L("对齐表格"),
                         "quote":L("引用"),
                         "code":L("代码块"),
                         "rule":L("分隔线"),
                         "find":L("查找和替换"),
                         "save":L("保存"),
                         "select":L("选择整张表格"),
                         "row":L("选择整行"),
                         "col":L("选择整列"),
                         "addRow":L("下方插入行"),
                         "addCol":L("右侧插入列"),
                         "delRow":L("删除当前行"),
                         "delCol":L("删除当前列"),
                         "fit":L("适应页面宽度"),
                         "remove":L("删除表格"),
                         "link":L("链接")],
                "phrases":Localization.usesChinese(Localization.preferredLanguages) ? phrases : [:]]
    }
    func configure() {
        guard ready else { return }
        let options = configuration()
        guard lastOptions?.isEqual(to:options) != true else { return }
        lastOptions = options as NSDictionary
        web.callAsyncJavaScript("window.notes.configure(options)",arguments:["options":options],in:nil,in:.page,completionHandler:nil)
    }
    func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png,.jpeg,.gif,.webP]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for file in panel.urls {
            do {
                guard let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize,size <= AttachmentStore.limit else { throw AttachmentStore.badImage }
                insertImage(try Data(contentsOf:file))
            } catch { imageError = error.localizedDescription }
        }
    }
    func insertImage(_ data:Data) {
        guard ready,mode != .read,generation == book.generation[id],book.item(id) != nil else { return }
        do {
            _ = try AttachmentStore.imageType(data)
            let ref = try book.attachments.add(data)
            web.callAsyncJavaScript("window.notes.image(ref)",arguments:["ref":ref],in:nil,in:.page) { [weak self] result in
                if case .failure(let error) = result { self?.imageError = error.localizedDescription }
            }
        } catch { imageError = error.localizedDescription }
    }
    func command(_ id:String) {
        guard ready else { return }
        web.callAsyncJavaScript("window.notes.command(id)",arguments:["id":id],in:nil,in:.page,completionHandler:nil)
    }
    func focus() {
        initialFocus=true
        guard ready,let window = web.window else { return }
        window.makeFirstResponder(web)
        web.evaluateJavaScript("window.notes.focus()",completionHandler:nil)
    }
    func flush(_ done:@escaping(Bool)->Void) {
        guard ready else { done(book.save()); return }
        web.evaluateJavaScript("window.notes.snapshot()") { [weak self] value,_ in
            guard let self,let snapshot = value as? [String:Any],let text = snapshot["text"] as? String,self.generation == self.book.generation[self.id] else { done(false); return }
            self.book.positions[self.id] = snapshot["position"] as? [Double]
            self.book.edit(self.id,text:text)
            done(self.book.save())
        }
    }
}

private struct MarkdownWebView: NSViewRepresentable {
    let editor:NoteEditor
    func makeNSView(context:Context) -> WKWebView {
        if editor.initialFocus { DispatchQueue.main.async { editor.focus() } }
        return editor.web
    }
    func updateNSView(_ view:WKWebView, context:Context) { editor.configure() }
}

struct NotePanel: View {
    @ObservedObject var editor: NoteEditor
    @ObservedObject var book: NoteBook
    @ObservedObject private var prefs = AppPreferences.shared
    let note: MarkdownNote
    let rename: () -> Void
    let export: () -> Void
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Image(systemName:"note.text").foregroundStyle(Chrome.mint)
                Button(action:rename) { Text(note.title).lineLimit(1).font(.system(size:14+prefs.interfaceSize,weight:.semibold)) }
                    .buttonStyle(.plain).help(L("重命名"))
                Spacer(minLength:0)
                Picker("",selection:$editor.mode) {
                    ForEach(NoteMode.allCases,id:\.self) { Text($0.title).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Menu {
                    Button(L("保存")) { book.save() }.keyboardShortcut("s")
                    Button(L("导出 Markdown…"),action:export)
                } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }.padding(.horizontal,18).frame(height:46)
            Divider()
            ZStack {
                MarkdownWebView(editor:editor).opacity(editor.ready && !editor.failed ? 1 : 0)
                    .alert(editor.imageError,isPresented:Binding(get:{ !editor.imageError.isEmpty },set:{ if !$0 { editor.imageError = "" } })) {
                        Button(L("确定")) {}
                    }
                    .alert(L("请将光标放在可编辑的表格单元格中"),isPresented:$editor.tableHint) {
                        Button(L("确定")) {}
                    }
                if editor.failed {
                    VStack { Text(L("编辑器加载失败")); Button(L("重试")) { editor.load() }; Button(L("导出 Markdown…"),action:export) }
                } else if !editor.ready { DelayedProgress() }
            }
            if !book.error.isEmpty {
                HStack { Text(book.error).foregroundStyle(.orange); Button(L("重试")) { book.save() }; Button(L("导出 Markdown…"),action:export) }.padding(8)
            }
        }.background(Chrome.background)
    }
}
