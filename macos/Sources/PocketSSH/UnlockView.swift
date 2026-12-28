import SwiftUI
import AppKit

struct UnlockedWorkspace: View {
    @Environment(\.locale) private var uiLocale
    @Environment(\.openWindow) private var openWindow
    @State private var unlocked = false
    @State private var checked = false
    @State private var error = ""
    var body: some View {
        let _ = uiLocale
        Group {
            if unlocked { Workspace() }
            else if checked { UnlockView(initialError:error) { unlocked = true } }
            else { DelayedProgress(L("正在解锁本机资料…")) }
        }
        .frame(minWidth:900,minHeight:600)
        .background(MainWindowSize())
        .onAppear { MainWindowActions.reopen = { openWindow(id:"workspace") } }
        .task {
            guard !checked else { return }
            do {
                if Vault.store.password != nil { unlocked = true }
                else if Vault.store.exists && Vault.store.remembersPassword {
                    try Vault.store.autoUnlock(); unlocked = true
                }
            } catch { self.error = L("自动解锁失败，请输入统一加密密码重试。") }
            checked = true
        }
    }
}
struct UnlockView: View {
    @Environment(\.locale) private var uiLocale
    let initialError: String
    let unlocked: () -> Void
    @State private var existing = Vault.store.exists
    @State private var password = ""
    @State private var confirm = ""
    @State private var remember = !Vault.store.exists
    @State private var migrate = true
    @State private var error = ""
    @State private var busy = false
    @FocusState private var passwordFocused: Bool
    private func submit() {
        guard !busy else { return }
        guard password.count >= 6 else { error = L("请输入至少 6 个字符的统一加密密码"); return }
        guard existing || password == confirm else { error = L("两次输入的密码不一致"); return }
        busy = true; error = ""
        // Give the view a chance to show progress before Argon2 or legacy authorization.
        Task { @MainActor in
            await Task.yield()
            do {
                if existing { try Vault.store.unlock(password:password,remember:remember) }
                else {
                    let records = migrate ? try Vault.legacyRecords() : [:]
                    try Vault.store.initialize(password:password,remember:remember,initial:records)
                }
                password = ""; confirm = ""; unlocked()
            } catch {
                existing = Vault.store.exists
                self.error = L("解锁或迁移失败：") + error.localizedDescription
            }
            busy = false
        }
    }
    var body: some View {
        let _ = uiLocale
        VStack(spacing:0) {
            VStack(alignment:.leading,spacing:18) {
                SheetHeading(title:existing ? L("解锁 PocketSSH") : L("创建本机资料"),
                             subtitle:L("本机资料与云端同步共用加密密码"),symbol:"lock.shield")
                Text(existing ? L("输入统一加密密码后，本次运行无需再次解锁。") : L("请输入现有同步密码；尚未配置同步时，可在此设置。主机、SSH 凭据与 S3 密钥将加密保存在本机。"))
                    .font(.system(size:12)).foregroundStyle(Chrome.secondary)
                FieldCaption(L("统一加密密码")) {
                    SecureField(L("至少 6 个字符"),text:$password).focused($passwordFocused)
                }
                if !existing { FieldCaption(L("确认密码")) { SecureField(L("再次输入相同密码"),text:$confirm) } }
                Toggle(L("在本机保存密码，自动解锁"),isOn:$remember)
                Text(L("未保存时，每次启动输入一次。保存后，密码单独存放在仅当前用户可读的本机文件中。"))
                    .font(.caption).foregroundStyle(Chrome.secondary)
                if !existing {
                    Toggle(L("迁移旧钥匙串资料"),isOn:$migrate)
                    Text(L("仅首次迁移需要钥匙串授权；原件保留。取消迁移将建立空白本机资料，可之后通过云端同步恢复。"))
                        .font(.caption).foregroundStyle(Chrome.secondary)
                }
                if !error.isEmpty { Text(Localization.message(error)).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                HStack {
                    Button(L("退出")) { NSApplication.shared.terminate(nil) }.buttonStyle(AccentButton(primary:false))
                    Spacer()
                    if busy { DelayedProgress().controlSize(.small) }
                    Button(existing ? L("解锁") : L("创建并解锁"),action:submit)
                        .buttonStyle(AccentButton()).keyboardShortcut(.defaultAction)
                }
            }.textFieldStyle(.roundedBorder).padding(32).frame(width:490)
                .background(Chrome.panel,in:RoundedRectangle(cornerRadius:16)).disabled(busy)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Chrome.background).foregroundStyle(Chrome.primary)
            .onAppear { error = initialError; passwordFocused = true }
            .onDisappear { password = ""; confirm = "" }
    }
}
