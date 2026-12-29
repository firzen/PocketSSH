import SwiftUI

enum SidebarLayout {
    static let key = "workspace.directoryMode"
    static let rowHeight:CGFloat = 28
    static let inset:CGFloat = 8
}

struct SidebarProjectRow<Status:View>:View {
    let item:WorkspaceItem
    let selected:Bool
    let focused:Bool
    let directory:Bool
    var match:String? = nil
    @ViewBuilder let status:() -> Status
    @ObservedObject private var prefs = AppPreferences.shared
    @AppStorage("workspace.categoryView") private var categoryView = false
    @State private var hovered = false

    private var symbol:String {
        switch item {
        case .ssh: "server.rack"
        case .postgres: "cylinder"
        case .note: "note.text"
        case .authenticator: "number.circle"
        }
    }
    private var color:Color {
        switch item {
        case .ssh: Chrome.ssh
        case .postgres: Chrome.database
        case .note: Chrome.mint
        case .authenticator: Chrome.mint
        }
    }
    private var detail:String {
        switch item {
        case .ssh(let host): return "\(host.user)@\(host.address):\(host.port)"
        case .postgres(let p): return "\(p.engineName) · \(p.database) · \(p.host):\(p.port)"
        case .authenticator(let a): return "TOTP · " + a.account
        case .note(let n): return "Markdown · " + n.modified.formatted(date:.abbreviated,time:.shortened)
        }
    }
    var body:some View {
        HStack(spacing:7) {
            Image(systemName:symbol).font(.system(size:14,weight:.regular))
                .foregroundStyle(color).frame(width:16,height:16)
            VStack(alignment:.leading,spacing:2) {
                Text(item.name).font(.system(size:13+prefs.interfaceSize,weight:selected ? .semibold : .regular))
                    .lineLimit(1)
                if !directory {
                    Text((match ?? detail) + (categoryView ? " · " + (item.group == "未分组" ? L("未分组") : item.group) : "")).font(.system(size:11+prefs.interfaceSize))
                        .foregroundStyle(Chrome.secondary).lineLimit(1).truncationMode(match == nil ? .middle : .tail)
                }
            }
            Spacer(minLength:0)
            if case .authenticator(let profile) = item {
                AuthenticatorSidebarPreview(profile:profile,compact:directory)
            }
            status()
        }
        .padding(.leading,32).padding(.trailing,8)
        .frame(height:directory ? SidebarLayout.rowHeight : 46)
        .overlay(alignment:.leading) {
            Rectangle().fill(Chrome.secondary.opacity(0.20)).frame(width:1).padding(.leading,18)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .background(selected ? Chrome.mint.opacity(0.15) : hovered ? Chrome.secondary.opacity(0.09) : .clear,
                    in:RoundedRectangle(cornerRadius:5))
        .overlay(RoundedRectangle(cornerRadius:5).stroke(focused && selected ? Chrome.mint : .clear,lineWidth:1))
        .onHover { hovered=$0 }
        .help([item.name,detail,match].compactMap { $0 }.joined(separator:"\n"))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct SidebarFolder<Add:View,Actions:View>:View {
    let name:String
    var category:Bool = false
    let count:Int
    let collapsed:Bool
    let selected:Bool
    let focused:Bool
    let toggle:() -> Void
    @ViewBuilder let add:() -> Add
    @ViewBuilder let actions:() -> Actions
    @ObservedObject private var prefs = AppPreferences.shared
    @State private var hovered=false
    private var title:String { category || name == "未分组" ? L(name) : name }
    var body:some View {
        HStack(spacing:0) {
            Button(action:toggle) {
                HStack(spacing:5) {
                    Image(systemName:collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size:10,weight:.semibold)).frame(width:12).foregroundStyle(Chrome.secondary)
                    Image(systemName:collapsed ? "folder" : "folder.fill")
                        .font(.system(size:13)).frame(width:16).foregroundStyle(Chrome.secondary)
                    Text(title).font(.system(size:13+prefs.interfaceSize,weight:.semibold)).lineLimit(1)
                    Spacer(minLength:0)
                }.padding(.leading,5).frame(height:SidebarLayout.rowHeight).contentShape(Rectangle())
            }.buttonStyle(.plain).focusable(false)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityValue(Text(String(count)))
                .help(title)
            if hovered {
                Menu { add() } label: { Image(systemName:"plus").frame(width:24,height:26) }
                    .fixedSize().help(L("新建项目")).accessibilityLabel(L("新建项目"))
                Menu { actions() } label: { Image(systemName:"ellipsis").frame(width:24,height:26) }
                    .fixedSize().help(L("分组操作")).accessibilityLabel(L("分组操作"))
            } else {
                Text(String(count)).font(.system(size:11+prefs.interfaceSize)).monospacedDigit()
                    .foregroundStyle(Chrome.secondary).padding(.trailing,8)
                    .frame(width:48,alignment:.trailing).accessibilityHidden(true)
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .frame(height:SidebarLayout.rowHeight)
        .background(selected ? Chrome.mint.opacity(0.13) : hovered ? Chrome.secondary.opacity(0.09) : .clear,
                    in:RoundedRectangle(cornerRadius:5))
        .overlay(RoundedRectangle(cornerRadius:5).stroke(focused && selected ? Chrome.mint : .clear,lineWidth:1))
        .contentShape(Rectangle())
        .onHover { hovered=$0 }
        .contextMenu { add(); Divider(); actions() }
    }
}
