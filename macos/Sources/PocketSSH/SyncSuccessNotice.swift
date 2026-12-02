import AppKit
import SwiftUI

private final class SuccessPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
@MainActor enum SyncSuccessNotice {
    private static var panel: NSPanel?
    private static var dismiss: DispatchWorkItem?
    static func show() {
        dismiss?.cancel(); panel?.close()
        let notice = SuccessPanel(contentRect:NSRect(x:0,y:0,width:190,height:56),
                                  styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        notice.isReleasedWhenClosed = false
        notice.isOpaque = false; notice.backgroundColor = .clear
        notice.hasShadow = true; notice.level = .modalPanel; notice.ignoresMouseEvents = true
        notice.contentView = NSHostingView(rootView:
            Label(L("同步成功"),systemImage:"checkmark.circle.fill")
                .font(.system(size:15,weight:.medium)).foregroundStyle(.white)
                .padding(16).frame(width:190,height:56)
                .background(Color(red:0.12,green:0.30,blue:0.25),in:RoundedRectangle(cornerRadius:12)))
        let area = NSApplication.shared.keyWindow?.frame ?? NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:800,height:600)
        notice.setFrameOrigin(NSPoint(x:area.midX - 95,y:area.maxY - 120))
        panel = notice; notice.orderFront(nil)
        let item = DispatchWorkItem { [weak notice] in notice?.close() }
        dismiss = item
        DispatchQueue.main.asyncAfter(deadline:.now()+2,execute:item)
    }
}
