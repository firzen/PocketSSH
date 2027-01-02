import SwiftUI
import AppKit

struct PreferencesView: View {
    @AppStorage(SidebarLayout.key) private var directoryMode = true
    @AppStorage("workspace.categoryView") private var categoryView = false
    @AppStorage("compactUI") private var compact = false
    @AppStorage("confirmPaste") private var confirmPaste = true
    @Environment(\.locale) private var uiLocale
    @ObservedObject private var prefs = AppPreferences.shared
    @ObservedObject var workspace: WorkspaceModel
    #if WORKSPACE_BASELINE
    private let syncUnlocked = true
    private let syncBusy = false
    private let syncStatus = ""
    #else
    @ObservedObject private var autoSync = AutoSync.shared
    private var syncUnlocked: Bool { Vault.store.password != nil }
    private var syncBusy: Bool { autoSync.busy }
    private var syncStatus: String { autoSync.status }
    #endif
    @State private var syncProvider = "s3"
    @State private var syncPassword = ""
    @State private var syncConfirm = ""
    @State private var rememberPassword = false
    @State private var passwordStatus = ""
    @State private var showSecurity = true
    private var sidebarWidth: CGFloat {
        let font = NSFont.systemFont(ofSize:13)
        let titleWidth = ["外观","终端","同步","关于"].map {
            (L($0) as NSString).size(withAttributes:[.font:font]).width
        }.max() ?? 0
        // Include icon, spacing, row padding and sidebar padding without compressing titles.
        return max(180,ceil(titleWidth) + 70)
    }
    private func themeOption(_ appearance:String) -> some View {
        let light = appearance == "light"
        let selected = prefs.appearance == appearance
        let background = Color(nsColor:NSColor(rgb:light ? 0xf3f3f7 : 0x121920))
        let panel = Color(nsColor:NSColor(rgb:light ? 0xffffff : 0x222e36))
        let accent = Color(nsColor:NSColor(rgb:light ? 0x4d7d2d : 0x78d9b8))
        return Button { prefs.appearance = appearance } label: {
            VStack(spacing:10) {
                HStack(spacing:8) {
                    RoundedRectangle(cornerRadius:4).fill(panel).frame(width:30)
                    VStack(alignment:.leading,spacing:9) {
                        RoundedRectangle(cornerRadius:2).fill(accent).frame(width:65,height:4)
                        RoundedRectangle(cornerRadius:2).fill(accent.opacity(0.35)).frame(height:4)
                        RoundedRectangle(cornerRadius:2).fill(accent.opacity(0.35)).frame(width:45,height:4)
                        Spacer(minLength:0)
                    }.padding(.top,10)
                }.padding(10).frame(height:80).background(background,in:RoundedRectangle(cornerRadius:8))
                HStack(spacing:6) {
                    Text(L(light ? "亮色" : "暗色"))
                    if selected { Image(systemName:"checkmark.circle.fill").foregroundStyle(Chrome.mint) }
                }.font(.system(size:13,weight:selected ? .semibold : .regular)).frame(maxWidth:.infinity)
            }.padding(10).background(Chrome.panel,in:RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).stroke(selected ? Chrome.mint : Chrome.stroke,lineWidth:selected ? 2 : 1))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
    }
    private var syncSelection: Binding<String> {
        #if WORKSPACE_BASELINE
        .constant("s3")
        #else
        $syncProvider
        #endif
    }
    private var s3Form: some View {
        SyncSheet(workspace:workspace,password:$syncPassword,confirm:$syncConfirm,rememberPassword:rememberPassword)
    }
    var body: some View {
        let _ = uiLocale
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:4) {
                Text(L("设置")).font(.system(size:15,weight:.semibold)).padding(.horizontal,10).padding(.bottom,10)
                ForEach(["外观","终端","同步","关于"],id:\.self) { item in
                    Button { prefs.section = item } label: {
                        HStack(spacing:8) {
                            Label(L(item),systemImage:item == "外观" ? "paintpalette" : item == "终端" ? "terminal" : item == "同步" ? "arrow.triangle.2.circlepath" : "info.circle")
                                .lineLimit(1).fixedSize(horizontal:true,vertical:false)
                            Spacer(minLength:0)
                        }
                            .font(.system(size:13)).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,10).frame(height:40)
                            .background(prefs.section == item ? Chrome.mint.opacity(0.16) : .clear,in:RoundedRectangle(cornerRadius:6))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).frame(maxWidth:.infinity)
                }
                Spacer()
            }.padding(10).frame(width:sidebarWidth).background(Chrome.sidebar).layoutPriority(1)
            Divider()
            Group {
            VStack(alignment:.leading,spacing:0) {
            Text(L(prefs.section)).font(.title2.bold()).padding(.horizontal,22).padding(.top,22)
            if prefs.section == "关于" {
                AboutView()
            } else if prefs.section == "同步" {
                if syncUnlocked {
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            DisclosureGroup(isExpanded:$showSecurity) {
                                VStack(alignment:.leading,spacing:8) {
                                    VStack(alignment:.leading,spacing:8) {
                                        LabeledContent(L("全局加密密码")) {
                                            SecureField(L("至少 6 个字符"),text:$syncPassword)
                                        }
                                        LabeledContent(L("确认密码")) {
                                            SecureField(L("再次输入相同密码"),text:$syncConfirm)
                                        }
                                    }.font(.caption)
                                    Toggle(L("在本机保存密码，自动解锁"),isOn:Binding(get:{rememberPassword},set:{enabled in
                                        #if WORKSPACE_BASELINE
                                        rememberPassword = enabled
                                        #else
                                        do {try Vault.store.setRemembered(enabled);rememberPassword=enabled;passwordStatus=""}
                                        catch {passwordStatus=error.localizedDescription}
                                        #endif
                                    }))
                                    Text(passwordStatus.isEmpty ? L("本机与云端共用；更换密码需成功同步或确认重建云端。") : passwordStatus)
                                        .font(.caption).foregroundStyle(Chrome.secondary)
                                }.textFieldStyle(.roundedBorder).controlSize(.small).padding(.top,6).disabled(syncBusy)
                            } label: {
                                Label(L("加密与自动解锁"),systemImage:"lock").font(.headline)
                            }.padding(.horizontal,16).padding(.vertical,10).background(Chrome.panel,in:RoundedRectangle(cornerRadius:10))
                            Text(L("工作区自动同步所有分组、SSH、数据库连接和便签。")).font(.caption).foregroundStyle(Chrome.secondary)
                            Picker(L("同步存储"),selection:syncSelection) {
                                Text("S3 / R2").tag("s3")
                                Text("OneDrive").tag("onedrive")
                            }.pickerStyle(.segmented).labelsHidden().disabled(syncBusy)
                            #if WORKSPACE_BASELINE
                            s3Form
                            #else
                            if syncProvider == "onedrive" {
                                OneDriveSheet(workspace:workspace,password:$syncPassword,confirm:$syncConfirm,rememberPassword:rememberPassword)
                            } else {
                                s3Form
                            }
                            #endif
                            if !syncStatus.isEmpty {
                                Label(Localization.message(syncStatus),systemImage:"arrow.triangle.2.circlepath")
                                    .font(.caption).foregroundStyle(Chrome.secondary)
                            }
                        }.padding(.horizontal,22).padding(.vertical,10)
                    }.scrollBounceBehavior(.basedOnSize)
                } else { Text(L("请先在主窗口解锁本机资料，再打开同步设置。")).padding().frame(width:530) }
            }
            else {
                Form {
                    if prefs.section == "外观" {
                        VStack(alignment:.leading,spacing:12) {
                            Text(L("配色")).font(.headline)
                            HStack(spacing:14) { themeOption("light"); themeOption("dark") }
                        }.padding(.vertical,6)
                        Picker(L("语言"),selection:$prefs.language) {
                            Text(L("跟随系统")).tag("system")
                            Text("English").tag("en")
                            Text("简体中文").tag("zh")
                        }
                        Text(L("语言切换立即生效，不会断开 SSH 会话。")).font(.caption).foregroundStyle(.secondary)
                        Toggle(L("工作区显示详情"),isOn:Binding(get:{ !directoryMode },set:{ directoryMode = !$0 }))
                        Picker(L("工作区视图"),selection:$categoryView) {
                            Text(L("分组视图")).tag(false)
                            Text(L("分类视图")).tag(true)
                        }.pickerStyle(.segmented)
                        Toggle(L("紧凑工具栏和数据库视图"),isOn:$compact)
                        Picker(L("界面字号"),selection:$prefs.interfaceSize) { Text(L("小")).tag(-1.0); Text(L("标准")).tag(0.0); Text(L("大")).tag(2.0) }.pickerStyle(.segmented)
                        Button(L("恢复默认")) { prefs.interfaceSize = 0; compact = false; directoryMode = true; categoryView = false }
                    } else {
                        Toggle(L("粘贴含换行的文本前确认"),isOn:$confirmPaste)
                        Picker(L("等宽字体"),selection:$prefs.terminalFont) { Text(L("系统等宽")).tag("System"); Text("Menlo").tag("Menlo"); Text("Monaco").tag("Monaco"); Text("Source Code Pro").tag("SourceCodePro-Regular") }
                        Stepper(L("字号：{0} pt" ,Int(prefs.terminalSize)),value:$prefs.terminalSize,in:8...28)
                        Text(L("user@server ~ % ls -la\nDocuments  Downloads  README.md\n连接成功 · UTF-8"))
                            .font(.custom(prefs.terminalFont == "System" ? "Menlo" : prefs.terminalFont,size:prefs.terminalSize))
                            .foregroundStyle(Color(nsColor:NSColor(rgb:prefs.terminalForeground)))
                            .padding(12).frame(maxWidth:.infinity,alignment:.leading)
                            .background(Color(nsColor:NSColor(rgb:prefs.terminalBackground)),in:RoundedRectangle(cornerRadius:8))
                        Button(L("恢复默认"),action:prefs.resetTerminal)
                    }
                    Text(L("更改即时生效，仅保存在本机。")).font(.caption).foregroundStyle(.secondary)
                }.formStyle(.grouped).controlSize(.regular).frame(maxWidth:.infinity)
            }
            }
            }.frame(width:530).clipped()
        }.frame(width:sidebarWidth + 531,height:620).background(Chrome.background).foregroundStyle(Chrome.primary)
        .tint(Chrome.mint).preferredColorScheme(prefs.scheme)
        .background(SettingsWindowShortcuts())
        #if !WORKSPACE_BASELINE
        .onAppear {
            syncPassword=Vault.store.password ?? "";syncConfirm=syncPassword;rememberPassword=Vault.store.remembersPassword
            if let data=try? Vault.read("sync-provider.v1"),String(data:data,encoding:.utf8)=="onedrive" {syncProvider="onedrive"}
        }
        .onDisappear {syncPassword="";syncConfirm=""}
        #endif
    }
}
extension NSColor {
    convenience init(rgb:Int) { self.init(red:CGFloat((rgb >> 16)&255)/255,green:CGFloat((rgb >> 8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1) }
}
