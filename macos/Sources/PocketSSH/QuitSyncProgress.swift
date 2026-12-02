import SwiftUI
import AppKit

@MainActor final class QuitSyncProgress {
    private var panel: NSPanel?
    func show() {
        guard panel == nil else { return }
        let window = NSPanel(contentRect:NSRect(x:0,y:0,width:440,height:200),styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        window.title="正在退出 PocketSSH"
        window.titlebarAppearsTransparent=true
        window.isReleasedWhenClosed=false
        window.level = .floating
        window.contentView=NSHostingView(rootView:QuitSyncProgressView())
        if let parent=NSApp.keyWindow ?? NSApp.mainWindow {
            window.setFrameOrigin(NSPoint(x:parent.frame.midX-220,y:parent.frame.midY-100))
        } else {window.center()}
        panel=window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    func close() {panel?.close();panel=nil}
}
private struct QuitSyncProgressView:View {
    @ObservedObject private var sync=AutoSync.shared
    var body:some View {
        VStack(spacing:16) {
            ProgressView().controlSize(.large)
            Text("正在同步，即将退出").font(.system(size:20,weight:.semibold))
            Text("同步完成后将自动退出，请稍候。").font(.system(size:13)).foregroundStyle(.secondary)
            Text(sync.busy ? "正在保存云端资料…" : "正在准备退出…").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(20)
    }
}
