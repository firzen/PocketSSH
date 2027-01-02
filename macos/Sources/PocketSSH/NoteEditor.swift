import SwiftUI
import WebKit
import UniformTypeIdentifiers

enum NoteMode: String, CaseIterable {
    case live, source
    var title: String {
        switch self {
        case .live: return L("实时编辑")
        case .source: return L("源码")
        }
    }
}

@MainActor final class NoteEditor: NSObject, ObservableObject {
    fileprivate final class Images: NSObject, WKURLSchemeHandler {
        var store:AttachmentStore?
        private var loads = [ObjectIdentifier:Task<Void,Never>]()
        func webView(_ webView:WKWebView,start task:WKURLSchemeTask) {
            let token = ObjectIdentifier(task)
            loads[token] = Task { @MainActor [weak self] in
                guard let self,let store = self.store else { task.didFailWithError(AttachmentStore.invalid); return }
                defer { self.loads[token] = nil }
                do {
                    guard let url = task.request.url,let id = url.host else { throw AttachmentStore.invalid }
                    try await store.ensureCached(id)
                    guard !Task.isCancelled else { return }
                    let data = try store.read(id)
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
        weak var page: Page?
        func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String:Any],
                  let type = body["type"] as? String else { return }
            page?.receive(type,body["value"])
        }
    }
    // A page is claimed exactly once. While waiting it has no document,
    // attachment store, selection, or reference to a workspace.
    @MainActor fileprivate final class Page: NSObject, WKNavigationDelegate {
        let web: WKWebView
        let page: URL?
        let images = Images()
        weak var owner: NoteEditor?
        var prepared = false
        var failed = false {
            didSet { if failed { owner?.ready = false; owner?.failed = true } }
        }
        init(bundle:Bundle) {
            page = bundle.url(forResource:"index",withExtension:"html",subdirectory:"Editor")
            let config = WKWebViewConfiguration()
            config.setURLSchemeHandler(images,forURLScheme:"attachment")
            config.websiteDataStore = .nonPersistent()
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            if AppPreferences.shared.isLight {
                config.userContentController.addUserScript(WKUserScript(
                    source:"document.documentElement.classList.add('light')",
                    injectionTime:.atDocumentStart,forMainFrameOnly:true))
            }
            let receiver = Receiver()
            config.userContentController.add(receiver,name:"note")
            web = WKWebView(frame:.zero,configuration:config)
            super.init()
            receiver.page = self
            web.navigationDelegate = self
            web.underPageBackgroundColor = NSColor(Chrome.terminal)
            load()
        }
        func load() {
            failed = false
            prepared = false
            guard let page else { failed = true; return }
            web.loadFileURL(page,allowingReadAccessTo:page.deletingLastPathComponent())
        }
        func receive(_ type:String,_ value:Any?) {
            if let owner { owner.receive(type,value); return }
            guard type == "ready" else { return }
            // WebKit queues start behind prepare even if claimed mid-call.
            web.evaluateJavaScript("window.notes.prepare()") { [weak self] _,error in
                if error != nil { self?.failed = true }
            }
            prepared = true
        }
        func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
            decisionHandler(action.request.url == page && action.navigationType == .other ? .allow : .cancel)
        }
        func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { failed = true }
        func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { failed = true }
        func webViewWebContentProcessDidTerminate(_ webView:WKWebView) { failed = true }
        func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
            webView.evaluateJavaScript("typeof window.notes === 'object'") { [weak self] value,_ in
                if value as? Bool != true { self?.failed = true }
            }
        }
    }
    @MainActor final class Standby {
        private var pending: Task<Void,Never>?
        private var spare: Page?
        func schedule(_ bundle:Bundle) {
            guard spare == nil, pending == nil else { return }
            pending = Task { [weak self] in
                do { try await Task.sleep(for:.milliseconds(500)) } catch { return }
                guard let self else { return }
                self.pending = nil
                self.spare = Page(bundle:bundle)
            }
        }
        func clear() {
            pending?.cancel()
            pending = nil
            spare = nil
        }
        fileprivate func take(_ bundle:Bundle) -> Page? {
            let candidate = spare
            clear()
            schedule(bundle)
            return candidate?.failed == false ? candidate : nil
        }
    }
    let id: UUID
    let generation: UUID?
    var web: WKWebView { page.web }
    private let book: NoteBook
    private let page: Page
    private var lastOptions: NSDictionary?
    @Published var mode: NoteMode {
        didSet { UserDefaults.standard.set(mode.rawValue,forKey:"noteMode"); configure() }
    }
    @Published var imageError = ""
    @Published var tableHint = false
    @Published private(set) var ready = false
    @Published private(set) var failed = false
    @Published private(set) var presented = false
    private var pendingFrame: UUID?
    private(set) var initialFocus:Bool
    init(_ note:MarkdownNote, book:NoteBook, bundle:Bundle, initialFocus:Bool = true, standby:Standby? = nil) {
        self.initialFocus=initialFocus
        id = note.id
        self.book = book
        generation = book.generation[id]
        let preferred = NoteMode(rawValue:UserDefaults.standard.string(forKey:"noteMode") ?? "") ?? .live
        mode = preferred
        page = standby?.take(bundle) ?? Page(bundle:bundle)
        super.init()
        web.underPageBackgroundColor = NSColor(Chrome.terminal)
        page.images.store = book.attachments
        page.owner = self
        failed = page.failed
        if page.prepared {
            // Let SwiftUI attach the claimed page before rendering and focusing it.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.page.prepared else { return }
                self.receive("ready",true)
            }
        }
    }
    func load() {
        pendingFrame = nil
        presented = false
        ready = false; failed = false; lastOptions = nil
        page.load()
    }
    private func receive(_ type:String,_ value:Any?) {
        guard generation == book.generation[id],let note = book.item(id) else { return }
        switch type {
        case "ready":
            var options = configuration()
            lastOptions = options as NSDictionary
            options["text"] = note.text
            options["position"] = book.positions[id] ?? [0,0,0]
            let start = initialFocus ? "window.notes.start(options); window.notes.focus()" : "window.notes.start(options)"
            web.callAsyncJavaScript(start,arguments:["options":options],in:nil,in:.page) { [weak self] result in
                guard let self else { return }
                if case .failure = result { self.failed = true; return }
                self.ready = true
                self.configure()
                self.revealWhenDrawn()
                if self.initialFocus && self.web.window != nil { self.focus() }
            }
        case "edit":
            if let text = value as? String { book.edit(id,text:text) }
        case "position":
            if let values = value as? [Double], values.count == 3 { book.positions[id] = values }
        case "pickImage": if ready { chooseImage() }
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
                         "more":L("更多操作"),
                         "outline":L("文档大纲"),
                         "closeOutline":L("关闭大纲"),
                         "noHeadings":L("本文档没有标题"),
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
    // Keep WebKit mounted and drawing behind the matching paper until
    // it has processed the first screen update. Never capture the whole note.
    func revealWhenDrawn() {
        guard ready, !failed, !presented, pendingFrame == nil,
              web.window != nil, !web.bounds.isEmpty else { return }
        let token = UUID()
        pendingFrame = token
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        config.rect = CGRect(x:0,y:0,width:1,height:1)
        web.takeSnapshot(with:config) { [weak self] _,_ in
            guard let self, self.pendingFrame == token else { return }
            self.pendingFrame = nil
            if self.ready && !self.failed { self.presented = true }
        }
    }
    func configure() {
        guard ready else { return }
        let options = configuration()
        guard lastOptions?.isEqual(to:options) != true else { return }
        web.underPageBackgroundColor = NSColor(Chrome.terminal)
        lastOptions = options as NSDictionary
        web.callAsyncJavaScript("window.notes.configure(options)",arguments:["options":options],in:nil,in:.page,completionHandler:nil)
    }
    func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png,.jpeg,.gif,.webP]
        panel.allowsMultipleSelection = true
        #if WORKSPACE_BASELINE
        let response = NotePanelBaseline.run(panel)
        #else
        let response = panel.runModal()
        #endif
        guard response == .OK else { return }
        for file in panel.urls {
            do {
                guard let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize,size <= AttachmentStore.limit else { throw AttachmentStore.badImage }
                insertImage(try Data(contentsOf:file))
            } catch { imageError = error.localizedDescription }
        }
    }
    func insertImage(_ data:Data) {
        guard ready,generation == book.generation[id],book.item(id) != nil else { return }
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
        web.evaluateJavaScript("window.notes.focus(); document.activeElement.isContentEditable") { [weak self] focused,_ in
            guard focused as? Bool != true, let self, self.ready,
                  let window = self.web.window, window.firstResponder === self.web else { return }
            // A prepared page may finish before SwiftUI reveals the web view.
            self.web.evaluateJavaScript("if(document.activeElement===document.body) window.notes.focus()",completionHandler:nil)
        }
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
            #if WORKSPACE_BASELINE
            .task {
                let arguments = ProcessInfo.processInfo.arguments
                guard arguments.contains("--baseline-note-export") ||
                    arguments.contains("--baseline-note-attachment") else { return }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                if arguments.contains("--baseline-note-export") { export() }
                else { editor.chooseImage() }
            }
            #endif
            Divider()
            ZStack {
                MarkdownWebView(editor:editor)
                    .allowsHitTesting(editor.presented && !editor.failed)
                    .task(id:editor.ready) {
                        // A background tab may finish loading before it has a window.
                        guard editor.ready && !editor.presented else { return }
                        while editor.web.window == nil || editor.web.bounds.isEmpty {
                            do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
                        }
                        if !Task.isCancelled { editor.revealWhenDrawn() }
                    }
                    .alert(editor.imageError,isPresented:Binding(get:{ !editor.imageError.isEmpty },set:{ if !$0 { editor.imageError = "" } })) {
                        Button(L("确定")) {}
                    }
                    .alert(L("请将光标放在可编辑的表格单元格中"),isPresented:$editor.tableHint) {
                        Button(L("确定")) {}
                    }
                if !editor.presented || editor.failed {
                    Chrome.terminal
                }
                if editor.failed {
                    VStack { Text(L("编辑器加载失败")); Button(L("重试")) { editor.load() }; Button(L("导出 Markdown…"),action:export) }
                } else if !editor.presented { DelayedProgress() }
            }
            .background(Chrome.terminal)
            .transaction { $0.animation = nil }
            if !book.error.isEmpty {
                HStack { Text(book.error).foregroundStyle(.orange); Button(L("重试")) { book.save() }; Button(L("导出 Markdown…"),action:export) }.padding(8)
            }
        }.background(Chrome.background)
    }
}
