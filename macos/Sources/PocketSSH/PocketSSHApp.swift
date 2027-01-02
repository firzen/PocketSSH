import SwiftUI
import AppKit
import CryptoKit
import CoreText

@MainActor final class SessionModel: ObservableObject, Identifiable {
    let id = UUID(); let host: Host; let handle: UInt64
    @Published var nickname = ""
    var title: String { nickname.isEmpty ? host.name : nickname }
    var active: Bool { !closed && snapshot["ended"] as? Bool != true }
    @Published var snapshot: [String:Any] = [:]
    @Published var status = "连接中"
    @Published var focusRequest = UUID()
    @Published var uploadFiles: [URL] = []
    @Published var uploadSheet = false
    @Published var uploadBusy = false
    @Published var uploadMessage = ""
    @Published var uploadProgress = 0.0
    var uploadDirectory = ""
    var uploadCancelled = false
    var zmodemPrompt: UInt64 = 0
    @Published var zmodemDismissed: UInt64 = 0
    var revision: UInt64 = 0
    var trustShown = false
    var closed = false
    init(host: Host, handle: UInt64) { self.host = host; self.handle = handle }
    func send(_ text: String, key: Bool = false, paste: Bool = false) {
        do { _ = try Core.call(["op":"input","id":handle,"text":text,"key":key,"paste":paste]) }
        catch { status = error.localizedDescription }
    }
    func resize(_ rows: Int, _ cols: Int) { _ = try? Core.call(["op":"resize","id":handle,"rows":rows,"cols":cols]) }
    func disconnect() { _ = try? Core.call(["op":"close","id":handle]); closed = true; status = "已断开" }
}
@MainActor final class WorkspaceModel: ObservableObject {
    static let shared = WorkspaceModel()
    @Published var hosts: [Host] = []
    @Published var tabs: [SessionModel] = []
    @Published var postgresTabs: [PostgresSession] = []
    @Published var selected: UUID?
    @Published var message = ""
    @Published var failedConnection: Host?
    var trusted: [String:String] = [:]
    var loaded = false
    var storageReady = true
    var zmodemPicker = false
    func load() {
        guard !loaded else { return }; loaded = true
        do {
            if let data = try Vault.read("hosts.v1") { hosts = try JSONDecoder().decode([Host].self,from:data) }
            if let data = try Vault.read("trust.v1") { trusted = try JSONDecoder().decode([String:String].self,from:data) }
        } catch { storageReady = false;message = L("本机加密资料读取失败，禁止覆盖已有资料。") }
    }
    func persist(_ list: [Host]) throws { guard !AutoSync.shared.busy else { throw CoreFailure(message:L("同步进行中，请稍后保存主机")) }; guard storageReady else { throw CoreFailure(message:L("本机加密资料尚未成功读取，禁止覆盖已有资料")) }; try Vault.save(JSONEncoder().encode(list),account:"hosts.v1") }
    func replaceHosts(_ list: [Host]) throws {
        try persist(list)
        hosts = list
        AutoSync.shared.schedule(after:5)
    }
    func saveHost(_ host: Host, credential: Credential, remember: Bool) throws {
        var saved = host
        saved.credential = remember ? credential : nil
        var next = hosts
        if let index = next.firstIndex(where: { $0.id == host.id }) {
            saved.modified = next[index].modified
            guard next[index] != saved else { return }
            saved.modified = Date()
            next[index] = saved
        } else {
            saved.modified = Date()
            next.append(saved)
        }
        try replaceHosts(next)
    }
    func connect(_ host: Host, credential: Credential, save: Bool, remember: Bool, replacing old: SessionModel? = nil) {
        failedConnection = nil
        do {
            if save { try saveHost(host,credential:credential,remember:remember) }
            var connection = host.json
            connection.removeValue(forKey:"credential")
            connection["password"] = credential.password; connection["pem"] = credential.pem; connection["passphrase"] = credential.passphrase
            connection["trusted"] = trusted["\(host.address):\(host.port)"] ?? ""
            let response = try Core.call(["op":"connect","connection":connection])
            guard let handle = response["id"] as? UInt64 else { throw CoreFailure(message:L("无法创建 SSH 会话")) }
            var current = host
            current.credential = nil
            let session = SessionModel(host:current,handle:handle)
            if let old, let index = tabs.firstIndex(where: { $0.id == old.id }) {
                session.nickname = old.nickname
                old.disconnect()
                tabs[index] = session
            } else { tabs.append(session) }
            selected = session.id
        } catch {
            var retryHost = host; retryHost.credential = nil
            failedConnection = retryHost
            message = error.localizedDescription
        }
    }
    func focusSelected() { tabs.first(where: { $0.id == selected })?.focusRequest = UUID() }
    func observeChanges() async {
        var generation: UInt64 = 0
        await poll()
        while !Task.isCancelled {
            let after = generation
            do {
                let update = try await Task.detached(priority:.userInitiated) {
                    try Core.call(["op":"wait_changes","after":after,"timeout_ms":250])
                }.value
                guard !Task.isCancelled else { return }
                generation = update["generation"] as? UInt64 ?? after
                if generation != after {
                    await poll()
                    // Coalesce bursts to at most one update per display interval.
                    try await Task.sleep(nanoseconds:16_000_000)
                }
            } catch {
                if Task.isCancelled { return }
                message = L("终端更新失败：") + error.localizedDescription
                return
            }
        }
    }
    func poll() async {
        let requests = tabs.filter { !$0.closed }.map { ($0.handle,$0.revision) }
        let updates = await Task.detached(priority:.userInitiated) {
            requests.map { handle,revision -> (UInt64,Result<[String:Any],Error>) in
                (handle,Result { try Core.call(["op":"frame","id":handle,"revision":revision]) })
            }
        }.value
        guard !Task.isCancelled else { return }
        for (handle,result) in updates {
            guard let tab = tabs.first(where: { $0.handle == handle && !$0.closed }) else { continue }
            do {
                let frame = try result.get()
                if let revision = frame["revision"] as? UInt64, revision < tab.revision { continue }
                if frame["unchanged"] as? Bool == true { continue }
                let wasConnected = tab.status == "已连接"
                tab.snapshot = frame; tab.revision = frame["revision"] as? UInt64 ?? 0; tab.status = frame["status"] as? String ?? "未连接"
                if !wasConnected && tab.status == "已连接" && tab.id == selected { focusSelected() }
                if frame["needsTrust"] as? Bool == true && !tab.trustShown {
                    tab.trustShown = true
                    let fingerprint = frame["fingerprint"] as? String ?? ""
                    let alert = NSAlert(); alert.messageText = L("验证主机指纹")
                    alert.informativeText = L("{0}:{1}\n{2}\n请通过可信渠道核对。信任后将保存此指纹，后续变化会阻止连接。" ,tab.host.address,tab.host.port,fingerprint)
                    alert.addButton(withTitle:L("信任并继续")); alert.addButton(withTitle:L("拒绝"))
                    let accepted = alert.runModal() == .alertFirstButtonReturn
                    if accepted {
                        var next = trusted; next["\(tab.host.address):\(tab.host.port)"] = fingerprint
                        do { try Vault.save(JSONEncoder().encode(next),account:"trust.v1"); trusted = next }
                        catch { _ = try? Core.call(["op":"trust","id":tab.handle,"accept":false]); message = L("指纹无法保存，已拒绝本次连接"); continue }
                    }
                    _ = try Core.call(["op":"trust","id":tab.handle,"accept":accepted])
                }
            } catch { tab.status = error.localizedDescription }
        }
        for tab in tabs where !tab.closed { offerZmodem(tab) }
    }
    func confirm(_ targets: [SessionModel], action: String) -> Bool {
        let active = targets.filter { $0.active }
        guard !active.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = action + " · " + (active.count == 1 ? active[0].title : L("{0} 个会话",active.count))
        alert.informativeText = active.contains { $0.uploadBusy || $0.zmodemActive }
            ? L("文件传输将中断。") : L("连接将断开，远端任务可能中断。")
        return SessionConfirmation.run(alert,action:action)
    }
    func close(_ tab: SessionModel) { closeTabs([tab]) }
    func closeTabs(_ targets: [SessionModel]) {
        guard confirm(targets,action:L("关闭")) else { return }
        let ids = Set(targets.map(\.id))
        if let index = tabs.firstIndex(where: { $0.id == selected }), ids.contains(tabs[index].id) {
            selected = (tabs[index...].first { !ids.contains($0.id) } ?? tabs[..<index].last { !ids.contains($0.id) })?.id
        }
        targets.forEach { $0.disconnect() }
        tabs.removeAll { ids.contains($0.id) }
        focusSelected()
    }
}
@MainActor func verifyForDisclosure(_ detail: String, action: String = L("验证并显示")) throws -> Bool {
    let alert = NSAlert()
    alert.messageText = L("验证统一加密密码")
    alert.informativeText = detail
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    field.placeholderString = L("统一加密密码")
    alert.accessoryView = field
    alert.addButton(withTitle: action)
    alert.addButton(withTitle: L("取消"))
    alert.window.initialFirstResponder = field
    defer { field.stringValue = "" }
    guard alert.runModal() == .alertFirstButtonReturn else { return false }
    try Vault.store.verifyPassword(field.stringValue)
    return true
}

struct ConnectSheet: View {
    @Environment(\.locale) private var uiLocale
    @Environment(\.dismiss) var dismiss
    @State var host: Host
    var submit: (Host,Credential,Bool,Bool) -> Void
    @FocusState private var invalidField: String?
    @State private var keyMode = false
    @State private var password = ""
    @State private var pem = ""
    @State private var passphrase = ""
    #if WORKSPACE_BASELINE
    @State private var save = false
    @State private var remember = false
    #else
    @State private var save = true
    @State private var remember = true
    #endif
    @State private var error = ""
    private func finish(connect: Bool) {
        #if WORKSPACE_BASELINE
        dismiss()
        #else
        host.address = host.address.trimmingCharacters(in:.whitespacesAndNewlines)
        host.user = host.user.trimmingCharacters(in:.whitespacesAndNewlines)
        for (invalid,field,message) in [(host.address.isEmpty,"address","请输入主机地址"),(host.user.isEmpty,"user","请输入用户名"),(!(1...65535).contains(host.port),"port","端口必须为 1–65535"),(keyMode && pem.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,"pem","请输入或导入私钥")] {
            if invalid { error = L(message); invalidField = field; return }
        }
        error = ""
        if host.name.isEmpty { host.name = host.address }
        let credential = Credential(password:keyMode ? "" : password,pem:keyMode ? pem : "",passphrase:keyMode ? passphrase : "")
        if connect { submit(host,credential,save,remember && save) }
        else {
            do { try WorkspaceModel.shared.saveHost(host,credential:credential,remember:remember) }
            catch { self.error = error.localizedDescription; return }
        }
        password = "";pem = "";passphrase = "";dismiss()
        #endif
    }
    var body: some View {
        let _ = uiLocale
        ScrollView { VStack(alignment:.leading,spacing:12) {
            SheetHeading(title:L("SSH 连接"),subtitle:L("主机与认证"),symbol:"terminal")
            FieldCaption(L("连接名称")) { TextField(L("例如：生产服务器"),text:$host.name) }
            HStack(spacing:14) {
                FieldCaption(L("主机地址")) { TextField(L("IP 或域名"),text:$host.address).focused($invalidField,equals:"address") }
                FieldCaption(L("端口")) { TextField("22",value:$host.port,format:.number).focused($invalidField,equals:"port") }.frame(width:80)
            }
            HStack(spacing:14) {
                FieldCaption(L("用户名")) { TextField(L("SSH 用户名"),text:$host.user).focused($invalidField,equals:"user") }
                FieldCaption(L("分组")) { TextField(L("未分组"),text:Binding(get:{host.group == "未分组" ? "" : host.group},set:{host.group = $0.isEmpty ? "未分组" : $0})) }
            }
            Divider().overlay(Chrome.stroke).padding(.vertical,4)
            Picker(L("认证方式"),selection:$keyMode) { Text(L("密码")).tag(false); Text(L("私钥")).tag(true) }.pickerStyle(.segmented)
            if keyMode {
                #if !WORKSPACE_BASELINE
                HStack { Spacer(); Button(L("导入私钥")) {
                    let panel = NSOpenPanel(); panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let url = panel.url {
                        do { let data = try Data(contentsOf:url); guard data.count <= 1024*1024, let text = String(data:data,encoding:.utf8) else { throw CoreFailure(message:L("请选择小于 1 MiB 的文本私钥")) }; pem = text }
                        catch { self.error = L("无法读取私钥文件") }
                    }
                }}
                #endif
                ProtectedKeyField(title: L("私钥内容"), placeholder: L("私钥内容（粘贴）"), value: $pem, multiline: true)
                    .focused($invalidField, equals: "pem")
                ProtectedKeyField(title: L("私钥口令（可留空）"), placeholder: "", value: $passphrase)
            } else {
                FieldCaption(L("认证密码")) {
                    ProtectedCredentialInput(title: L("SSH 密码"), placeholder: L("SSH 密码"), value: $password)
                }
            }
            Toggle(L("保存主机"),isOn:$save)
            Toggle(L("在本机加密保存凭据"),isOn:$remember).disabled(!save)
            if !error.isEmpty { Text(Localization.message(error)).foregroundStyle(.red) }
            HStack { Button(L("取消")) { dismiss() }.buttonStyle(AccentButton(primary:false)); Spacer()
                Button(L("保存")) { finish(connect:false) }.disabled(!save)
                Button(L("连接")) {
                finish(connect:true)
            }.buttonStyle(AccentButton()).keyboardShortcut(.defaultAction) }
        }.textFieldStyle(.roundedBorder).padding(28).frame(width:490).background(Chrome.panel)
        }.frame(width:490).frame(maxHeight:700)
        .onAppear { if let credential = host.credential { password = credential.password; pem = credential.pem; passphrase = credential.passphrase; keyMode = !pem.isEmpty; remember = true } }
        .onDisappear { password = "";pem = "";passphrase = "" }
    }
}
struct SessionPanel: View {
    @AppStorage("compactUI") private var compact = false
    @Environment(\.locale) private var uiLocale
    @ObservedObject private var prefs = AppPreferences.shared
    @ObservedObject var session: SessionModel
    var reconnect: () -> Void
    var body: some View {
        let _ = uiLocale
        VStack(spacing:0) {
            HStack(spacing:8) {
                Text("\(session.host.user)@\(session.host.address) · SSH · \(session.host.port)")
                    .font(.system(size:13 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                if session.closed || session.snapshot["ended"] as? Bool == true {
                    SessionStatusMark(session:session)
                    Button(L("重新连接"),action:reconnect).buttonStyle(.plain).foregroundStyle(Chrome.mint)
                } else {
                    Button {
                        let picker = NSOpenPanel()
                        picker.allowsMultipleSelection = true
                        picker.canChooseDirectories = false
                        if picker.runModal() == .OK { _ = session.acceptFiles(picker.urls) }
                    } label: { Image(systemName:"arrow.up.doc") }
                    .buttonStyle(.plain).help(L("上传文件")).accessibilityLabel(L("上传文件"))
                    .disabled(session.status != "已连接" || session.uploadBusy || session.zmodemActive)
                    Menu {
                        Text(Localization.message(session.status))
                        Divider()
                        Button(L("断开")) {
                            if WorkspaceModel.shared.confirm([session],action:L("断开")) { session.disconnect() }
                        }
                        Button(L("重新连接"),action:reconnect)
                        Divider()
                        ForEach([("Esc","\u{1b}"),("Tab","\t"),("Ctrl-C","\u{3}"),("Ctrl-A, D","\u{1}d")],id:\.0) { item in
                            Button(item.0) { session.send(item.1) }
                        }
                    } label: { Image(systemName:"ellipsis").foregroundStyle(Chrome.secondary) }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L("会话操作"))
                }
            }.padding(.horizontal,18).frame(height:compact ? 32 : 38).background(Chrome.sidebar)
            Chrome.stroke.frame(height:1)
            if !session.closed && session.snapshot["ended"] as? Bool == true && session.status != "已断开" {
                HStack(alignment:.top,spacing:8) {
                    Image(systemName:"exclamationmark.triangle")
                    Text(Localization.message(session.status)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                }.font(.callout).foregroundStyle(Chrome.primary).padding(12).background(Chrome.panel)
            }
            TerminalView(acceptsFiles:session.status == "已连接" && !session.uploadBusy && !session.uploadSheet && !session.zmodemActive,filesDropped:{ session.acceptFiles($0) },frame:session.snapshot,focusRequest:session.focusRequest,input:{ session.send($0,key:$1,paste:$2) },resize:{ session.resize($0,$1) },scroll:{ _ = try? Core.call(["op":"scroll","id":session.handle,"lines":$0]) })
                .padding(.horizontal,18).padding(.vertical,compact ? 6 : 10).background(Chrome.terminal)
            ZmodemStatus(session:session)
            if !session.uploadMessage.isEmpty {
                HStack {
                    Text(Localization.message(session.uploadMessage)).font(.caption).textSelection(.enabled).help(Localization.message(session.uploadMessage))
                    if session.uploadBusy {
                        ProgressView(value:session.uploadProgress).frame(width:120)
                        Button(L("取消上传")) { session.cancelUpload() }
                    } else { Button(L("关闭")) { session.uploadMessage = "" } }
                    Spacer()
                }.padding(.horizontal,8)
            }

        }
        .sheet(isPresented:$session.uploadSheet) { UploadSheet(session:session) }
    }
}
struct SyncSheet: View {
    @Environment(\.locale) private var uiLocale
    @ObservedObject var workspace: WorkspaceModel
    #if WORKSPACE_BASELINE
    @State private var config = S3Settings(endpoint:"https://storage.example.invalid/demo",region:"auto")
    #else
    @State private var config = S3Settings()
    #endif
    @Binding var password: String
    @Binding var confirm: String
    var rememberPassword: Bool
    @State private var showRebuild = false
    @State private var rebuildReason = ""
    @State private var busy = false
    @State private var testing = false
    @State private var status = ""
    func run(test: Bool, rebuild: Bool = false) {
        #if !WORKSPACE_BASELINE
        guard !busy else { return }
        if !test && (password.count < 6 || password != confirm) { status = L("请输入至少 6 个字符的加密密码，并确认两次一致"); return }
        testing = test; busy = true
        Task {
            do {
                try await AutoSync.shared.perform(config:config,password:password,remember:rememberPassword,
                                                  test:test,rebuild:rebuild)
                if !test, let data = try Vault.read("hosts.v1") {
                    workspace.hosts = try JSONDecoder().decode([Host].self,from:data)
                }
                status = test ? L("连接成功；上传权限将在同步时验证。") : L("工作区同步完成，启动、修改和退出时自动同步。")

            } catch {
                status = error.localizedDescription
                if !test && !rebuild, let failure=error as? CoreFailure, failure.rebuildSuggested {
                    rebuildReason=failure.message;showRebuild=true
                }
            }
            busy = false
        }
        #endif
    }
    private func actionLabel(_ title:String,loading:Bool) -> some View {
        Text(title)
            .padding(.horizontal,20)
            .overlay(alignment:.leading) {
                if loading { DelayedProgress().controlSize(.small).frame(width:14,height:14) }
            }
            .fixedSize()
    }
    var body: some View {
        let _ = uiLocale
        VStack(spacing:0) {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Label(L("加密同步"),systemImage:"arrow.triangle.2.circlepath").font(.system(size:14,weight:.semibold))
                Spacer()
                Button(L("使用 Cloudflare R2")) {
                    config.region = "auto"
                    status = L("R2 地址：https://<账户 ID>.r2.cloudflarestorage.com/<桶名>。使用仅限该私有桶的对象读写密钥。")
                }.disabled(busy)
            }
            Text(L("R2 / 七牛 / S3 · 使用包含 Bucket 的 HTTPS API 地址")).font(.system(size:11)).foregroundStyle(Chrome.secondary)
            SyncField(L("S3 服务地址")) { TextField(L("包含 Bucket 的 HTTPS Endpoint"),text:$config.endpoint) }
            HStack(spacing:10) {
                SyncField("Region") {TextField(L("存储区域"),text:$config.region)}
                SyncField(L("目录前缀")) {TextField("PocketSSH",text:$config.prefix)}
            }
            ProtectedKeyField(title: "Access Key", placeholder: L("访问密钥 ID"), value: $config.accessKey)
            ProtectedKeyField(title: "Secret Key", placeholder: L("访问密钥"), value: $config.secretKey)
            DisclosureGroup(L("高级设置")) { TextField(L("Bucket（无法识别地址时填写，路径式访问）"),text:$config.bucket) }
            if !status.isEmpty {
                Text(Localization.message(status)).font(.caption).foregroundStyle(Chrome.secondary).textSelection(.enabled)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
        }.textFieldStyle(.roundedBorder).padding(.horizontal,16).padding(.vertical,10).frame(maxWidth:.infinity,alignment:.leading).disabled(busy)
        Divider()

            HStack {
                Spacer()
                Button { run(test:true) } label: { actionLabel(L("测试连接"),loading:busy && testing) }
                    .buttonStyle(.bordered).disabled(busy)
                Button { run(test:false) } label: { actionLabel(L("立即同步"),loading:busy && !testing) }
                    .buttonStyle(.borderedProminent).tint(Chrome.mint).disabled(busy)
            }
            .padding(.horizontal,16).padding(.vertical,10)
        }.font(.system(size:12)).controlSize(.small).frame(maxWidth:.infinity).background(Chrome.panel,in:RoundedRectangle(cornerRadius:10))
        .interactiveDismissDisabled(busy)
        #if WORKSPACE_BASELINE
        .task {
            guard CommandLine.arguments.contains("--baseline-sync-rebuild") else { return }
            try? await Task.sleep(for:.milliseconds(400))
            guard !Task.isCancelled else { return }
            rebuildReason = "合成状态：云端同步格式版本不匹配。"
            status = rebuildReason
            showRebuild = true
        }
        #else
        .onAppear { do { if let data = try Vault.read("s3.v1") { config = try JSONDecoder().decode(S3Settings.self,from:data) } } catch { status = L("无法读取本机加密配置") } }
        #endif
        .alert(L("服务器同步版本不匹配"),isPresented:$showRebuild) {
            Button(L("取消"),role:.cancel) {}
            Button(L("用本机资料重建"),role:.destructive) {run(test:false,rebuild:true)}
        } message: {Text(L("{0}\n\n目标：{1}\n目录：{2}\n本机主机：{3} 台\n将用当前本机资料及输入的密码覆盖云端加密资料。仅存在于云端的资料不会合并，当前云端文件会被替换；其他设备需要使用新版客户端和相同密码。" ,rebuildReason,config.endpoint,config.prefix,workspace.hosts.count))}
        .onDisappear { config.accessKey = ""; config.secretKey = "" }
    }
}
struct ProtectedKeyField: View {
    let title: String
    let placeholder: String
    @Binding var value: String
    var multiline = false

    var body: some View {
        SyncField(title) {
            ProtectedCredentialInput(title: title, placeholder: placeholder, value: $value, multiline: multiline)
        }
    }
}

struct ProtectedCredentialInput: View {
    let title: String
    let placeholder: String
    @Binding var value: String
    var multiline = false
    @State private var revealed = false
    @State private var copied = false
    @State private var failure = ""

    private func authorize(copy: Bool) -> Bool {
        if revealed { return true }
        do {
            return try verifyForDisclosure(
                copy ? L("验证后将 {0} 复制到剪贴板。", title) : L("验证后显示 {0}，30 秒后自动隐藏。", title),
                action: copy ? L("验证并复制") : L("验证并显示")
            )
        } catch {
            failure = L("统一加密密码不正确")
            return false
        }
    }

    private func copyKey() {
        guard authorize(copy: true), !value.isEmpty else { return }
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        guard board.setString(value, forType: .string) else {
            failure = L("复制失败")
            return
        }
        copied = true
        let revision = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            if NSPasteboard.general.changeCount == revision { NSPasteboard.general.clearContents() }
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if multiline {
                // Keep the original line breaks out of single-line password controls.
                if revealed {
                    TextEditor(text: $value)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 100)
                } else {
                    Text(value.isEmpty ? placeholder : "••••••••")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(L("粘贴")) {
                        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
                            value = text
                        }
                    }
                }
            } else if revealed {
                TextField(placeholder, text: $value)
            } else {
                SecureField(placeholder, text: $value)
            }
            Button {
                if revealed { revealed = false }
                else { revealed = authorize(copy: false) }
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
            }
            .help(revealed ? L("隐藏 {0}", title) : L("显示 {0}", title))
            .accessibilityLabel(revealed ? L("隐藏 {0}", title) : L("显示 {0}", title))
            .disabled(value.isEmpty && !revealed)
            Button(action: copyKey) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .help(copied ? L("已复制") : L("复制 {0}", title))
            .accessibilityLabel(copied ? L("已复制") : L("复制 {0}", title))
            .disabled(value.isEmpty)
        }
        .buttonStyle(.borderless)
        .task(id: revealed) {
            guard revealed else { return }
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { revealed = false }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            revealed = false
        }
        .onDisappear { revealed = false; copied = false }
        .alert(failure, isPresented: Binding(get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })) {
            Button(L("确认")) { failure = "" }
        }
    }
}

private struct SyncField<Content:View>:View {
    @Environment(\.locale) private var uiLocale
    let title:String
    @ViewBuilder let content:()->Content
    init(_ title:String,@ViewBuilder content:@escaping ()->Content) { self.title=title;self.content=content }
    var body:some View {
        let _ = uiLocale
        HStack(spacing:8) {
            Text(title).font(.system(size:11)).foregroundStyle(Chrome.secondary).frame(width:120,alignment:.leading)
            content().frame(maxWidth:.infinity)
        }.frame(minHeight:24)
    }
}

@MainActor private func quitSyncFailureAlert(_ message: String) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = L("退出同步失败")
    alert.informativeText = message + L("\n本机资料已保留。")
    alert.addButton(withTitle:L("取消退出"))
    alert.addButton(withTitle:L("仍然退出"))
    return alert
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var terminating = false
    private let quitProgress = QuitSyncProgress()
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        let notes = NoteBook.shared
        if notes.dirty && !notes.save() {
            let alert = NSAlert()
            alert.messageText = L("便签保存失败")
            alert.informativeText = notes.error
            alert.runModal()
            return .terminateCancel
        }
        guard PostgresSession.confirmClose(WorkspaceModel.shared.postgresTabs) else { return .terminateCancel }
        guard AutoSync.shared.canSyncOnExit else { return .terminateNow }
        terminating = true
        quitProgress.show()
        Task { @MainActor in
            var quit = true
            do {
                try await AutoSync.shared.automatic(reason:"退出")
            }
            catch {
                quitProgress.close()
                quit = quitSyncFailureAlert(error.localizedDescription).runModal() == .alertSecondButtonReturn
            }
            quitProgress.close()
            terminating = false
            sender.reply(toApplicationShouldTerminate:quit)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindowActions.restoreIfNeeded(hasVisibleWindows:flag)
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Bundle.main.url(forResource:"AppIcon",withExtension:"icns"), let icon = NSImage(contentsOf:url) {
            NSApplication.shared.applicationIconImage = icon
        }
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: false)
        DispatchQueue.main.async {
            if let url = Bundle.main.url(forResource:"AppIcon",withExtension:"icns"), let icon = NSImage(contentsOf:url) {
                NSApplication.shared.applicationIconImage = icon
            }
        }
    }
}
#if WORKSPACE_BASELINE
@main struct WorkspaceBaselineApp: App {
    @ObservedObject private var prefs: AppPreferences
    @NSApplicationDelegateAdaptor(BaselineAppDelegate.self) private var appDelegate

    init() {
        precondition(Bundle.main.bundleIdentifier?.hasPrefix("com.example.pocketssh.baseline.") == true,
                     "Use scripts/capture-swiftui-workspace-baseline.sh")
        UserDefaults.standard.set("zh", forKey: "language")
        UserDefaults.standard.set("dark", forKey: "appearance")
        prefs = AppPreferences.shared
        if CommandLine.arguments.contains("--baseline-about") {
            prefs.section = "关于"
        } else if showsSync {
            prefs.section = "同步"
        }
    }

    private var showsSync: Bool {
        CommandLine.arguments.contains("--baseline-sync") || CommandLine.arguments.contains("--baseline-sync-rebuild")
    }

    private var showsPreferences: Bool {
        showsSync || CommandLine.arguments.contains("--baseline-settings") || CommandLine.arguments.contains("--baseline-about")
    }

    var body: some Scene {
        Window(showsPreferences ? L("设置") : "PocketSSH · SwiftUI Baseline", id: "workspace") {
            Group {
                if showsPreferences {
                    PreferencesView(workspace: WorkspaceModel.shared)
                } else {
                    Workspace().background(BaselineWindowSize())
                }
            }
            .environment(\.locale, prefs.locale)
            .preferredColorScheme(prefs.scheme)
            .onAppear { prefs.apply() }
        }
        .defaultSize(width: showsPreferences ? 711 : 1120, height: showsPreferences ? 620 : 740)
        .windowResizability(showsPreferences ? .contentSize : .automatic)
    }
}

@MainActor private final class BaselineAppDelegate: NSObject, NSApplicationDelegate {
    private let quitProgress = QuitSyncProgress()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: false)
        DispatchQueue.main.async {
            if CommandLine.arguments.contains("--baseline-quit-sync-error") {
                quitSyncFailureAlert("合成状态：无法连接到同步服务。").runModal()
            } else if CommandLine.arguments.contains("--baseline-quit-sync-progress") {
                self.quitProgress.show()
            }
        }
    }
}

private struct BaselineWindowSize: NSViewRepresentable {
    final class WindowProbe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.isRestorable = false
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1120, height: 740)), display: true)
            window.center()
        }
    }

    func makeNSView(context: Context) -> WindowProbe { WindowProbe() }
    func updateNSView(_ view: WindowProbe, context: Context) {}
}
#else
@main struct PocketSSHApp: App {
    init() {
        let fontBundle = Bundle.main.url(forResource:"PocketSSH_PocketSSH",withExtension:"bundle")
            .flatMap { Bundle(url:$0) } ?? Bundle.module
        for name in ["SourceCodePro-Regular", "SourceCodePro-Bold"] {
            if let url = fontBundle.url(forResource:name,withExtension:"ttf",subdirectory:"Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL,.process,nil)
            }
        }
    }
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @ObservedObject private var prefs = AppPreferences.shared
    @ObservedObject private var autoSync = AutoSync.shared
    var body: some Scene {
        Window("PocketSSH",id:"workspace") { UnlockedWorkspace().environment(\.locale,prefs.locale).preferredColorScheme(prefs.scheme).onAppear { prefs.apply() } }.defaultSize(width:1180,height:760)
        .commands {
            CommandGroup(after: .saveItem) {
                Button(L("立即同步")) {
                    guard autoSync.canSyncNow else { return }
                    let notes = NoteBook.shared
                    guard !notes.dirty || notes.save() else {
                        WorkspaceModel.shared.message = notes.error
                        return
                    }
                    autoSync.retry(reason: "手动")
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!autoSync.canSyncNow)
            }
        }
        Settings { PreferencesView(workspace:WorkspaceModel.shared).environment(\.locale,prefs.locale) }
    }
}

#endif
