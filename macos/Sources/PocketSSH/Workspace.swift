import SwiftUI
import AppKit

enum Chrome {
    private static var light: Bool { AppPreferences.shared.isLight }
    private static func color(_ value:Int) -> Color { Color(red:Double((value >> 16) & 255)/255,green:Double((value >> 8) & 255)/255,blue:Double(value & 255)/255) }
    static var background: Color { color(light ? 0xf3f3f7 : 0x121920) }
    static var sidebar: Color { color(light ? 0xf8f8fb : 0x1c252e) }
    static var terminal: Color { color(light ? 0xfafbf7 : 0x121920) }
    static var panel: Color { color(light ? 0xffffff : 0x222e36) }
    static var primary: Color { color(light ? 0x202326 : 0xe6e6e6) }
    static var stroke: Color { light ? color(0xe4e5ea) : Color.white.opacity(0.1) }
    static var secondary: Color { color(light ? 0x686b7c : 0x8a96a6) }
    static var mint: Color { color(light ? 0x4d7d2d : 0x78d9b8) }
    static func hostColor(_ name:String) -> Color {
        let index = name.utf8.reduce(0) { ($0 + Int($1)) % 3 }
        return color((light ? [0x568bcc,0x8870c9,0x389da2] : [0x7aa5d8,0xa18bd4,0x70bec2])[index])
    }
    static var onAccent: Color { light ? .white : background }
}

struct AccentButton: ButtonStyle {
    var primary = true
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:12,weight:.semibold)).padding(.horizontal,15).padding(.vertical,10)
            .foregroundStyle(primary ? Chrome.onAccent : Chrome.primary)
            .background(primary ? Chrome.mint.opacity(configuration.isPressed ? 0.7 : 1) : Chrome.primary.opacity(configuration.isPressed ? 0.10 : 0.055),in:RoundedRectangle(cornerRadius:8))
    }
}
struct Workspace: View {
    @Environment(\.locale) private var uiLocale
    @ObservedObject private var model = WorkspaceModel.shared
    @ObservedObject private var prefs = AppPreferences.shared
    @Environment(\.openSettings) private var openSettings
    @ObservedObject private var autoSync = AutoSync.shared
    @State private var connecting: Host?
    @State private var query = ""
    @State private var selectedHost: UUID?
    @State private var collapsedGroups: Set<String> = []
    @FocusState private var searchFocused: Bool
    @FocusState private var treeFocused: Bool
    private var filtered: [Host] {
        model.hosts.filter { query.isEmpty || "\($0.name) \($0.address) \($0.user) \($0.group)".localizedCaseInsensitiveContains(query) }
    }
    private var groups: [String] { Array(Set(filtered.map(\.group))).sorted() }
    private func newHost() { connecting = Host(name:"",address:"",user:"",port:22) }
    private func focusTerminal() {
        searchFocused = false
        if model.tabs.isEmpty {
            if let host = filtered.first(where: { $0.id == selectedHost }) {
                collapsedGroups.remove(host.group)
            } else { selectedHost = visibleHosts.first?.id }
            treeFocused = true
        } else {
            treeFocused = false
            model.focusSelected()
        }
    }
    private func openHost(_ host: Host) {
        selectedHost = host.id
        searchFocused = false
        if let credential = host.credential, !credential.password.isEmpty || !credential.pem.isEmpty {
            model.connect(host,credential:credential,save:false,remember:true)
        } else { connecting = host }
    }
    private func connectSelected() {
        if let host = visibleHosts.first(where: { $0.id == selectedHost }) { openHost(host) }
    }
    private var visibleHosts: [Host] {
        groups.filter { !query.isEmpty || !collapsedGroups.contains($0) }.flatMap { group in
            filtered.filter { $0.group == group }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
    private func selectHost(_ host: Host) {
        selectedHost = host.id; searchFocused = false; treeFocused = true
    }
    private func moveHost(_ direction: Int, keepSearchFocus: Bool = false) -> KeyPress.Result {
        let hosts = visibleHosts
        guard !hosts.isEmpty else { return keepSearchFocus ? .handled : .ignored }
        let index = hosts.firstIndex(where: { $0.id == selectedHost })
        let next = index.map { min(hosts.count - 1,max(0,$0 + direction)) } ?? (direction > 0 ? 0 : hosts.count - 1)
        if keepSearchFocus { selectedHost = hosts[next].id }
        else { selectHost(hosts[next]) }
        return .handled
    }
    private var searchHasMarkedText: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }
    private func updateSearchSelection() {
        if query.isEmpty, let host = model.hosts.first(where: { $0.id == selectedHost }) {
            collapsedGroups.remove(host.group)
        } else {
            selectedHost = visibleHosts.first?.id
        }
    }
    private func switchSession(_ direction: Int) {
        let tabs = model.tabs
        guard !tabs.isEmpty else { return }
        let index = tabs.firstIndex(where: { $0.id == model.selected })
        let next = index.map { ($0 + direction + tabs.count) % tabs.count } ?? 0
        model.selected = tabs[next].id
        focusTerminal()
    }
    private func expanded(_ group: String) -> Binding<Bool> {
        Binding(get: { !query.isEmpty || !collapsedGroups.contains(group) }, set: { value in
            if value { collapsedGroups.remove(group) } else { collapsedGroups.insert(group) }
        })
    }
    private func hostRow(_ host: Host) -> some View {
        HStack(spacing:12) {
            Image(systemName:"server.rack").font(.system(size:16,weight:.medium)).foregroundStyle(Chrome.hostColor(host.name))
                .frame(width:30,height:30).background(Chrome.hostColor(host.name).opacity(0.18),in:RoundedRectangle(cornerRadius:7))
            Text(host.name).fontWeight(selectedHost == host.id ? .semibold : .regular).lineLimit(1)
            Spacer(minLength:4)
            if model.tabs.contains(where: { $0.host.id == host.id && !$0.closed && $0.status == "已连接" }) {
                Circle().fill(Chrome.mint).frame(width:8,height:8).accessibilityLabel(L("已连接"))
            }
        }.font(.system(size:14 + prefs.interfaceSize)).padding(.horizontal,12).frame(height:46)
            .background(selectedHost == host.id ? Chrome.mint.opacity(0.16) : .clear,in:RoundedRectangle(cornerRadius:10))
            .contentShape(RoundedRectangle(cornerRadius:10)).id(host.id)
            .help(L("{0}@{1}:{2} · 双击连接" ,host.user,host.address,host.port))
            .overlay(RoundedRectangle(cornerRadius:10).stroke(treeFocused && selectedHost == host.id ? Chrome.mint : .clear,lineWidth:2))
            .accessibilityAddTraits(selectedHost == host.id ? [.isSelected] : [])
            .onTapGesture(count:2) { openHost(host) }
            .simultaneousGesture(TapGesture().onEnded { selectHost(host) })
            .contextMenu {
                Button(L("连接")) { openHost(host) }
                Button(L("编辑连接…")) { connecting = host }
            }
    }
    private var hostTree: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:4) {
                    ForEach(groups,id: \.self) { group in
                        Button { expanded(group).wrappedValue.toggle() } label: {
                            HStack(spacing:10) {
                                Image(systemName:expanded(group).wrappedValue ? "chevron.down" : "chevron.right").font(.system(size:11,weight:.semibold)).frame(width:12)
                                Text(group == "未分组" ? L("未分组") : group).lineLimit(1)
                                Spacer(minLength:0)
                            }.font(.system(size:14 + prefs.interfaceSize,weight:.semibold)).padding(.horizontal,6).frame(height:38).contentShape(Rectangle())
                        }.buttonStyle(.plain).padding(.top,12)
                        if expanded(group).wrappedValue {
                            ForEach(filtered.filter { $0.group == group }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { host in
                                hostRow(host)
                            }
                        }
                    }
                }.padding(.horizontal,16).padding(.top,4).padding(.bottom,16)
            }.focusable().focusEffectDisabled().focused($treeFocused)
                .onKeyPress(.upArrow) { moveHost(-1) }
                .onKeyPress(.downArrow) { moveHost(1) }
                .onKeyPress(.leftArrow) {
                    guard let host = model.hosts.first(where: { $0.id == selectedHost }) else { return .ignored }
                    collapsedGroups.insert(host.group); return .handled
                }
                .onKeyPress(.rightArrow) {
                    guard let host = model.hosts.first(where: { $0.id == selectedHost }) else { return .ignored }
                    collapsedGroups.remove(host.group); return .handled
                }
                .onChange(of:selectedHost) { _,id in if treeFocused || searchFocused, let id { proxy.scrollTo(id) } }
                .onChange(of:visibleHosts.map(\.id)) { _,_ in
                    if searchFocused, let id = selectedHost { proxy.scrollTo(id) }
                }
                .onKeyPress(.return) { connectSelected(); return .handled }
                .overlay {
                    if filtered.isEmpty {
                        Text(query.isEmpty ? L("暂无主机，点击 + 添加") : L("没有匹配的主机"))
                            .font(.system(size:13 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary).allowsHitTesting(false)
                    }
                }
        }
    }
    private var sidebar: some View {
        VStack(spacing:0) {
            HStack {
                Text(L("主机")).font(.system(size:23 + prefs.interfaceSize,weight:.bold))
                Spacer()
                Button(action:newHost) { Image(systemName:"plus").font(.system(size:12,weight:.semibold)).foregroundStyle(Chrome.onAccent).frame(width:30,height:30).background(Chrome.mint,in:RoundedRectangle(cornerRadius:7)) }.buttonStyle(.plain).keyboardShortcut("n",modifiers:.command).help(L("新建连接（⌘N）"))
            }.padding(.horizontal,20).frame(height:62)
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(Chrome.secondary)
                TextField(L("搜索主机或分组"),text:$query).textFieldStyle(.plain).focused($searchFocused)
                    .onChange(of:query) { _,_ in updateSearchSelection() }
                    .onKeyPress(.upArrow,phases:[.down,.repeat]) { _ in
                        guard !searchHasMarkedText else { return .ignored }
                        return moveHost(-1,keepSearchFocus:true)
                    }
                    .onKeyPress(.downArrow,phases:[.down,.repeat]) { _ in
                        guard !searchHasMarkedText else { return .ignored }
                        return moveHost(1,keepSearchFocus:true)
                    }
                    .onKeyPress(.return) {
                        guard !searchHasMarkedText else { return .ignored }
                        connectSelected(); return .handled
                    }
                if !query.isEmpty { Button { query = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain) }
            }.font(.system(size:12 + prefs.interfaceSize)).padding(.horizontal,12).frame(height:38).background(Chrome.background,in:RoundedRectangle(cornerRadius:10)).overlay(RoundedRectangle(cornerRadius:10).stroke(Chrome.stroke,lineWidth:1)).padding(.horizontal,16).padding(.bottom,8)
            hostTree
            Divider()
            HStack(spacing:0) {
                Button { openSettings() } label: { Label(L("设置"),systemImage:"gearshape").frame(maxWidth:.infinity) }
                Divider().frame(height:18)
                Button { prefs.section = "同步"; openSettings() } label: {
                    HStack(spacing:8) { Image(systemName:"arrow.triangle.2.circlepath").foregroundStyle(Chrome.mint); Text(L("同步")) }.frame(maxWidth:.infinity)
                }.help(autoSync.status.isEmpty ? L("同步设置") : Localization.message(autoSync.status))
            }.buttonStyle(.plain).font(.system(size:13 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary).frame(height:48)

        }.frame(minWidth:220,idealWidth:280,maxWidth:380).background(Chrome.sidebar)
    }
    private var topbar: some View {
        HStack(spacing:8) {
            if model.tabs.isEmpty {
                Label(L("会话"),systemImage:"terminal").foregroundStyle(Chrome.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing:8) {
                            ForEach(model.tabs) { tab in
                                SessionTab(session:tab,selected:model.selected == tab.id,select: {
                                    model.selected = tab.id; focusTerminal()
                                },close: { model.close(tab) }).id(tab.id)
                            }
                        }
                    }
                    .onChange(of:model.selected) { _,id in
                        if let id { proxy.scrollTo(id,anchor:.center) }
                    }
                    .onChange(of:model.tabs.count) { _,_ in
                        if let id = model.selected { proxy.scrollTo(id,anchor:.center) }
                    }
                    .onAppear { if let id = model.selected { proxy.scrollTo(id,anchor:.center) } }
                }
            }
            Spacer(minLength:0)
        }.padding(.horizontal,10).frame(height:54).background(Chrome.sidebar)
    }
    private var sessions: some View {
        VStack(spacing:0) {
            if let session = model.tabs.first(where: { $0.id == model.selected }) {
                SessionPanel(session:session,reconnect: {
                    session.disconnect()
                    openHost(model.hosts.first(where: { $0.id == session.host.id }) ?? session.host)
                }).id(session.id)
            } else {
                VStack(spacing:14) {
                    Image(systemName:"terminal").font(.system(size:32 + prefs.interfaceSize,weight:.light)).foregroundStyle(Chrome.mint)
                    Text(L("没有打开的会话")).font(.system(size:18 + prefs.interfaceSize))
                    Text(model.hosts.isEmpty ? L("添加第一台 SSH 主机，开始终端会话。") : L("双击左侧主机，或选中后按回车连接。")).font(.system(size:12 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary)
                    if model.hosts.isEmpty { Button(L("新建连接"),action:newHost).buttonStyle(AccentButton()) }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
    }
    var body: some View {
        let _ = uiLocale
        HSplitView {
            sidebar
            VStack(spacing:0) {
                topbar
                Divider()
                sessions
                HStack {
                    Spacer(); Text("SSH · UTF-8"); Divider().frame(height:12); Text(L("{0} 个会话" ,model.tabs.count))
                }.font(.system(size:11 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary).padding(.horizontal,18).frame(height:34).background(Chrome.sidebar).overlay(alignment:.top) { Chrome.stroke.frame(height:1) }
            }.frame(minWidth:600,maxWidth:.infinity,maxHeight:.infinity)
        }.background(Chrome.background).foregroundStyle(Chrome.primary).tint(Chrome.mint).frame(minWidth:900,minHeight:600)
            .background(SessionWindowShortcuts(closeSession: {
                guard let tab = model.tabs.first(where: { $0.id == model.selected }) ?? model.tabs.last else { return false }
                model.close(tab)
                return true
            },switchSession:switchSession).frame(width:0,height:0))
            .background(Button("") { searchFocused = true }.keyboardShortcut("f",modifiers:.command).hidden())
            .background(Button("") { treeFocused = false; searchFocused = true }.keyboardShortcut("i",modifiers:.command).hidden())
            .sheet(item:$connecting,onDismiss:focusTerminal) { host in
                ConnectSheet(host:host) { h,c,s,r in model.connect(h,credential:c,save:s,remember:r) }.preferredColorScheme(prefs.scheme)
            }
            .alert("PocketSSH",isPresented:Binding(get:{ !model.message.isEmpty },set:{ if !$0 { model.message = "" } })) {
                if let host = model.failedConnection {
                    Button(L("编辑连接…")) { model.message = ""; model.failedConnection = nil; connecting = host }
                }
                Button(L("确定")) { model.message = ""; model.failedConnection = nil; focusTerminal() }
            } message: { Text(Localization.message(model.message)) }
            .onChange(of:model.selected) { _,_ in focusTerminal() }
            .onChange(of:model.tabs.count) { _,count in if count == 0 { focusTerminal() } }
            .onReceive(autoSync.$revision.dropFirst()) { _ in
                do { if let data = try Vault.read("hosts.v1") { model.hosts = try JSONDecoder().decode([Host].self,from:data) } }
                catch { model.message = L("同步资料读取失败，原资料已保留") }
            }
            .task(id:model.selected) { model.load(); autoSync.startIfNeeded(); await model.observeChanges() }
            .onDisappear { for tab in model.tabs { tab.disconnect() } }
    }
}
struct SessionTab:View {
    @Environment(\.locale) private var uiLocale
    @ObservedObject private var prefs = AppPreferences.shared
    @ObservedObject var session:SessionModel
    let selected:Bool;let select:()->Void;let close:()->Void
    var body:some View {
        let _ = uiLocale
        HStack(spacing:9) {Button(action:select){HStack(spacing:7){SessionStatusMark(session:session);Text(session.host.name).lineLimit(1).help("\(session.host.name) · \(session.host.user)@\(session.host.address):\(session.host.port)")}};Button(action:close){Image(systemName:"xmark").font(.system(size:9)).frame(width:24,height:28).contentShape(Rectangle())}.help(L("关闭会话")).accessibilityLabel(L("关闭 {0} 会话",session.host.name))}.buttonStyle(.plain).font(.system(size:14 + prefs.interfaceSize)).padding(.horizontal,16).frame(height:38).background(selected ? Chrome.mint.opacity(0.16) : Chrome.primary.opacity(0.035),in:RoundedRectangle(cornerRadius:7)).overlay(alignment:.bottom){if selected {Rectangle().fill(Chrome.mint).frame(height:2).padding(.horizontal,10)}}
    }
}

struct FieldCaption<Content:View>:View {
    @Environment(\.locale) private var uiLocale
    let title:String
    @ViewBuilder let content:()->Content
    init(_ title:String,@ViewBuilder content:@escaping ()->Content) {self.title=title;self.content=content}
    var body:some View {
        let _ = uiLocale
        VStack(alignment:.leading,spacing:7){Text(title).font(.system(size:10,weight:.medium)).foregroundStyle(Chrome.secondary);content()}.frame(maxWidth:.infinity,alignment:.leading)}
}
struct SheetHeading:View {
    @Environment(\.locale) private var uiLocale
    let title:String;let subtitle:String;let symbol:String
    var body:some View {
        let _ = uiLocale
        HStack(spacing:13){Image(systemName:symbol).font(.system(size:20)).foregroundStyle(Chrome.mint).frame(width:45,height:45).background(Chrome.mint.opacity(0.08),in:RoundedRectangle(cornerRadius:12));VStack(alignment:.leading,spacing:5){Text(title).font(.system(size:21,weight:.semibold));Text(subtitle).font(.system(size:11)).foregroundStyle(Chrome.secondary)}}.padding(.bottom,9)}
}

struct SessionStatusMark: View {
    @Environment(\.locale) private var uiLocale
    @ObservedObject var session: SessionModel
    var body: some View {
        let _ = uiLocale
        if session.status == "已连接" {
            Image(systemName:"circle.fill").foregroundStyle(Chrome.mint).font(.system(size:8))
        } else if session.closed || session.snapshot["ended"] as? Bool == true {
            Image(systemName:session.status == "已断开" ? "circle" : "exclamationmark.triangle")
                .foregroundStyle(Chrome.secondary).font(.caption)
        } else {
            ProgressView().controlSize(.mini)
        }
    }
}
