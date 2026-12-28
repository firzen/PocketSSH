import SwiftUI
import AuthenticationServices
import AppKit

@MainActor final class OneDriveLogin: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published var busy = false
    @Published private(set) var progress = ""
    private var session: ASWebAuthenticationSession?
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
    func login() async throws {
        guard !busy, !AutoSync.shared.busy else { throw CoreFailure(message:L("同步或登录正在进行")) }
        busy = true;progress=L("等待 Microsoft 登录…")
        defer { busy = false; session = nil;progress="" }
        let flow = try Core.call(["op":"onedrive_auth_begin","platform":"macos"])
        guard let address=flow["url"] as? String, let url=URL(string:address),
              let state=flow["state"] as? String, let verifier=flow["verifier"] as? String else { throw CoreFailure(message:L("无法开始 OneDrive 登录")) }
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let auth = ASWebAuthenticationSession(url:url,callbackURLScheme:"msauth.com.example.pocketssh") { callback,error in
                if let callback { continuation.resume(returning:callback) }
                else { continuation.resume(throwing:CoreFailure(message:L("OneDrive 登录已取消或失败"))) }
            }
            auth.presentationContextProvider = self
            // Separate cookie session allows switching accounts without changing other apps' sign-in.
            auth.prefersEphemeralWebBrowserSession = true
            session = auth
            if !auth.start() { continuation.resume(throwing:CoreFailure(message:L("无法打开系统登录窗口"))) }
        }
        progress=L("已收到登录回调，正在验证授权…")
        let credentials = try await Task.detached(priority:.utility) {
            try Core.call(["op":"onedrive_auth_exchange","platform":"macos","callback":callback.absoluteString,"state":state,"verifier":verifier])
        }.value
        guard let access=credentials["access_token"] as? String, let refresh=credentials["refresh_token"] as? String, !refresh.isEmpty else { throw CoreFailure(message:L("OneDrive 未返回续期授权，请重新登录")) }
        progress=L("授权验证完成，正在连接 OneDrive 应用目录…")
        let test = try await Task.detached(priority:.utility) { try Core.call(["op":"onedrive_test","workspaceVersion":4,"access_token":access]) }.value
        guard let target=test["target"] as? String else { throw CoreFailure(message:L("OneDrive 应用目录无效")) }
        var saved=credentials; saved["target"]=target
        try Vault.store.save(JSONSerialization.data(withJSONObject:saved),account:"onedrive-auth.v1")
    }
}

struct OneDriveSheet: View {
    @Environment(\.locale) private var uiLocale
    @ObservedObject var workspace: WorkspaceModel
    @ObservedObject private var autoSync = AutoSync.shared
    @StateObject private var login = OneDriveLogin()
    @Binding var password: String
    @Binding var confirm: String
    var rememberPassword: Bool
    @State private var signedIn = false
    @State private var status = ""
    @State private var showRebuild = false
    private var busy:Bool { autoSync.busy || login.busy }
    private func run(test:Bool,rebuild:Bool = false) {
        if !test && (password.count<6 || password != confirm) { status=L("加密密码至少 6 个字符，且两次一致");return }
        Task {
            do {
                try await autoSync.performOneDrive(password:password,remember:rememberPassword,test:test,rebuild:rebuild)
                if !test,let data=try Vault.read("hosts.v1") { workspace.hosts=try JSONDecoder().decode([Host].self,from:data) }
                status = test ? L("连接成功；上传权限将在完整同步时验证。") : L("工作区同步完成，启动、修改和退出时自动同步。")
            } catch {
                status=error.localizedDescription
                if !test && !rebuild,let failure=error as? CoreFailure,failure.rebuildSuggested {showRebuild=true}
            }
        }
    }
    var body: some View {
        let _ = uiLocale
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:12) {
                Image(systemName:"cloud").font(.title2).foregroundStyle(Chrome.mint)
                    .frame(width:42,height:42).background(Chrome.mint.opacity(0.10),in:RoundedRectangle(cornerRadius:10))
                VStack(alignment:.leading,spacing:3) {
                    Text("OneDrive").font(.title3.weight(.semibold))
                    Text(L("Microsoft 个人账户")).font(.caption).foregroundStyle(Chrome.secondary)
                }
                Spacer()
                Label(signedIn ? L("已连接") : L("未登录"),systemImage:signedIn ? "checkmark.circle.fill" : "circle")
                    .font(.caption.weight(.medium)).foregroundStyle(signedIn ? Chrome.mint : Chrome.secondary)
            }
            Divider()
            HStack {
                if busy { DelayedProgress().controlSize(.small) }
                Button(signedIn ? L("切换账号") : L("登录 OneDrive")) {
                    Task {
                        do { try await login.login();signedIn=true;status=L("登录成功，请手动同步以启用此账号的自动同步。") }
                        catch {status=error.localizedDescription}
                    }
                }.disabled(busy)
                if signedIn {
                    Button(L("断开")) {
                        do {
                            var updates=["onedrive-auth.v1":Data("{}".utf8),"onedrive-auto.v1":Data("{}".utf8)]
                            if let data=try Vault.read("sync-provider.v1"),String(data:data,encoding:.utf8)=="onedrive" {updates["sync-provider.v1"]=Data("none".utf8)}
                            try Vault.store.commit(updates)
                            if updates["sync-provider.v1"] != nil { autoSync.disconnected() }
                            signedIn=false;status=L("已断开，本机与云端资料保留。")
                        } catch {status=error.localizedDescription}
                    }.disabled(busy)
                }
                Spacer()
                if signedIn {
                    Button(L("测试连接")) { run(test:true) }.disabled(busy)
                    Button(L("立即同步")) { run(test:false) }.buttonStyle(.borderedProminent).disabled(busy)
                }
            }
            if login.busy || !status.isEmpty {
                Text(Localization.message(login.busy ? login.progress : status)).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true)
            } else if !signedIn {
                Text(L("登录后，加密资料将同步到 PocketSSH 应用目录。")).font(.caption).foregroundStyle(Chrome.secondary)
            }
        }.padding(18).controlSize(.regular)
            .background(Chrome.panel,in:RoundedRectangle(cornerRadius:10))
            .onAppear {
                if let data=try? Vault.read("onedrive-auth.v1"),let auth=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] {signedIn=auth["refresh_token"] as? String != nil}
            }
            .alert(L("OneDrive 同步资料不兼容"),isPresented:$showRebuild) {
                Button(L("取消"),role:.cancel) {}
                Button(L("用本机资料重建"),role:.destructive) {run(test:false,rebuild:true)}
            } message: {Text(L("将用本机资料覆盖当前 OneDrive 云端加密文件。仅存在于云端的资料不会合并，当前云端文件会被替换。其他设备需使用新版客户端和相同密码。"))}
    }
}
