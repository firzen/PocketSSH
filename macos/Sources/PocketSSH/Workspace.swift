import SwiftUI
import AppKit

enum Chrome {
    static var background: Color { Color(red:0.071,green:0.098,blue:0.125) }
    static var sidebar: Color { Color(red:0.110,green:0.145,blue:0.18) }
    static var panel: Color { Color(red:0.135,green:0.18,blue:0.21) }
    static var primary: Color { .white.opacity(0.9) }
    static var stroke: Color { primary.opacity(0.1) }
    static var secondary: Color { Color(red:0.54,green:0.59,blue:0.65) }
    static var mint: Color { Color(red:0.47,green:0.85,blue:0.72) }
}

struct AccentButton: ButtonStyle {
    var primary = true
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:12,weight:.semibold)).padding(.horizontal,15).padding(.vertical,10)
            .foregroundStyle(primary ? Chrome.background : Chrome.primary)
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
        if let host = model.hosts.first(where: { $0.id == selectedHost }) { openHost(host) }
    }
    private var visibleHosts: [Host] {
        groups.filter { !query.isEmpty || !collapsedGroups.contains($0) }.flatMap { group in
            filtered.filter { $0.group == group }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
    private func selectHost(_ host: Host) {
        selectedHost = host.id; searchFocused = false; treeFocused = true
    }
    private func moveHost(_ direction: Int) -> KeyPress.Result {
        let hosts = visibleHosts
        guard !hosts.isEmpty else { return .ignored }
        let index = hosts.firstIndex(where: { $0.id == selectedHost })
        let next = index.map { min(hosts.count - 1,max(0,$0 + direction)) } ?? (direction > 0 ? 0 : hosts.count - 1)
        selectHost(hosts[next])
        return .handled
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
        HStack(spacing:8) {
            Image(systemName:"terminal").foregroundStyle(Chrome.secondary).frame(width:17)
            Text(host.name).lineLimit(1)
            Spacer(minLength:4)
            if model.tabs.contains(where: { $0.id == model.selected && $0.host.id == host.id }) {
                Image(systemName:"arrow.right").font(.system(size:10 + prefs.interfaceSize)).foregroundStyle(Chrome.mint)
            }
        }.font(.system(size:12 + prefs.interfaceSize)).padding(.vertical,3).contentShape(Rectangle())
            .tag(host.id).help(L("{0}@{1}:{2} · 双击连接" ,host.user,host.address,host.port))
            .onTapGesture(count:2) { openHost(host) }
            .simultaneousGesture(TapGesture().onEnded { selectHost(host) })
            .listRowBackground(selectedHost == host.id ? Chrome.mint.opacity(0.16) : Color.clear)
            .contextMenu {
                Button(L("连接")) { openHost(host) }
                Button(L("编辑连接…")) { connecting = host }
            }
    }
    private var hostTree: some View {
        ScrollViewReader { proxy in
        List(selection:$selectedHost) {
            ForEach(groups,id: \.self) { group in
                DisclosureGroup(isExpanded:expanded(group)) {
                    ForEach(filtered.filter { $0.group == group }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { host in
                        hostRow(host)
                    }
                } label: {
                    Label(group == "未分组" ? L("未分组") : group,systemImage:"folder").font(.system(size:12 + prefs.interfaceSize,weight:.medium))
                }
            }
        }.listStyle(.sidebar).scrollContentBackground(.hidden).focused($treeFocused)
            .onKeyPress(.upArrow) { moveHost(-1) }
            .onKeyPress(.downArrow) { moveHost(1) }
            .onChange(of:selectedHost) { _,id in if treeFocused, let id { proxy.scrollTo(id) } }
            .onKeyPress(.return) { connectSelected(); return .handled }
            .overlay {
                if filtered.isEmpty {
                    Text(query.isEmpty ? L("暂无主机，点击 + 添加") : L("没有匹配的主机"))
                        .font(.system(size:12 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary).allowsHitTesting(false)
                }
            }
    }
    }
    private var sidebar: some View {
        VStack(spacing:0) {
            HStack {
                Label(L("主机"),systemImage:"server.rack").font(.system(size:12 + prefs.interfaceSize,weight:.semibold))
                Spacer()
                Button(action:newHost) { Image(systemName:"plus") }.buttonStyle(.plain).keyboardShortcut("n",modifiers:.command).help(L("新建连接（⌘N）"))
            }.padding(.horizontal,14).frame(height:44)
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(Chrome.secondary)
                TextField(L("搜索主机或分组"),text:$query).textFieldStyle(.plain).focused($searchFocused)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain) }
            }.font(.system(size:11 + prefs.interfaceSize)).padding(8).background(Chrome.background,in:RoundedRectangle(cornerRadius:5)).padding(.horizontal,10).padding(.bottom,8)
            Divider()
            hostTree
            Divider()
            HStack {
                Button(action:connectSelected) { Label(L("连接所选主机"),systemImage:"play.fill") }.disabled(selectedHost == nil)
                Spacer()
            }.buttonStyle(.borderless).font(.system(size:12 + prefs.interfaceSize)).padding(12)
        }.frame(minWidth:220,idealWidth:260,maxWidth:380).background(Chrome.sidebar)
    }
    private var topbar: some View {
        HStack(spacing:8) {
            if model.tabs.isEmpty {
                Label(L("会话"),systemImage:"terminal").foregroundStyle(Chrome.secondary)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing:3) {
                        ForEach(model.tabs) { tab in
                            SessionTab(session:tab,selected:model.selected == tab.id,select: {
                                model.selected = tab.id; focusTerminal()
                            },close: { model.close(tab) })
                        }
                    }
                }
            }
            Spacer(minLength:0)
            Button { openSettings() } label: { Image(systemName:"gearshape") }
                .buttonStyle(.borderless).help(L("设置")).accessibilityLabel(L("设置"))
        }.padding(.horizontal,10).frame(height:44).background(Chrome.sidebar)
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
                    Button { prefs.section = "同步"; openSettings() } label: { Text(autoSync.status.isEmpty ? "SSH · UTF-8" : Localization.message(autoSync.status)).lineLimit(1) }.buttonStyle(.plain).help(L("同步设置")); Spacer(); Text(L("{0} 个会话" ,model.tabs.count))
                }.font(.system(size:10 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary).padding(.horizontal,12).frame(height:24)
            }.frame(minWidth:600,maxWidth:.infinity,maxHeight:.infinity)
        }.background(Chrome.background).foregroundStyle(Chrome.primary).frame(minWidth:900,minHeight:600)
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
                Button(L("确定")) { model.message = ""; focusTerminal() }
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
        HStack(spacing:9) {Button(action:select){HStack(spacing:7){SessionStatusMark(session:session);Text(session.host.name).lineLimit(1)}};Button(action:close){Image(systemName:"xmark").font(.system(size:9))}.help(L("关闭会话"))}.buttonStyle(.plain).font(.system(size:12 + prefs.interfaceSize)).padding(.horizontal,14).padding(.vertical,10).background(selected ? Chrome.panel : Color.clear,in:RoundedRectangle(cornerRadius:7)).overlay(alignment:.bottom){if selected {Rectangle().fill(Chrome.mint).frame(height:2).padding(.horizontal,10)}}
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
