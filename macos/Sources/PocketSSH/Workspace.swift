import SwiftUI
import AppKit

struct Workspace: View {
    @Environment(\.locale) private var uiLocale
    @ObservedObject private var model = WorkspaceModel.shared
    @ObservedObject private var prefs = AppPreferences.shared
    @Environment(\.openSettings) private var openSettings
    @ObservedObject private var autoSync = AutoSync.shared
    @AppStorage("compactUI") private var compact = false
    @State private var sidebarVisible = true
    @State private var replacement: SessionModel?
    @State private var history: SessionModel?
    @State private var postgresProfiles: [PostgresProfile] = []
    @State private var postgresTabs: [PostgresSession] = []
    @State private var postgresEditor: PostgresProfile?
    @State private var openingProfiles: Set<UUID> = []
    @State private var workspaceEpoch = UUID()
    private var currentDatabase: PostgresSession? { postgresTabs.first { $0.id == model.selected } }
    @State private var connecting: Host?
    @State private var query = ""
    @State private var selectedHost: UUID?
    @State private var collapsedGroups: Set<String> = []
    @FocusState private var searchFocused: Bool
    @FocusState private var treeFocused: Bool
    private enum ConnectionRow: Identifiable {
        case ssh(Host), postgres(PostgresProfile)
        var id: UUID { switch self { case .ssh(let host): return host.id; case .postgres(let profile): return profile.id } }
        var name: String { switch self { case .ssh(let host): return host.name; case .postgres(let profile): return profile.name } }
        var group: String {
            switch self {
            case .ssh(let host): return host.group
            case .postgres(let profile): return profile.group.isEmpty ? "未分组" : profile.group
            }
        }
        var searchText: String {
            switch self {
            case .ssh(let host): return "\(host.name) \(host.address) \(host.user) \(host.group) SSH"
            case .postgres(let profile):
                return "\(profile.name) \(profile.host) \(profile.user) \(profile.database) \(group) PostgreSQL"
            }
        }
    }
    private var connections: [ConnectionRow] { model.hosts.map(ConnectionRow.ssh) + postgresProfiles.map(ConnectionRow.postgres) }
    private var filtered: [ConnectionRow] {
        connections.filter { query.isEmpty || $0.searchText.localizedCaseInsensitiveContains(query) }
    }
    private var groups: [String] { Array(Set(filtered.map(\.group))).sorted() }
    private func rows(in group: String) -> [ConnectionRow] {
        filtered.filter { $0.group == group }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private func newPostgres() {
        postgresEditor = PostgresProfile(name:"",group:"",host:"",user:"",database:"")
    }
    private func openConnection(_ row: ConnectionRow) {
        switch row {
        case .ssh(let host): openHost(host)
        case .postgres(let profile):
            selectedHost = profile.id
            searchFocused = false
            if let existing = postgresTabs.first(where: { $0.profile.id == profile.id && !$0.closed }) {
                model.selected = existing.id
            } else if profile.password == nil {
                postgresEditor = profile
            } else if !openingProfiles.contains(profile.id) {
                openingProfiles.insert(profile.id)
                let epoch = workspaceEpoch
                Task {
                    defer { openingProfiles.remove(profile.id) }
                    do { try await openPostgres(profile, writable:false, saved:nil) }
                    catch {
                        guard workspaceEpoch == epoch else { return }
                        postgresEditor = profile
                        model.message = error.localizedDescription
                    }
                }
            }
        }
    }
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
    private func openHost(_ host: Host, replacing old: SessionModel? = nil) {
        selectedHost = host.id
        searchFocused = false
        if let credential = host.credential, !credential.password.isEmpty || !credential.pem.isEmpty {
            model.connect(host,credential:credential,save:false,remember:true,replacing:old)
        } else { replacement = old; connecting = host }
    }
    private func connectSelected() {
        if let row = visibleHosts.first(where: { $0.id == selectedHost }) { openConnection(row) }
    }
    private var visibleHosts: [ConnectionRow] {
        groups.filter { !query.isEmpty || !collapsedGroups.contains($0) }.flatMap { group in
            rows(in:group)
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
        else { selectedHost = hosts[next].id; searchFocused = false; treeFocused = true }
        return .handled
    }
    private var searchHasMarkedText: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }
    private func updateSearchSelection() {
        if query.isEmpty, let host = connections.first(where: { $0.id == selectedHost }) {
            collapsedGroups.remove(host.group)
        } else {
            selectedHost = visibleHosts.first?.id
        }
    }
    private func switchSession(_ direction: Int) {
        let tabs = postgresTabs.map(\.id) + model.tabs.map(\.id)
        guard !tabs.isEmpty else { return }
        let index = tabs.firstIndex(where: { $0 == model.selected })
        let next = index.map { ($0 + direction + tabs.count) % tabs.count } ?? 0
        model.selected = tabs[next]
        if currentDatabase == nil { focusTerminal() }
    }
    private func expanded(_ group: String) -> Binding<Bool> {
        Binding(get: { !query.isEmpty || !collapsedGroups.contains(group) }, set: { value in
            if value { collapsedGroups.remove(group) } else { collapsedGroups.insert(group) }
        })
    }
    private func editList(_ list: [Host]) {
        do { try model.replaceHosts(list) }
        catch { model.message = error.localizedDescription }
    }
    private func removeHost(_ host: Host) {
        let alert = NSAlert()
        alert.messageText = L("删除主机「{0}」？",host.name)
        alert.addButton(withTitle:L("取消"))
        alert.addButton(withTitle:L("删除"))
        if alert.runModal() == .alertSecondButtonReturn {
            editList(model.hosts.filter { $0.id != host.id })
        }
    }
    private func duplicate(_ tab: SessionModel) {
        openHost(model.hosts.first { $0.id == tab.host.id } ?? tab.host)
    }
    private func reconnect(_ tab: SessionModel) {
        guard model.confirm([tab],action:L("重新连接")) else { return }
        openHost(model.hosts.first { $0.id == tab.host.id } ?? tab.host,replacing:tab)
    }
    private func rename(_ tab: SessionModel) {
        let alert = NSAlert()
        let field = NSTextField(string:tab.title)
        field.frame.size = NSSize(width:260,height:24)
        alert.messageText = L("重命名标签")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle:L("确定"))
        alert.addButton(withTitle:L("取消"))
        if alert.runModal() == .alertFirstButtonReturn {
            tab.nickname = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        }
    }
    private var currentTab: SessionModel? { model.tabs.first { $0.id == model.selected } }
    private func searchHosts() {
        sidebarVisible = true
        DispatchQueue.main.async { treeFocused = false; searchFocused = true }
    }
    @ViewBuilder private func tabMenu(_ tab: SessionModel) -> some View {
        Button(L("新建同主机会话")) { duplicate(tab) }
        Button(L("重新连接")) { reconnect(tab) }
        Button(L("重命名标签")) { rename(tab) }
        Divider()
        Button(L("关闭其他标签")) { model.closeTabs(model.tabs.filter { $0.id != tab.id }) }
            .disabled(model.tabs.count < 2)
        if let index = model.tabs.firstIndex(where: { $0.id == tab.id }) {
            Button(L("关闭右侧标签")) { model.closeTabs(Array(model.tabs.dropFirst(index + 1))) }
                .disabled(index + 1 == model.tabs.count)
        }
        Button(L("关闭会话")) { model.close(tab) }
    }
    private func hostRow(_ host: Host) -> some View {
        HStack(spacing:12) {
            Image(systemName:"server.rack").font(.system(size:16,weight:.medium)).foregroundStyle(Chrome.hostColor(host.name))
                .frame(width:30,height:30).background(Chrome.hostColor(host.name).opacity(0.18),in:RoundedRectangle(cornerRadius:7))
            VStack(alignment:.leading,spacing:2) {
                Text(host.name).fontWeight(selectedHost == host.id ? .semibold : .regular).lineLimit(1)
                if !compact {
                    Text("\(host.user)@\(host.address)").font(.system(size:11 + prefs.interfaceSize))
                        .foregroundStyle(Chrome.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength:4)
            if model.tabs.contains(where: { $0.host.id == host.id && !$0.closed && $0.status == "已连接" }) {
                Circle().fill(Chrome.mint).frame(width:8,height:8).accessibilityLabel(L("已连接"))
            }
        }.font(.system(size:14 + prefs.interfaceSize)).padding(.horizontal,12).frame(height:compact ? 34 : 50)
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
                Button(L("复制连接")) {
                    var copy = host
                    copy.id = UUID()
                    copy.name = L("{0} 副本",host.name)
                    copy.credential = nil
                    connecting = copy
                }
                Button(L("复制主机地址")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(host.address,forType:.string)
                }
                Menu(L("移动到分组")) {
                    ForEach(Array(Set(model.hosts.map(\.group) + ["未分组"])).sorted(),id:\.self) { group in
                        Button(group == "未分组" ? L("未分组") : group) {
                            var list = model.hosts
                            if let i = list.firstIndex(where: { $0.id == host.id }) {
                                list[i].group = group
                                editList(list)
                                collapsedGroups.remove(group)
                            }
                        }.disabled(group == host.group)
                    }
                }
                Divider()
                Button(L("删除"),role:.destructive) { removeHost(host) }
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
                                Text(String(filtered.filter { $0.group == group }.count)).font(.caption).foregroundStyle(Chrome.secondary)
                                Spacer(minLength:0)
                            }.font(.system(size:14 + prefs.interfaceSize,weight:.semibold)).padding(.horizontal,6).frame(height:38).contentShape(Rectangle())
                        }.buttonStyle(.plain).padding(.top,12)
                        if expanded(group).wrappedValue {
                            ForEach(rows(in:group)) { row in
                                switch row {
                                case .ssh(let host): hostRow(host)
                                case .postgres(let profile): postgresRow(profile)
                                }
                            }
                        }
                    }
                }.padding(.horizontal,16).padding(.top,4).padding(.bottom,16)
            }.focusable().focusEffectDisabled().focused($treeFocused)
                .onKeyPress(.upArrow) { moveHost(-1) }
                .onKeyPress(.downArrow) { moveHost(1) }
                .onKeyPress(.leftArrow) {
                    guard let host = connections.first(where: { $0.id == selectedHost }) else { return .ignored }
                    collapsedGroups.insert(host.group); return .handled
                }
                .onKeyPress(.rightArrow) {
                    guard let host = connections.first(where: { $0.id == selectedHost }) else { return .ignored }
                    collapsedGroups.remove(host.group); return .handled
                }
                .onChange(of:selectedHost) { _,id in if treeFocused || searchFocused, let id { proxy.scrollTo(id) } }
                .onChange(of:visibleHosts.map(\.id)) { _,_ in
                    if searchFocused, let id = selectedHost { proxy.scrollTo(id) }
                }
                .onKeyPress(.return) { connectSelected(); return .handled }
                .overlay {
                    if filtered.isEmpty {
                        Text(query.isEmpty ? L("暂无连接，点击 + 添加") : L("没有匹配的连接"))
                            .font(.system(size:13 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary).allowsHitTesting(false)
                    }
                }
        }
    }
    private var sidebar: some View {
        VStack(spacing:0) {
            HStack {
                Text(L("连接")).font(.system(size:23 + prefs.interfaceSize,weight:.bold))
                Spacer()
                Menu {
                    Button(action:newHost) { Label(L("SSH 连接"),systemImage:"server.rack") }
                    Button(action:newPostgres) { Label("PostgreSQL",systemImage:"cylinder") }
                } label: {
                    Image(systemName:"plus").font(.system(size:12,weight:.semibold))
                        .foregroundStyle(Chrome.onAccent).frame(width:30,height:30)
                        .background(Chrome.mint,in:RoundedRectangle(cornerRadius:7))
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(L("新建连接（⌘N）")).accessibilityLabel(L("新建连接"))
            }.padding(.horizontal,20).frame(height:62)
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(Chrome.secondary)
                TextField(L("搜索连接或分组"),text:$query).textFieldStyle(.plain).focused($searchFocused)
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
            if let tab = currentDatabase {
                VSplitView {
                    hostTree.frame(minHeight:100)
                    VStack { PostgresObjects(session:tab) }.padding(.horizontal,12)
                        .frame(minHeight:110,idealHeight:210)
                        .id(tab.id)
                }
            } else {
                hostTree
            }
            Divider()
            HStack(spacing:0) {
                Button { openSettings() } label: { Label(L("设置"),systemImage:"gearshape").frame(maxWidth:.infinity) }
                Divider().frame(height:18)
                Button { prefs.section = "同步"; openSettings() } label: {
                    HStack(spacing:8) { if autoSync.busy { ProgressView().controlSize(.small) }
                        else { Image(systemName:autoSync.failed ? "exclamationmark.triangle" : "arrow.triangle.2.circlepath").foregroundStyle(autoSync.failed ? Color.orange : Chrome.mint) }
                        Text(L("同步")) }.frame(maxWidth:.infinity)
                }.help(autoSync.status.isEmpty ? L("同步设置") : Localization.message(autoSync.status))
            }.buttonStyle(.plain).font(.system(size:13 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary).frame(height:48)

        }.frame(minWidth:220,idealWidth:280,maxWidth:380).background(Chrome.sidebar)
    }
    private func loadPostgresProfiles() {
        do { postgresProfiles = try Vault.read(PostgresProfile.vaultAccount).map(PostgresProfile.decode) ?? [] }
        catch { model.message = error.localizedDescription }
    }
    private func persistPostgresProfiles(_ profiles:[PostgresProfile], preserveHostIDs:Bool = false) throws {
        guard !autoSync.busy else { throw CoreFailure(message:L("同步进行中，请稍后保存主机")) }
        let data = try JSONEncoder().encode(profiles)
        _ = try PostgresProfile.decode(data)
        var records = [PostgresProfile.vaultAccount:data]
        if preserveHostIDs {
            guard model.storageReady else { throw CoreFailure(message:L("本机加密资料尚未成功读取，禁止覆盖已有资料")) }
            records["hosts.v1"] = try JSONEncoder().encode(model.hosts)
        }
        try Vault.store.commit(records)
        postgresProfiles = profiles
    }
    private func postgresRequest(_ profile:PostgresProfile, writable:Bool) throws -> [String:Any] {
        var request:[String:Any] = ["op":"pg_open","host":profile.host,"port":profile.port,
            "user":profile.user,"database":profile.database,"password":profile.password ?? "",
            "tls":profile.tls.rawValue,"ca":profile.ca ?? "","writable":writable]
        if let sshID = profile.sshHostID {
            guard let host = model.hosts.first(where:{ $0.id == sshID }),
                  let credential = host.credential,
                  let fingerprint = model.trusted["\(host.address):\(host.port)"] else {
                throw CoreFailure(message:L("请先在 SSH 会话中验证此主机的指纹，并保存 SSH 凭据"))
            }
            request["ssh"] = ["address":host.address,"port":host.port,"user":host.user,
                "password":credential.password,"pem":credential.pem,"passphrase":credential.passphrase,"trusted":fingerprint]
        }
        return request
    }
    private func testPostgres(_ profile:PostgresProfile) async throws {
        let request = try postgresRequest(profile,writable:false)
        try await Task.detached {
            let result = try Core.call(request)
            guard let handle = result["id"] as? UInt64 else { throw CoreFailure(message:L("无法创建数据库会话")) }
            _ = try Core.call(["op":"pg_close","id":handle])
        }.value
    }
    private func savePostgres(_ profile: PostgresProfile) throws {
        var profiles = postgresProfiles.filter { $0.id != profile.id }
        profiles.append(profile)
        try persistPostgresProfiles(profiles, preserveHostIDs: profile.sshHostID != nil)
    }

    private func openPostgres(_ profile: PostgresProfile, writable: Bool, saved: PostgresProfile?) async throws {
        let request = try postgresRequest(profile, writable: writable)
        let epoch = workspaceEpoch
        let result = try await Task.detached { try Core.call(request) }.value
        guard let handle = result["id"] as? UInt64 else { throw CoreFailure(message: L("无法创建数据库会话")) }
        do {
            guard workspaceEpoch == epoch else { throw CancellationError() }
            if let saved { try savePostgres(saved) }
        } catch {
            Task.detached { _ = try? Core.call(["op":"pg_close","id":handle]) }
            throw error
        }
        let tab = PostgresSession(handle:handle,profile:profile,writable:writable)
        postgresTabs.append(tab)
        model.selected = tab.id
        tab.run(objectsOnly:true)
    }

    private func closePostgres(_ tab:PostgresSession) {
        if tab.busy {
            let alert = NSAlert()
            alert.messageText = L("关闭会话？")
            alert.informativeText = L("正在执行的 SQL 会请求取消，已生效的更改不会撤销。")
            alert.addButton(withTitle:L("取消"))
            alert.addButton(withTitle:L("关闭"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        tab.close()
        postgresTabs.removeAll { $0.id == tab.id }
        if model.selected == tab.id { model.selected = postgresTabs.last?.id ?? model.tabs.last?.id }
    }
    private func postgresRow(_ profile:PostgresProfile) -> some View {
        let selected = selectedHost == profile.id
        return HStack(spacing:12) {
            Image(systemName:"cylinder").font(.system(size:16,weight:.medium))
                .foregroundStyle(Chrome.hostColor(profile.name)).frame(width:30,height:30)
                .background(Chrome.hostColor(profile.name).opacity(0.18),in:RoundedRectangle(cornerRadius:7))
            VStack(alignment:.leading,spacing:2) {
                Text(profile.name).fontWeight(selected ? .semibold : .regular).lineLimit(1)
                if !compact {
                    Text("PostgreSQL · \(profile.database)").font(.system(size:11 + prefs.interfaceSize))
                        .foregroundStyle(Chrome.secondary).lineLimit(1)
                }
            }
            Spacer(minLength:4)
            if openingProfiles.contains(profile.id) {
                ProgressView().controlSize(.mini)
            } else if postgresTabs.contains(where:{ $0.profile.id == profile.id && !$0.closed }) {
                Circle().fill(Chrome.mint).frame(width:8,height:8).accessibilityLabel(L("已连接"))
            }
        }.font(.system(size:14 + prefs.interfaceSize)).padding(.horizontal,12).frame(height:compact ? 34 : 50)
            .background(selected ? Chrome.mint.opacity(0.16) : .clear,in:RoundedRectangle(cornerRadius:10))
            .contentShape(Rectangle()).id(profile.id)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .onTapGesture(count:2) { openConnection(.postgres(profile)) }
            .simultaneousGesture(TapGesture().onEnded {
                selectedHost = profile.id; searchFocused = false; treeFocused = true
            })
            .contextMenu {
                Button(L("连接")) { openConnection(.postgres(profile)) }
                Button(L("编辑连接…")) { postgresEditor = profile }
                Button(L("删除"),role:.destructive) {
                    let alert = NSAlert()
                    alert.messageText = L("删除连接「{0}」？",profile.name)
                    alert.addButton(withTitle:L("取消"))
                    alert.addButton(withTitle:L("删除"))
                    guard alert.runModal() == .alertSecondButtonReturn else { return }
                    do { try persistPostgresProfiles(postgresProfiles.filter { $0.id != profile.id }) }
                    catch { model.message = error.localizedDescription }
                }
            }
    }
    private var topbar: some View {
        HStack(spacing:8) {
            Button { sidebarVisible.toggle() } label: { Image(systemName:"sidebar.left") }
                .buttonStyle(.plain).keyboardShortcut("b").help(L("切换侧栏（⌘B）"))
            if model.tabs.isEmpty && postgresTabs.isEmpty {
                Label(L("会话"),systemImage:"terminal").foregroundStyle(Chrome.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing:8) {
                            ForEach(postgresTabs) { tab in
                                PostgresTab(session:tab,selected:model.selected == tab.id,
                                            select:{ model.selected = tab.id },close:{ closePostgres(tab) }).id(tab.id)
                            }
                            ForEach(model.tabs) { tab in
                                SessionTab(session:tab,selected:model.selected == tab.id,select: {
                                    model.selected = tab.id; focusTerminal()
                                } ,close: { model.close(tab) }).id(tab.id)
                                .contextMenu { tabMenu(tab) }
                                .draggable(tab.id.uuidString)
                                .dropDestination(for:String.self) { values,_ in
                                    guard let value = values.first,
                                          let from = model.tabs.firstIndex(where: { $0.id.uuidString == value }),
                                          let to = model.tabs.firstIndex(where: { $0.id == tab.id }), from != to else { return false }
                                    model.tabs.move(fromOffsets:IndexSet(integer:from),toOffset:to > from ? to + 1 : to)
                                    return true
                                }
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
            if let tab = currentTab {
                Button { duplicate(tab) } label: { Image(systemName:"plus").frame(width:26,height:28) }
                    .buttonStyle(.plain).keyboardShortcut("t").help(L("新建同主机会话"))
            }
        }.padding(.horizontal,10).frame(height:compact ? 42 : 54).background(Chrome.sidebar)
    }
    private var sessions: some View {
        VStack(spacing:0) {
            if let tab = currentDatabase {
                PostgresPanel(session:tab).id(tab.id)
            } else if let session = model.tabs.first(where: { $0.id == model.selected }) {
                SessionPanel(session:session,reconnect: {
                    reconnect(session)
                }).id(session.id)
            } else {
                VStack(spacing:14) {
                    Image(systemName:"terminal").font(.system(size:32 + prefs.interfaceSize,weight:.light)).foregroundStyle(Chrome.mint)
                    Text(L("没有打开的会话")).font(.system(size:18 + prefs.interfaceSize))
                    Text(connections.isEmpty ? L("添加 SSH 主机或 PostgreSQL 连接。") : L("双击左侧连接，或选中后按回车。")).font(.system(size:12 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary)
                    if connections.isEmpty {
                        Menu(L("新建连接")) {
                            Button(L("SSH 连接"),action:newHost)
                            Button("PostgreSQL",action:newPostgres)
                        }.fixedSize()
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
    }
    var body: some View {
        let _ = uiLocale
        HSplitView {
            if sidebarVisible { sidebar }
            VStack(spacing:0) {
                topbar
                Divider()
                sessions
                HStack {
                    Spacer(); Text(currentDatabase == nil ? "SSH · UTF-8" : "PostgreSQL"); Divider().frame(height:12); Text(L("{0} 个会话" ,model.tabs.count + postgresTabs.count))
                }.font(.system(size:11 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary).padding(.horizontal,18).frame(height:compact ? 24 : 34).background(Chrome.sidebar).overlay(alignment:.top) { Chrome.stroke.frame(height:1) }
            }.frame(minWidth:600,maxWidth:.infinity,maxHeight:.infinity)
        }.background(Chrome.background).foregroundStyle(Chrome.primary).tint(Chrome.mint).frame(minWidth:900,minHeight:600)
            .background(SessionWindowShortcuts(closeSession: {
                if let tab = currentDatabase { closePostgres(tab); return true }
                guard let tab = model.tabs.first(where: { $0.id == model.selected }) ?? model.tabs.last else { return false }
                model.close(tab)
                return true
            },switchSession:switchSession).frame(width:0,height:0))
            .background {
                Group {
                    Button("") { if currentDatabase == nil { newHost() } else { newPostgres() } }.keyboardShortcut("n")
                    Button("") { if let tab = currentTab { history = tab } else { searchHosts() } }.keyboardShortcut("f")
                    Button("",action:searchHosts).keyboardShortcut("i")
                    ForEach(1...9,id: \.self) { number in
                        Button("") {
                            let tabs = postgresTabs.map(\.id) + model.tabs.map(\.id)
                            if number <= tabs.count { model.selected = tabs[number - 1] }
                        }.keyboardShortcut(KeyEquivalent(Character(String(number))))
                    }
                }.hidden()
            }
            .sheet(item:$history,onDismiss:focusTerminal) { tab in TerminalHistory(session:tab) }
            .sheet(item:$postgresEditor) { profile in
                PostgresProfileEditor(profile:profile,
                                      isNew:!postgresProfiles.contains { $0.id == profile.id },
                                      hosts:model.hosts,save:savePostgres,connect:openPostgres,test:testPostgres)
            }
            .sheet(item:$connecting,onDismiss:{ replacement = nil; focusTerminal() }) { host in
                ConnectSheet(host:host) { h,c,s,r in model.connect(h,credential:c,save:s,remember:r,replacing:replacement) }.preferredColorScheme(prefs.scheme)
            }
            .alert("PocketSSH",isPresented:Binding(get:{ !model.message.isEmpty },set:{ if !$0 { model.message = "" } })) {
                if let host = model.failedConnection {
                    Button(L("编辑连接…")) { model.message = ""; model.failedConnection = nil; connecting = host }
                }
                Button(L("确定")) { model.message = ""; model.failedConnection = nil; focusTerminal() }
            } message: { Text(Localization.message(model.message)) }
            .onChange(of:model.selected) { _,_ in
                if currentDatabase == nil { focusTerminal() }
            }
            .onChange(of:model.tabs.count) { _,count in if count == 0 { focusTerminal() } }
            .onAppear(perform:loadPostgresProfiles)
            .onReceive(autoSync.$revision.dropFirst()) { _ in
                loadPostgresProfiles()
                do { if let data = try Vault.read("hosts.v1") { model.hosts = try JSONDecoder().decode([Host].self,from:data) } }
                catch { model.message = L("同步资料读取失败，原资料已保留") }
            }
            .task(id:model.selected) { model.load(); autoSync.startIfNeeded(); await model.observeChanges() }
            .onDisappear {
                workspaceEpoch = UUID()
                for tab in model.tabs { tab.disconnect() }
                postgresTabs.forEach { $0.close() }
            }
    }
}
struct SessionTab:View {
    @Environment(\.locale) private var uiLocale
    @ObservedObject private var prefs = AppPreferences.shared
    @ObservedObject var session:SessionModel
    let selected:Bool;let select:()->Void;let close:()->Void
    var body:some View {
        let _ = uiLocale
        WorkspaceTab(title:session.title,detail:"\(session.host.name) · \(session.host.user)@\(session.host.address):\(session.host.port)",
                     selected:selected,select:select,close:close) { SessionStatusMark(session:session) }
    }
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
