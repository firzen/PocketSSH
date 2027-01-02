import SwiftUI
import AppKit

struct AuthenticatorEditor:View {
    let profile:AuthenticatorProfile
    let save:(AuthenticatorProfile)throws->Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = AuthenticatorProfile()
    @State private var uri = ""
    @State private var error = ""
    #if !WORKSPACE_BASELINE
    @State private var capturing = false
    @State private var importRevision = 0
    private func importURI(_ text:String) {
        do {
            var value = try AuthenticatorProfile.imported(text)
            value.id = draft.id; value.group = draft.group
            importRevision += 1
            draft = value; uri = ""; error = ""
        } catch { self.error = error.localizedDescription }
    }
    #endif
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            SheetHeading(title:L("验证器"),subtitle:L("导入后请确认服务名称和账号"),symbol:"number.circle")
            #if WORKSPACE_BASELINE
            HStack {
                Button(L("识别屏幕选区")) {}
                Button(L("导入二维码图片")) {}
            }.disabled(true)
            FieldCaption(L("验证器链接")) {
                HStack {
                    SecureField("otpauth://totp/…",text:$uri)
                    Button(L("解析")) {}
                }.disabled(true)
            }
            #else
            HStack {
                Button(L("识别屏幕选区")) {
                    capturing = true
                    Task { @MainActor in
                        defer { capturing = false }
                        do { if let value = try await AuthenticatorQR.screen() { importURI(value) } }
                        catch { self.error = error.localizedDescription }
                    }
                }
                Button(L("导入二维码图片")) {
                    do { if let value = try AuthenticatorQR.image() { importURI(value) } }
                    catch { self.error = error.localizedDescription }
                }
            }.disabled(capturing)
            FieldCaption(L("验证器链接")) {
                HStack {
                    SecureField("otpauth://totp/…",text:$uri)
                    Button(L("解析")) { importURI(uri) }.disabled(uri.isEmpty)
                }
            }
            #endif
            Divider()
            FieldCaption(L("名称")) { TextField("",text:$draft.name) }
            FieldCaption(L("分组")) { TextField(L("未分组"),text:$draft.group) }
            FieldCaption(L("服务名称")) { TextField("",text:$draft.issuer) }
            FieldCaption(L("账号")) { TextField("",text:$draft.account) }
            #if WORKSPACE_BASELINE
            HStack(spacing:8) {
                Text(L("密钥（Base32）")).font(.system(size:11))
                    .foregroundStyle(Chrome.secondary).frame(width:120,alignment:.leading)
                SecureField("",text:$draft.secret)
                Button {} label: { Image(systemName:"eye") }
                Button {} label: { Image(systemName:"doc.on.doc") }
            }.buttonStyle(.borderless).disabled(true).frame(minHeight:24)
            #else
            ProtectedKeyField(title: L("密钥（Base32）"), placeholder: "", value: $draft.secret)
                .id(importRevision)
            #endif
            HStack {
                Picker(L("算法"),selection:$draft.algorithm) { ForEach(["SHA1","SHA256","SHA512"],id:\.self) { Text($0) } }
                Picker(L("位数"),selection:$draft.digits) { ForEach(6...8,id:\.self) { Text(String($0)).tag($0) } }
                TextField(L("更新间隔（秒）"),value:$draft.period,format:.number).frame(width:110)
            }
            Text(L("密钥随现有加密工作区同步。请保持设备时间准确。"))
                .font(.caption).foregroundStyle(Chrome.secondary)
            if !error.isEmpty { Text(Localization.message(error)).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Button(L("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                #if WORKSPACE_BASELINE
                Button(L("保存")) {}.disabled(true)
                #else
                Button(L("保存")) {
                    do { try save(draft); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(capturing)
                #endif
            }
        }.padding(26).frame(width:540).background(Chrome.panel)
            .onAppear { draft = profile }
            .onDisappear { draft.secret = ""; uri = "" }
    }
}

struct AuthenticatorSidebarPreview:View {
    let profile:AuthenticatorProfile
    let compact:Bool
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var prefs = AppPreferences.shared

    var body:some View {
        #if WORKSPACE_BASELINE
        Text(String(repeating:"•",count:profile.digits))
            .font(.system(size:(compact ? 12 : 14)+prefs.interfaceSize,weight:.medium,design:.monospaced))
            .fixedSize()
            .accessibilityLabel(Text(L("验证码")))
        #else
        TimelineView(.periodic(from:.now,by:1)) { context in
            let result = phase == .active ? try? Core.call(["op":"authenticator_code","item":profile.json,"timestamp":Int(context.date.timeIntervalSince1970)]) : nil
            let remaining = result?["remaining"] as? Int ?? 0
            let tint:Color = remaining <= 5 && result != nil ? .yellow : .primary
            Text(result?["code"] as? String ?? String(repeating:"•",count:profile.digits))
                .font(.system(size:(compact ? 12 : 14)+prefs.interfaceSize,weight:.medium,design:.monospaced))
                .monospacedDigit()
                .foregroundStyle(tint)
            .fixedSize()
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(Text(L("验证码")))
            .accessibilityValue(Text(result?["code"] as? String ?? "–"))
        }
        #endif
    }
}

struct AuthenticatorPanel:View {
    let profile:AuthenticatorProfile
    let edit:()->Void
    @Environment(\.scenePhase) private var phase
    @State private var copied = false
    @State private var qrImage:NSImage?
    @State private var qrError = ""
    var body:some View {
        #if WORKSPACE_BASELINE
        VStack(spacing:18) {
            Image(systemName:"number.circle").font(.system(size:42)).foregroundStyle(Chrome.mint)
            Text(profile.name).font(.title2)
            Text(profile.account).foregroundStyle(Chrome.secondary)
            Text(String(repeating:"•",count:profile.digits))
                .font(.system(size:48,weight:.medium,design:.monospaced))
                .textSelection(.disabled)
            ProgressView(value:0,total:Double(profile.period)).frame(width:230)
            Text(L("剩余 {0} 秒","0")).monospacedDigit().foregroundStyle(Chrome.secondary)
            Button(L("复制验证码")) {}.disabled(true)
            Button(L("生成二维码")) {}.disabled(true)
            Button(L("编辑验证器"),action:edit)
            Text(L("验证码由设备时间生成。密钥随加密工作区同步。"))
                .font(.caption).foregroundStyle(Chrome.secondary)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        #else
        TimelineView(.periodic(from:.now,by:1)) { context in
            let result = phase == .active ? try? Core.call(["op":"authenticator_code","item":profile.json,"timestamp":Int(context.date.timeIntervalSince1970)]) : nil
            VStack(spacing:18) {
                Image(systemName:"number.circle").font(.system(size:42)).foregroundStyle(Chrome.mint)
                Text(profile.name).font(.title2)
                Text(profile.account).foregroundStyle(Chrome.secondary)
                Text(result?["code"] as? String ?? "••••••").font(.system(size:48,weight:.medium,design:.monospaced)).textSelection(.disabled)
                ProgressView(value:Double(result?["remaining"] as? Int ?? 0),total:Double(profile.period)).frame(width:230)
                Text(L("剩余 {0} 秒",String(result?["remaining"] as? Int ?? 0))).monospacedDigit().foregroundStyle(Chrome.secondary)
                Button(copied ? L("已复制") : L("复制验证码")) {
                    // Recompute at click time so a rollover cannot copy an expired code.
                    guard let fresh = try? Core.call(["op":"authenticator_code","item":profile.json]),let code = fresh["code"] as? String else { return }
                    let board = NSPasteboard.general
                    board.clearContents(); board.setString(code,forType:.string)
                    let change = board.changeCount
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline:.now()+2) { copied = false }
                    DispatchQueue.main.asyncAfter(deadline:.now()+30) { if board.changeCount == change { board.clearContents() } }
                }.disabled(result == nil)
                Button(L("生成二维码")) {
                    do { qrImage = try AuthenticatorQR.generate(profile); qrError = "" }
                    catch { qrError = error.localizedDescription }
                }
                if !qrError.isEmpty { Text(Localization.message(qrError)).foregroundStyle(.orange) }
                Button(L("编辑验证器"),action:edit)
                Text(L("验证码由设备时间生成。密钥随加密工作区同步。"))
                    .font(.caption).foregroundStyle(Chrome.secondary)
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
        .sheet(isPresented:Binding(get:{ qrImage != nil },set:{ if !$0 { qrImage = nil } })) {
            VStack(spacing:16) {
                Text(L("验证器二维码")).font(.title2)
                Text(profile.name)
                if let qrImage { Image(nsImage:qrImage).interpolation(.none).resizable().scaledToFit().frame(width:320,height:320) }
                Text(L("请使用其他验证器扫描。二维码包含密钥，请勿分享给他人。"))
                    .font(.caption).foregroundStyle(Chrome.secondary)
                Button(L("关闭")) { qrImage = nil }.keyboardShortcut(.cancelAction)
            }.padding(26)
        }
        .onChange(of:phase) { _, value in if value != .active { qrImage = nil } }
        .onDisappear { qrImage = nil }
        #endif
    }
}
