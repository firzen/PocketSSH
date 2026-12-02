import SwiftUI
import AppKit

extension SessionModel {
    var zmodem: [String:Any] { snapshot["zmodem"] as? [String:Any] ?? [:] }
    var zmodemActive: Bool { ["choose","active","cancelling"].contains(zmodem["phase"] as? String ?? "") }
    func cancelZmodem() {
        _ = try? Core.call(["op":"zmodem","id":handle,"serial":zmodem["serial"] ?? 0,"action":"cancel"])
    }
}

extension WorkspaceModel {
    func offerZmodem(_ tab: SessionModel) {
        let state = tab.zmodem
        let serial = state["serial"] as? UInt64 ?? 0
        guard state["phase"] as? String == "choose", serial != tab.zmodemPrompt, !zmodemPicker else { return }
        tab.zmodemPrompt = serial; zmodemPicker = true
        let sending = state["direction"] as? String == "send"
        let panel = NSOpenPanel()
        panel.title = L(sending ? "ZMODEM 上传：选择文件" : "ZMODEM 下载：选择目录")
        panel.canChooseDirectories = !sending; panel.canChooseFiles = sending
        panel.allowsMultipleSelection = sending; panel.canCreateDirectories = !sending
        panel.begin { [weak self, weak tab] response in
            Task { @MainActor in
                guard let self else { return }; self.zmodemPicker = false
                guard let tab, !tab.closed else { return }
                tab.focusRequest = UUID()
                do {
                    if response == .OK {
                        var request: [String:Any] = ["op":"zmodem","id":tab.handle,"serial":serial,"action":"start"]
                        if sending { request["files"] = panel.urls.map(\.path) }
                        else { request["directory"] = panel.url?.path ?? "" }
                        _ = try Core.call(request)
                    } else { _ = try Core.call(["op":"zmodem","id":tab.handle,"serial":serial,"action":"cancel"]) }
                } catch { self.message = error.localizedDescription }
                await self.poll()
            }
        }
    }
}

struct ZmodemStatus: View {
    @ObservedObject var session: SessionModel
    var body: some View {
        let state = session.zmodem
        let phase = state["phase"] as? String ?? "idle"
        if phase != "idle" && state["serial"] as? UInt64 != session.zmodemDismissed {
            HStack(spacing:10) {
                if phase == "choose" { Text(L("等待选择 ZMODEM 文件或目录")) }
                else if phase == "active" {
                    Text("ZMODEM · \(state["name"] as? String ?? "")").lineLimit(1)
                    let total = (state["total"] as? Double) ?? 0
                    let bytes = (state["bytes"] as? Double) ?? 0
                    ProgressView(value:total > 0 ? min(1,bytes/total) : 0).frame(width:100)
                    Text("\(Int(bytes)) / \(Int(total)) B").monospacedDigit()
                } else {
                    Text(Localization.message(state["message"] as? String ?? ""))
                    if let count = state["completed"] as? Int, count > 0 { Text(L("已完成 {0} 个文件",count)) }
                }
                Spacer()
                if session.zmodemActive { Button(L("取消传输")) { session.cancelZmodem() } }
                else { Button(L("关闭")) { session.zmodemDismissed = state["serial"] as? UInt64 ?? 0 } }
            }.font(.caption).padding(8)
        }
    }
}
