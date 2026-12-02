import SwiftUI
import AppKit
import CryptoKit

@MainActor final class SessionModel: ObservableObject, Identifiable {
    let id = UUID(); let host: Host; let handle: UInt64
    @Published var snapshot: [String:Any] = [:]
    @Published var status = "连接中"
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
    @Published var hosts: [Host] = []
    @Published var tabs: [SessionModel] = []
    @Published var selected: UUID?
    @Published var message = ""
    var trusted: [String:String] = [:]
    var loaded = false
    var storageReady = true
    func load() {
        guard !loaded else { return }; loaded = true
        do {
            if let data = try Vault.read("hosts.v1") { hosts = try JSONDecoder().decode([Host].self,from:data) }
            // Legacy Dart envelope uses the same JSON host list. No legacy item is deleted.
            else if let legacy = try Vault.read("workspace.v1",service:"flutter_secure_storage_service") {
                hosts = try JSONDecoder().decode([Host].self,from:legacy); try persist(hosts)
            }
            if let data = try Vault.read("trust.v1") { trusted = try JSONDecoder().decode([String:String].self,from:data) }
        } catch { storageReady = false;message = "系统钥匙串资料读取失败，禁止覆盖已有资料；仍可取消保存后临时连接。" }
    }
    func persist(_ list: [Host]) throws { guard storageReady else { throw CoreFailure(message:"系统钥匙串尚未成功读取，禁止覆盖已有资料") }; try Vault.save(JSONEncoder().encode(list),account:"hosts.v1") }
    func connect(_ host: Host, credential: Credential, save: Bool, remember: Bool) {
        do {
            if save {
                var saved = host; saved.credential = remember ? credential : nil
                var next = hosts
                if let index = next.firstIndex(where: { $0.id == host.id }) { next[index] = saved } else { next.append(saved) }
                try persist(next); hosts = next
            }
            var connection = host.json
            connection.removeValue(forKey:"credential")
            connection["password"] = credential.password; connection["pem"] = credential.pem; connection["passphrase"] = credential.passphrase
            connection["trusted"] = trusted["\(host.address):\(host.port)"] ?? ""
            let response = try Core.call(["op":"connect","connection":connection])
            guard let handle = response["id"] as? UInt64 else { throw CoreFailure(message:"无法创建 SSH 会话") }
            let session = SessionModel(host:host,handle:handle); tabs.append(session); selected = session.id
        } catch { message = error.localizedDescription }
    }
    func poll() {
        for tab in tabs where !tab.closed {
            do {
                let frame = try Core.call(["op":"frame","id":tab.handle,"revision":tab.revision])
                if frame["unchanged"] as? Bool == true { continue }
                tab.snapshot = frame; tab.revision = frame["revision"] as? UInt64 ?? 0; tab.status = frame["status"] as? String ?? "未连接"
                if frame["needsTrust"] as? Bool == true && !tab.trustShown {
                    tab.trustShown = true
                    let fingerprint = frame["fingerprint"] as? String ?? ""
                    let alert = NSAlert(); alert.messageText = "验证主机指纹"
                    alert.informativeText = "\(tab.host.address):\(tab.host.port)\n\(fingerprint)\n请通过可信渠道核对。信任后将保存此指纹，后续变化会阻止连接。"
                    alert.addButton(withTitle:"信任并继续"); alert.addButton(withTitle:"拒绝")
                    let accepted = alert.runModal() == .alertFirstButtonReturn
                    if accepted {
                        var next = trusted; next["\(tab.host.address):\(tab.host.port)"] = fingerprint
                        do { try Vault.save(JSONEncoder().encode(next),account:"trust.v1"); trusted = next }
                        catch { _ = try? Core.call(["op":"trust","id":tab.handle,"accept":false]); message = "指纹无法保存，已拒绝本次连接"; continue }
                    }
                    _ = try Core.call(["op":"trust","id":tab.handle,"accept":accepted])
                }
            } catch { tab.status = error.localizedDescription }
        }
    }
    func close(_ tab: SessionModel) {
        let alert = NSAlert(); alert.messageText = "关闭会话？"; alert.informativeText = "连接将断开，远端任务可能中断。"; alert.addButton(withTitle:"关闭");alert.addButton(withTitle:"取消")
        if alert.runModal() != .alertFirstButtonReturn { return }
        tab.disconnect(); tabs.removeAll { $0.id == tab.id }; if selected == tab.id { selected = tabs.last?.id }
    }
}
struct ConnectSheet: View {
    @Environment(\.dismiss) var dismiss
    @State var host: Host
    var submit: (Host,Credential,Bool,Bool) -> Void
    @State private var keyMode = false
    @State private var password = ""
    @State private var pem = ""
    @State private var passphrase = ""
    @State private var save = true
    @State private var remember = false
    @State private var error = ""
    var body: some View {
        ScrollView { VStack(alignment:.leading,spacing:12) {
            SheetHeading(title:"SSH 连接",subtitle:"添加主机，开始一个安全的终端会话",symbol:"terminal")
            FieldCaption("连接名称") { TextField("例如：生产服务器",text:$host.name) }
            HStack(spacing:14) {
                FieldCaption("主机地址") { TextField("IP 或域名",text:$host.address) }
                FieldCaption("端口") { TextField("22",value:$host.port,format:.number) }.frame(width:80)
            }
            HStack(spacing:14) {
                FieldCaption("用户名") { TextField("SSH 用户名",text:$host.user) }
                FieldCaption("分组") { TextField("未分组",text:$host.group) }
            }
            Divider().overlay(Chrome.stroke).padding(.vertical,4)
            Picker("认证方式",selection:$keyMode) { Text("密码").tag(false); Text("私钥").tag(true) }.pickerStyle(.segmented)
            if keyMode {
                HStack { Text("私钥内容"); Spacer(); Button("导入私钥") {
                    let panel = NSOpenPanel(); panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let url = panel.url {
                        do { let data = try Data(contentsOf:url); guard data.count <= 1024*1024, let text = String(data:data,encoding:.utf8) else { throw CoreFailure(message:"请选择小于 1 MiB 的文本私钥") }; pem = text }
                        catch { self.error = "无法读取私钥文件" }
                    }
                }}
                TextEditor(text:$pem).font(.system(.body,design:.monospaced)).frame(height:100)
                SecureField("私钥口令（可留空）",text:$passphrase)
            } else { FieldCaption("认证密码") { SecureField("SSH 密码",text:$password) } }
            Toggle("保存主机",isOn:$save)
            Toggle("在系统钥匙串记住凭据",isOn:$remember).disabled(!save)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack { Button("取消") { dismiss() }.buttonStyle(AccentButton(primary:false)); Spacer(); Button("连接") {
                guard !host.address.trimmingCharacters(in:.whitespaces).isEmpty, !host.user.isEmpty, (1...65535).contains(host.port), !keyMode || !pem.isEmpty else { error = "请输入主机、用户名、有效端口及认证资料"; return }
                if host.name.isEmpty { host.name = host.address }
                submit(host,Credential(password:keyMode ? "" : password,pem:keyMode ? pem : "",passphrase:keyMode ? passphrase : ""),save,remember && save)
                password = "";pem = "";passphrase = "";dismiss()
            }.buttonStyle(AccentButton()).keyboardShortcut(.defaultAction) }
        }.textFieldStyle(.roundedBorder).padding(28).frame(width:490).background(Chrome.panel)
        }.frame(width:490).frame(maxHeight:700)
        .onAppear { if let credential = host.credential { password = credential.password; pem = credential.pem; passphrase = credential.passphrase; keyMode = !pem.isEmpty; remember = true } }
        .onDisappear { password = "";pem = "";passphrase = "" }
    }
}
struct SessionPanel: View {
    @ObservedObject var session: SessionModel
    var reconnect: () -> Void
    var body: some View {
        VStack(spacing:4) {
            HStack { Text("\(session.host.user)@\(session.host.address):\(session.host.port)").font(.system(.caption,design:.monospaced)); Spacer(); Text(session.status); Button("断开") { session.disconnect() }; Button("重新连接",action:reconnect) }.padding(8)
            TerminalView(frame:session.snapshot,input:{ session.send($0,key:$1,paste:$2) },resize:{ session.resize($0,$1) },scroll:{ _ = try? Core.call(["op":"scroll","id":session.handle,"lines":$0]) })
            HStack { ForEach([("Esc","\u{1b}"),("Tab","\t"),("Ctrl-C","\u{3}"),("Ctrl-D","\u{4}")],id:\.0) { item in Button(item.0) { session.send(item.1) } }; Spacer();Text("⌘C 复制当前屏幕 · ⌘V 粘贴").font(.caption) }.padding(6)
        }
    }
}
struct SyncSheet: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var workspace: WorkspaceModel
    @State private var config = S3Settings()
    @State private var password = ""
    @State private var confirm = ""
    @State private var rememberPassword = false
    @State private var showRebuild = false
    @State private var rebuildReason = ""
    @State private var credentials = false
    private var passwordAccount:String {
        let target=[config.endpoint.trimmingCharacters(in:.whitespacesAndNewlines),config.bucket,config.prefix.trimmingCharacters(in:CharacterSet(charactersIn:"/"))].joined(separator:"\n")
        return "sync.password." + SHA256.hash(data:Data(target.utf8)).map {String(format:"%02x",$0)}.joined()
    }
    private func loadPassword() {
        do { if let data=try Vault.read(passwordAccount),let saved=String(data:data,encoding:.utf8) {password=saved;confirm=saved;rememberPassword=true} else {password="";confirm="";rememberPassword=false} }
        catch {status="无法读取已记住的密码"}
    }
    @State private var busy = false
    @State private var status = "可将同步密码记在本机钥匙串；忘记旧密码时，可使用本机资料重建云端同步。"
    func run(test: Bool, rebuild: Bool = false) {
        guard !busy else { return }
        if !test && (password.count < 6 || password != confirm) { status = "请输入至少 6 个字符的加密密码，并确认两次一致"; return }
        busy = true; status = test ? "测试列举权限…" : "读取、解密并合并版本…"
        let request: [String:Any] = ["op":test ? "s3_test" : (rebuild ? "sync_rebuild" : "sync"),"confirmed":rebuild,"config":config.json,"password":password,"hosts":workspace.hosts.map(\.json),"credentials":credentials]
        Task {
            do {
                let result = try await Task.detached { try Core.call(request) }.value
                if !test, let raw = result["hosts"] as? [[String:Any]] {
                    let hosts = try JSONDecoder().decode([Host].self,from:JSONSerialization.data(withJSONObject:raw))
                    try workspace.persist(hosts); workspace.hosts = hosts
                }
                try Vault.save(JSONEncoder().encode(config),account:"s3.v1")
                if !test {
                    if rememberPassword {try Vault.save(Data(password.utf8),account:passwordAccount)}
                    else {try Vault.remove(passwordAccount)}
                }
                status = test ? "列举成功；上传权限将在实际同步时验证。" : "加密同步完成，资料已保存至本机钥匙串。"
            } catch {
                status = error.localizedDescription
                if !test && !rebuild, let failure=error as? CoreFailure, failure.rebuildSuggested {
                    rebuildReason=failure.message;showRebuild=true
                }
            }
            busy = false
        }
    }
    var body: some View {
        ScrollView { VStack(alignment:.leading,spacing:12) {
            SheetHeading(title:"加密同步",subtitle:"S3 同步 · v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版")",symbol:"arrow.triangle.2.circlepath")
            Text("支持含 Bucket 的完整 HTTPS Endpoint，包括七牛 S3 API；不能使用 CDN 下载域名。").font(.caption)
            FieldCaption("S3 服务地址") { TextField("包含 Bucket 的 HTTPS Endpoint",text:$config.endpoint) }
            HStack(spacing:14) {
                FieldCaption("Region") {TextField("存储区域",text:$config.region)}
                FieldCaption("目录前缀") {TextField("PocketSSH",text:$config.prefix)}
            }
            FieldCaption("Access Key") {TextField("访问密钥 ID",text:$config.accessKey)}
            FieldCaption("Secret Key") {SecureField("访问密钥",text:$config.secretKey)}
            DisclosureGroup("高级设置") { TextField("Bucket（无法识别地址时填写，路径式访问）",text:$config.bucket) }
            Divider().overlay(Chrome.stroke).padding(.vertical,4)
            FieldCaption("同步加密密码 · 由你设置") {SecureField("至少 6 个字符",text:$password)}
            FieldCaption("确认加密密码") {SecureField("再次输入相同密码",text:$confirm)}
            Toggle("在本机钥匙串记住同步密码（同步成功后保存）",isOn:$rememberPassword)
                .onChange(of:rememberPassword) {_,enabled in if !enabled {do {try Vault.remove(passwordAccount)} catch {status="删除已记住的密码失败"}}}
            Toggle("上传已保存的 SSH 密码、私钥和口令",isOn:$credentials)
            Text("关闭不清除历史版本中的凭据。相同主机的并发不同凭据保留双方；删除与密码更换暂未开放。").font(.caption)
            if busy { ProgressView() }; Text(status).font(.caption).textSelection(.enabled)
            HStack { Button("关闭") { password = "";confirm = "";dismiss() }.buttonStyle(AccentButton(primary:false)).disabled(busy);Spacer();Button("测试连接") { run(test:true) }.buttonStyle(AccentButton(primary:false)).disabled(busy);Button("立即同步") { run(test:false) }.buttonStyle(AccentButton()).disabled(busy) }
        }.textFieldStyle(.roundedBorder).padding(28).frame(width:530).background(Chrome.panel).disabled(busy)
        }.frame(width:530).frame(maxHeight:700)
        .interactiveDismissDisabled(busy)
        .onAppear { do { if let data = try Vault.read("s3.v1") { config = try JSONDecoder().decode(S3Settings.self,from:data) };loadPassword() } catch { status = "无法读取钥匙串配置" } }
        .onChange(of:config.endpoint) {_,_ in loadPassword()}
        .onChange(of:config.bucket) {_,_ in loadPassword()}
        .onChange(of:config.prefix) {_,_ in loadPassword()}
        .alert("服务器同步版本不匹配",isPresented:$showRebuild) {
            Button("取消",role:.cancel) {}
            Button("用本机资料重建",role:.destructive) {run(test:false,rebuild:true)}
        } message: {Text("\(rebuildReason)\n\n目标：\(config.endpoint)\n目录：\(config.prefix)\n本机主机：\(workspace.hosts.count) 台\n将用当前本机资料和你输入的新密码建立新空间，并切换云端入口。仅存在于旧云端的资料不会合并。旧密文保留归档，不需要旧密码；其他设备需要使用新版客户端和新密码。")}
        .onDisappear { password = "";confirm = "";config.secretKey = "" }
    }
}
final class AppDelegate: NSObject, NSApplicationDelegate {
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
@main struct PocketSSHApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    var body: some Scene { WindowGroup { Workspace().preferredColorScheme(.dark) }.defaultSize(width:1180,height:760) }
}
