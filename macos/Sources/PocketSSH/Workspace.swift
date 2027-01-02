import SwiftUI
import AppKit

struct Workspace: View {
    @Environment(\.locale) private var uiLocale
    @ObservedObject private var model = WorkspaceModel.shared
    @ObservedObject private var prefs = AppPreferences.shared
    @Environment(\.openSettings) private var openSettings
    @ObservedObject private var autoSync = AutoSync.shared
    @AppStorage("compactUI") private var compact = false
    @AppStorage(SidebarLayout.key) private var directoryMode = true
    @AppStorage("workspace.categoryView") private var categoryView = false
    @State private var collapsedCategories = Set<String>()
    @State private var categorySearchCollapsed = Set<String>()
    @State private var listedCategoryView = false
    @ObservedObject private var book = NoteBook.shared
    @State private var noteStandby = NoteEditor.Standby()
    @State private var editors: [UUID:NoteEditor] = [:]
    @State private var notePrompt:NotePrompt?
    @State private var sidebarVisible = true
    @State private var replacement: SessionModel?
    @State private var history: SessionModel?
    @State private var authenticators:[AuthenticatorProfile] = []
    @State private var authenticatorEditor:AuthenticatorProfile?
    @State private var authenticatorTabs:[UUID] = []
    @State private var authenticatorsReady = false
    private var currentAuthenticator:AuthenticatorProfile? { authenticators.first { $0.id == model.selected && authenticatorTabs.contains($0.id) } }
    @State private var profilesReady = false
    @State private var postgresProfiles: [PostgresProfile] = []
    @State private var postgresEditor: PostgresProfile?
    @State private var openingProfiles: [UUID:PostgresOpening] = [:]
    @State private var workspaceEpoch = UUID()
    private var currentDatabase: PostgresSession? { model.postgresTabs.first { $0.id == model.selected } }
    @State private var connecting: Host?
    @State private var query = ""
    @State private var selection:TreeTarget?
    @State private var collapsedGroups = Set<String>()
    @State private var searchCollapsed = Set<String>()
    @State private var index = WorkspaceIndex()
    @State private var showNew = false
    @State private var pendingProject: (ProjectKind, String)?
    @FocusState private var searchFocused: Bool
    @FocusState private var treeFocused: Bool
    private var selectedHost:UUID? {
        get { if case .item(let id) = selection { return id }; return nil }
        nonmutating set { selection = newValue.map(TreeTarget.item) }
    }
    private var activeID:UUID? { currentTab?.host.id ?? currentDatabase?.profile.id ?? currentAuthenticator?.id ?? currentNote?.id }
    private var connections:[WorkspaceItem] {
        model.hosts.map(WorkspaceItem.ssh) + postgresProfiles.map(WorkspaceItem.postgres) + book.notes.map(WorkspaceItem.note) + authenticators.map(WorkspaceItem.authenticator)
    }
    private var listing:WorkspaceListing { index.listing(connections,folders:book.groups,query:query,categorized:categoryView) }
    private var collapsed:Set<String> {
        get { categoryView ? (query.isEmpty ? collapsedCategories : categorySearchCollapsed) : (query.isEmpty ? collapsedGroups : searchCollapsed) }
        nonmutating set {
            if categoryView {
                if query.isEmpty { collapsedCategories=newValue } else { categorySearchCollapsed=newValue }
            } else if query.isEmpty { collapsedGroups = newValue }
            else { searchCollapsed = newValue }
        }
    }
    #if WORKSPACE_BASELINE
    @State private var baselineUpload: SessionModel?

    private func configureBaseline() {
        let arguments = ProcessInfo.processInfo.arguments
        showNew = arguments.contains("--baseline-chooser")
        if arguments.contains("--baseline-ssh-form") {
            connecting = Host(name: "示例连接", address: "ssh.example.invalid", user: "example", port: 22)
            return
        }
        if arguments.contains("--baseline-upload") {
            let host = Host(name: "示例连接", address: "ssh.example.invalid", user: "example", port: 22)
            let session = SessionModel(host: host, handle: 0)
            session.uploadDirectory = "/example/reports"
            session.uploadFiles = ["summary.md", "details.md"].map { URL(fileURLWithPath: "/example/fixtures/\($0)", isDirectory: false) }
            baselineUpload = session
            return
        }
        let mode = arguments.first { ["--baseline-mixed", "--baseline-note", "--baseline-note-export", "--baseline-note-attachment", "--baseline-sql", "--baseline-auth", "--baseline-auth-edit"].contains($0) }
        guard let mode else { return }

        let group = "示例项目"
        let profile = PostgresProfile(name: "示例数据库", group: group, host: "postgres.example.invalid",
                                      user: "example", database: "example")
        let session = PostgresSession(handle: 0, profile: profile, writable: false)
        session.objects = [["public", "items", "BASE TABLE"]]
        session.object = session.objects.first
        session.viewingSQL = mode == "--baseline-sql"
        if session.viewingSQL {
            session.sql = "SELECT id, name, status FROM public.items ORDER BY id;"
        }
        session.columns = ["id", "name", "status"]
        session.rows = [["1", "Example item", "active"], ["2", "Sample item", "pending"]]

        let authenticator = AuthenticatorProfile(name: "示例验证器", group: group,
                                                 issuer: "PocketSSH", account: "example")
        let note = MarkdownNote(title: "示例便签", group: group, text: """
            # 部署记录

            ## 检查服务状态

            ```text
            systemctl status app
            ```

            - 检查日志
            - 确认服务正常
            """)
        postgresProfiles = [profile]
        model.postgresTabs = [session]
        authenticators = [authenticator]
        authenticatorTabs = [authenticator.id]
        book.installBaseline(note)
        if mode.hasPrefix("--baseline-note") {
            activate(note)
        } else if mode == "--baseline-auth" || mode == "--baseline-auth-edit" {
            openAuthenticator(authenticator)
            if mode == "--baseline-auth-edit" { authenticatorEditor = authenticator }
        } else {
            model.selected = session.id
        }
        selectActive()
    }
    #endif

    private func selectActive() {
        guard let id=activeID,let row=connections.first(where: { $0.id == id }) else { return }
        if !query.isEmpty && listing.owners[id] == nil { query = "" }
        selectedHost=id
        collapsed.remove(categoryView ? row.category : row.group)
    }
    private func openConnection(_ row: WorkspaceItem) {
        switch row {
        case .authenticator(let a): openAuthenticator(a)
        case .note(let n): activate(n)
        case .ssh(let host): openHost(host)
        case .postgres(let profile):
            selectedHost = profile.id
            searchFocused = false
            if let existing = model.postgresTabs.first(where: { $0.profile.id == profile.id && !$0.closed }) {
                model.selected = existing.id
            } else if profile.password == nil {
                postgresEditor = profile
            } else if openingProfiles[profile.id] == nil {
                let attempt = PostgresOpening()
                openingProfiles[profile.id] = attempt
                let epoch = workspaceEpoch
                Task {
                    defer { openingProfiles[profile.id] = nil }
                    do { try await openPostgres(profile, writable:false, saved:nil, attempt:attempt) }
                    catch is CancellationError { return }
                    catch {
                        guard workspaceEpoch == epoch else { return }
                        postgresEditor = profile
                        model.message = error.localizedDescription
                    }
                }
            }
        }
    }
    private func focusTerminal() {
        if let n = currentNote { editors[n.id]?.focus(); return }
        searchFocused = false
        if currentDatabase != nil || currentAuthenticator != nil { treeFocused=false; return }
        if currentTab == nil {
            if selection == nil { selection=listing.targets(collapsed:collapsed).first }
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
    private func toggleGroup(_ name:String) {
        selection = .group(name)
        if collapsed.contains(name) { collapsed.remove(name) } else { collapsed.insert(name) }
    }
    private func connectSelected() {
        if case .group(let name) = selection { toggleGroup(name); return }
        if let row=connections.first(where: { $0.id == selectedHost }),
           listing.owners[row.id] != nil,!collapsed.contains(categoryView ? row.category : row.group) { openConnection(row) }
    }
    private func selectHost(_ host: Host) {
        selectedHost = host.id; searchFocused = false; treeFocused = true
    }
    private func moveHost(_ direction:Int,keepSearchFocus:Bool=false) -> KeyPress.Result {
        guard let target=listing.step(selection,by:direction,collapsed:collapsed,itemsOnly:keepSearchFocus) else { return .ignored }
        selection=target
        if !keepSearchFocus { searchFocused=false; treeFocused=true }
        return .handled
    }
    private func horizontal(_ right:Bool) -> KeyPress.Result {
        switch selection {
        case .item(let id):
            if !right,let owner=listing.owners[id] { selection = .group(owner) }
        case .group(let name):
            if !right { collapsed.insert(name) }
            else if collapsed.contains(name) { collapsed.remove(name) }
            else if let id=listing.rows[name]?.first { selectedHost=id }
        case nil: return .ignored
        }
        return .handled
    }
    private var searchHasMarkedText: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }
    private func updateSearchSelection() {
        searchCollapsed.removeAll()
        categorySearchCollapsed.removeAll()
        let result=listing
        if query.isEmpty {
            if !searchFocused,case .group(let name)=selection,result.groups.contains(name) { return }
            if !searchFocused,let id=selectedHost,let owner=result.owners[id] {
                if collapsed.contains(owner) { selection = .group(owner) }
                return
            }
            if let id=activeID,let group=result.owners[id] {
                selection = collapsed.contains(group) ? .group(group) : .item(id)
            } else { selection=result.targets(collapsed:collapsed).first }
        } else { selection=result.step(nil,by:1,collapsed:[],itemsOnly:true) }
    }
    private func switchSession(_ direction: Int) {
        let tabs = tabIDs
        guard !tabs.isEmpty else { return }
        let index = tabs.firstIndex(where: { $0 == model.selected })
        let next = index.map { ($0 + direction + tabs.count) % tabs.count } ?? 0
        model.selected = tabs[next]
    }
    private func editList(_ list: [Host]) {
        do { try model.replaceHosts(list) }
        catch { model.message = error.localizedDescription }
    }
    private func removeHost(_ host:Host) {
        let linked = postgresProfiles.filter { $0.sshHostID == host.id }
        let choices = model.hosts.filter { $0.id != host.id }
        let alert = NSAlert()
        alert.messageText = L("删除主机「{0}」？",host.name)
        let picker = NSPopUpButton(frame:NSRect(x:0,y:0,width:310,height:28))
        if !linked.isEmpty {
            let names=linked.map { $0.name }.joined(separator:"、")
            alert.informativeText = L("以下数据库通过此主机连接：{0}",names) + "\n\n" +
                (choices.isEmpty ? L("请先为这些数据库更改 SSH 隧道。") : L("选择替代主机，保存后下次连接生效。"))
            if choices.isEmpty { alert.addButton(withTitle:L("确定")); alert.runModal(); return }
            picker.addItem(withTitle:L("选择替代主机"))
            for h in choices { picker.menu?.addItem(withTitle:"\(h.name) · \(h.user)@\(h.address):\(h.port)",action:nil,keyEquivalent:"") }
            alert.accessoryView=picker
        }
        alert.addButton(withTitle:L("取消"))
        alert.addButton(withTitle:linked.isEmpty ? L("删除") : L("改绑并删除"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        change {
            try requireEditable()
            guard model.hosts.contains(host), postgresProfiles.filter({ $0.sshHostID == host.id }) == linked else { throw CoreFailure(message:L("项目已变化，请重试")) }
            let i=picker.indexOfSelectedItem-1
            var next=WorkspaceConnections(hosts:model.hosts,profiles:postgresProfiles)
            try next.removeHost(host.id,replacement:choices.indices.contains(i) ? choices[i].id : nil)
            try Vault.store.commit([LocalVault.deletionAccount:try Vault.store.recordDeletion("ssh",item:host.json),
                                    "hosts.v1":try JSONEncoder().encode(next.hosts),
                                    PostgresProfile.vaultAccount:try JSONEncoder().encode(next.profiles)])
            postgresProfiles=next.profiles
            model.hosts=next.hosts
            autoSync.schedule(after:5)
        }
    }
    private func requireEditable() throws {
        guard !autoSync.busy else { throw CoreFailure(message:L("同步正在进行，请稍后重试")) }
        guard model.storageReady,book.ready,profilesReady,authenticatorsReady else { throw CoreFailure(message:L("本机加密资料尚未成功读取，禁止覆盖已有资料")) }
    }
    private func reorganize(_ group:String,to destination:String) throws {
        try requireEditable()
        guard projectGroups.contains(group) else { throw CoreFailure(message:L("分组不可用")) }
        var next=WorkspaceConnections(hosts:model.hosts,profiles:postgresProfiles)
        next.moveGroup(group,to:destination)
        var auth = authenticators
        for i in auth.indices where auth[i].group == group { auth[i].group = destination }
        try book.reorganize(group,to:destination,hosts:next.hosts,profiles:next.profiles,updates:[AuthenticatorProfile.vaultAccount:try JSONEncoder().encode(auth)])
        authenticators = auth
        model.hosts=next.hosts
        postgresProfiles=next.profiles
        collapsedGroups.remove(group)
        collapsedGroups.remove(destination)
        query=""
        selection = .group(destination)
    }
    private func removeGroup(_ group:String) {
        let count=connections.filter { $0.group == group }.count
        let choices=destinations.filter { $0 != group }
        let alert=NSAlert()
        alert.messageText=L("删除分组「{0}」？",group)
        let picker=NSPopUpButton(frame:NSRect(x:0,y:0,width:280,height:28))
        if count>0 {
            alert.informativeText=L("将 {0} 个项目移到以下分组，保留所有项目。",count)
            for name in choices { picker.menu?.addItem(withTitle:name == "未分组" ? L("未分组") : name,action:nil,keyEquivalent:"") }
            picker.selectItem(at:choices.firstIndex(of:"未分组") ?? 0)
            alert.accessoryView=picker
        }
        alert.addButton(withTitle:L("取消"))
        alert.addButton(withTitle:count>0 ? L("移动并删除分组") : L("删除"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        change {
            guard connections.filter({$0.group == group}).count == count else { throw CoreFailure(message:L("项目已变化，请重试")) }
            try requireEditable()
            if count == 0 { try book.group(group,remove:true); collapsedGroups.remove(group); selection=nil }
            else if choices.indices.contains(picker.indexOfSelectedItem) { try reorganize(group,to:choices[picker.indexOfSelectedItem]) }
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
        showNew = false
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
        SidebarProjectRow(item:.ssh(host),selected:selectedHost == host.id,focused:treeFocused,directory:directoryMode) {
            if model.tabs.contains(where: { $0.host.id == host.id && !$0.closed && $0.status == "已连接" }) {
                Circle().fill(Chrome.mint).frame(width:8,height:8).accessibilityLabel(L("已连接"))
            }
        }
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
                moveMenu(.ssh(host))
                Divider()
                Button(L("删除"),role:.destructive) { removeHost(host) }
            }
    }
    private func groupHeader(_ name:String,count:Int) -> some View {
        SidebarFolder(name:name,category:categoryView,count:count,collapsed:collapsed.contains(name),
                      selected:selection == .group(name),focused:treeFocused,toggle:{
            searchFocused=false; treeFocused=true; toggleGroup(name)
        }) {
            newItems(categoryView ? "未分组" : name)
        } actions: {
            Button(L("全部展开")) { collapsed=[] }
            Button(L("全部折叠")) { selection = .group(name); collapsed=Set(listing.groups) }
            if !categoryView && name != "未分组" {
                Divider()
                Button(L("重命名分组")) { notePrompt=NotePrompt(group:name,folder:true,originalFolder:name) }
                Button(L("删除分组"),role:.destructive) { removeGroup(name) }
            }
        }
        .id(TreeTarget.group(name))
        .dropDestination(for:String.self) { values,_ in
            guard !categoryView,let value=values.first else { return false }
            return moveProject(value,to:name)
        }
    }
    private func projectRow(_ row:WorkspaceItem,match:String?) -> some View {
        Group {
            switch row {
            case .ssh(let host): hostRow(host)
            case .postgres(let profile): postgresRow(profile)
            case .authenticator(let a): authenticatorRow(a)
            case .note(let note): noteRow(note,match:match)
            }
        }
        .overlay(alignment:.leading) {
            if activeID == row.id {
                Capsule().fill(Chrome.mint).frame(width:3,height:directoryMode ? 16 : 22).padding(.leading,4)
                    .allowsHitTesting(false).accessibilityLabel(L("当前项目"))
            }
        }
        .draggable("pocketssh-item:" + row.id.uuidString)
        .id(TreeTarget.item(row.id))
    }
    private var hostTree:some View {
        let items=connections
        let result=index.listing(items,folders:book.groups,query:query,categorized:categoryView)
        let lookup=Dictionary(items.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        let folded=collapsed
        let targets=result.targets(collapsed:folded)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    ForEach(result.groups,id:\.self) { name in
                        let ids=result.rows[name] ?? []
                        groupHeader(name,count:ids.count)
                        if !folded.contains(name) {
                            ForEach(ids,id:\.self) { id in
                                if let row=lookup[id] { projectRow(row,match:result.snippets[id]) }
                            }
                        }
                    }
                }.padding(.horizontal,SidebarLayout.inset).padding(.vertical,4)
            }.focusable().focusEffectDisabled().focused($treeFocused)
                .onKeyPress(.upArrow,phases:[.down,.repeat]) { _ in moveHost(-1) }
                .onKeyPress(.downArrow,phases:[.down,.repeat]) { _ in moveHost(1) }
                .onKeyPress(.leftArrow) { horizontal(false) }
                .onKeyPress(.rightArrow) { horizontal(true) }
                .onKeyPress(.return) { connectSelected(); return .handled }
                .onKeyPress(.escape) { if !query.isEmpty { query="" } else { focusTerminal() }; return .handled }
                .onChange(of:selection) { _,target in if let target { proxy.scrollTo(target) } }
                .onChange(of:targets) { _,visible in
                    if listedCategoryView != categoryView {
                        listedCategoryView=categoryView
                        if let id=selectedHost,let owner=result.owners[id] { collapsed.remove(owner) }
                        else { selection=nil }
                        return
                    }
                    if let selection,!visible.contains(selection) {
                        if case .item(let id)=selection,let owner=result.owners[id] { self.selection = .group(owner) }
                        else { self.selection=visible.first }
                    }
                }
                .overlay {
                    if result.groups.isEmpty {
                        Text(query.isEmpty ? L("暂无项目，点击 + 添加") : L("没有匹配的项目"))
                            .font(.system(size:13+prefs.interfaceSize)).foregroundStyle(Chrome.secondary).allowsHitTesting(false)
                    }
                }
        }
    }
    private var sidebar: some View {
        VStack(spacing:0) {
            HStack(spacing:2) {
                Text(L("工作区")).font(.system(size:15 + prefs.interfaceSize,weight:.semibold)).padding(.leading,4)
                Spacer()
                Button { showNew.toggle() } label: {
                    Image(systemName:"plus").font(.system(size:14,weight:.medium))
                        .foregroundStyle(Chrome.secondary).frame(width:26,height:26).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .keyboardShortcut("n")
                    .help(L("新建项目（⌘N）")).accessibilityLabel(L("新建项目"))
                Menu {
                    Toggle(L("工作区显示详情"),isOn:Binding(get:{ !directoryMode },set:{ directoryMode = !$0 }))
                    Picker(L("工作区视图"),selection:$categoryView) {
                        Text(L("分组视图")).tag(false)
                        Text(L("分类视图")).tag(true)
                    }.pickerStyle(.inline)
                    Divider()
                    Button(L("全部展开")) { collapsed=[] }
                    Button(L("全部折叠")) { collapsed=Set(listing.groups) }
                } label: {
                    Image(systemName:"ellipsis").font(.system(size:14,weight:.medium))
                        .foregroundStyle(Chrome.secondary).frame(width:26,height:26)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(L("工作区选项")).accessibilityLabel(L("工作区选项"))
            }.padding(.horizontal,10).frame(height:38)
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(Chrome.secondary)
                TextField(L("搜索"),text:$query).textFieldStyle(.plain).focused($searchFocused)
                    .help(L("搜索项目、分组或便签正文") + " (⌘K)")
                    .onExitCommand {
                        guard !searchHasMarkedText else { return }
                        if !query.isEmpty { query="" } else { searchFocused=false; treeFocused=true }
                    }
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
                if query.isEmpty {
                    Text("⌘K").font(.system(size:11,weight:.medium)).foregroundStyle(Chrome.secondary)
                        .padding(.horizontal,4).frame(height:18)
                        .background(Chrome.secondary.opacity(0.09),in:RoundedRectangle(cornerRadius:4))
                        .allowsHitTesting(false).accessibilityHidden(true)
                } else {
                    Button { query = "" } label: { Image(systemName:"xmark.circle.fill").frame(width:24,height:24) }
                        .buttonStyle(.plain).accessibilityLabel(L("清除搜索"))
                }
            }.font(.system(size:12 + prefs.interfaceSize)).padding(.leading,8).padding(.trailing,5)
                .frame(height:28).background(Chrome.background,in:RoundedRectangle(cornerRadius:6))
                .overlay(RoundedRectangle(cornerRadius:6).stroke(searchFocused ? Chrome.mint : Chrome.stroke,lineWidth:1))
                .padding(.horizontal,12).padding(.bottom,4)
            if !book.ready && !book.error.isEmpty {
                Button(L("重试")) { book.load() }
            }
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
                Button { openSettings() } label: { Label(L("设置"),systemImage:"gearshape").frame(height:28).contentShape(Rectangle()) }
                Spacer(minLength:4)
                Button { prefs.section = "同步"; openSettings() } label: {
                    HStack(spacing:5) {
                        if autoSync.busy { DelayedProgress().controlSize(.small).frame(width:16,height:16) }
                        else { Image(systemName:autoSync.symbol).foregroundStyle(autoSync.failed ? Color.orange : Chrome.mint) }
                        Text(autoSync.caption).lineLimit(1).minimumScaleFactor(0.82)
                    }.frame(height:28).contentShape(Rectangle())
                }.help(autoSync.status.isEmpty ? L("同步设置") : Localization.message(autoSync.status))
                if autoSync.failed && !autoSync.busy {
                    Button { autoSync.retry() } label: { Image(systemName:"arrow.clockwise").frame(width:26,height:28) }
                        .help(L("重试")).accessibilityLabel(L("重试"))
                }
            }.buttonStyle(.plain).font(.system(size:12 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary)
                .padding(.horizontal,14).frame(height:34)
        }.frame(minWidth:220,idealWidth:280,maxWidth:380).background(Chrome.sidebar)
    }
    private func loadPostgresProfiles() {
        do { postgresProfiles = try Vault.read(PostgresProfile.vaultAccount).map(PostgresProfile.decode) ?? []; profilesReady=true }
        catch { profilesReady=false; model.message = error.localizedDescription }
    }
    private func persistPostgresProfiles(_ profiles:[PostgresProfile], preserveHostIDs:Bool = false, deleting:PostgresProfile? = nil) throws {
        guard !autoSync.busy else { throw CoreFailure(message:L("同步进行中，请稍后保存主机")) }
        let data = try JSONEncoder().encode(profiles)
        _ = try PostgresProfile.decode(data)
        var records = [PostgresProfile.vaultAccount:data]
        if let deleting {
            guard postgresProfiles.contains(deleting),
                  let raw = try JSONSerialization.jsonObject(with:JSONEncoder().encode(deleting)) as? [String:Any]
            else { throw CoreFailure(message:L("项目已变化，请重试")) }
            records[LocalVault.deletionAccount] = try Vault.store.recordDeletion("postgres",item:raw)
        }
        if preserveHostIDs {
            guard model.storageReady else { throw CoreFailure(message:L("本机加密资料尚未成功读取，禁止覆盖已有资料")) }
            records["hosts.v1"] = try JSONEncoder().encode(model.hosts)
        }
        try Vault.store.commit(records)
        postgresProfiles = profiles
        autoSync.schedule(after:5)
    }
    private func postgresRequest(_ profile:PostgresProfile, writable:Bool) throws -> [String:Any] {
        var request:[String:Any] = ["op":"pg_open","engine":profile.engine ?? "postgres","host":profile.host,"port":profile.port,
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
    private func testPostgres(_ profile:PostgresProfile, attempt:PostgresOpening) async throws {
        let handle = try await attempt.start(postgresRequest(profile,writable:false))
        _ = try Core.call(["op":"pg_close","id":handle])
    }
    private func savePostgres(_ profile: PostgresProfile) throws {
        let previous = postgresProfiles.first { $0.id == profile.id }
        var saved=profile
        saved.modified=previous?.modified
        guard saved != previous else { return }
        saved.modified=Date()
        var profiles = postgresProfiles.filter { $0.id != profile.id }
        profiles.append(saved)
        try persistPostgresProfiles(profiles, preserveHostIDs: profile.sshHostID != nil)
    }

    private func openPostgres(_ profile: PostgresProfile, writable: Bool, saved: PostgresProfile?, attempt:PostgresOpening) async throws {
        let request = try postgresRequest(profile, writable: writable)
        let epoch = workspaceEpoch
        let handle = try await attempt.start(request)
        do {
            guard workspaceEpoch == epoch else { throw CancellationError() }
            if let saved { try savePostgres(saved) }
        } catch {
            Task.detached { _ = try? Core.call(["op":"pg_close","id":handle]) }
            throw error
        }
        let tab = PostgresSession(handle:handle,profile:profile,writable:writable)
        model.postgresTabs.append(tab)
        model.selected = tab.id
        tab.run(objectsOnly:true)
    }

    private func closePostgres(_ tab:PostgresSession) {
        guard PostgresSession.confirmClose([tab]) else { return }
        tab.close()
        model.postgresTabs.removeAll { $0.id == tab.id }
        if model.selected == tab.id { model.selected = model.postgresTabs.last?.id ?? model.tabs.last?.id }
    }
    private func postgresRow(_ profile:PostgresProfile) -> some View {
        SidebarProjectRow(item:.postgres(profile),selected:selectedHost == profile.id,focused:treeFocused,directory:directoryMode) {
            if let attempt = openingProfiles[profile.id] {
                PostgresOpeningStatus(attempt:attempt)
                DelayedProgress().controlSize(.mini)
            } else if model.postgresTabs.contains(where:{ $0.profile.id == profile.id && !$0.closed }) {
                Circle().fill(Chrome.mint).frame(width:8,height:8).accessibilityLabel(L("已连接"))
            }
        }
            .onTapGesture(count:2) { openConnection(.postgres(profile)) }
            .simultaneousGesture(TapGesture().onEnded {
                selectedHost = profile.id; searchFocused = false; treeFocused = true
            })
            .contextMenu {
                Button(L("连接")) { openConnection(.postgres(profile)) }
                Button(L("编辑连接…")) { postgresEditor = profile }
                Button(L("复制连接")) {
                    var copy=profile
                    copy.id=UUID()
                    copy.name=L("{0} 副本",profile.name)
                    copy.password=nil
                    postgresEditor=copy
                }
                moveMenu(.postgres(profile))
                Divider()
                Button(L("删除"),role:.destructive) {
                    let alert = NSAlert()
                    alert.messageText = L("删除连接「{0}」？",profile.name)
                    alert.addButton(withTitle:L("取消"))
                    alert.addButton(withTitle:L("删除"))
                    guard alert.runModal() == .alertSecondButtonReturn else { return }
                    do { try persistPostgresProfiles(postgresProfiles.filter { $0.id != profile.id },deleting:profile) }
                    catch { model.message = error.localizedDescription }
                }
            }
    }
    private var topbar: some View {
        HStack(spacing:8) {
            Button { sidebarVisible.toggle() } label: { Image(systemName:"sidebar.left") }
                .buttonStyle(.plain).keyboardShortcut("b",modifiers:currentNote == nil ? .command : [.command,.shift]).help(L("切换侧栏"))
            if tabIDs.isEmpty {
                Label(L("会话"),systemImage:"terminal").foregroundStyle(Chrome.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing:8) {
                            ForEach(model.postgresTabs) { tab in
                                PostgresTab(session:tab,selected:model.selected == tab.id,
                                            select:{ model.selected = tab.id; selectActive() },close:{ closePostgres(tab) }).id(tab.id)
                            }
                            ForEach(model.tabs) { tab in
                                SessionTab(session:tab,selected:model.selected == tab.id,select: {
                                    model.selected = tab.id; selectActive(); focusTerminal()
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
                            authenticatorTabViews
                            noteTabs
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
            if let auth = currentAuthenticator {
                AuthenticatorPanel(profile:auth) { authenticatorEditor = auth }.id(auth.id)
            } else if let note = currentNote, let editor = editors[note.id] {
                NotePanel(editor:editor,book:book,note:note,
                    rename:{ notePrompt = NotePrompt(note:note,group:note.group) },
                    export:{ exportNote(note.id) }).id(ObjectIdentifier(editor))
            } else if let tab = currentDatabase {
                PostgresPanel(session:tab) {
                    postgresEditor = postgresProfiles.first { $0.id == tab.profile.id } ?? tab.profile
                }.id(tab.id)
            } else if let session = model.tabs.first(where: { $0.id == model.selected }) {
                SessionPanel(session:session,reconnect: {
                    reconnect(session)
                }).id(session.id)
            } else {
                VStack(spacing:14) {
                    Image(systemName:"terminal").font(.system(size:32 + prefs.interfaceSize,weight:.light)).foregroundStyle(Chrome.mint)
                    Text(L("没有打开的项目")).font(.system(size:18 + prefs.interfaceSize))
                    Text(connections.isEmpty ? L("添加 SSH、PostgreSQL 或 Markdown 便签。") : L("双击左侧项目，或选中后按回车。")).font(.system(size:12 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary)
                    if connections.isEmpty {
                        Button(L("新建项目")) { showNew = true }.fixedSize()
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
                statusBar.font(.system(size:11 + prefs.interfaceSize)).foregroundStyle(Chrome.secondary).padding(.horizontal,18).frame(height:compact ? 24 : 34).background(Chrome.sidebar).overlay(alignment:.top) { Chrome.stroke.frame(height:1) }
            }.frame(minWidth:600,maxWidth:.infinity,maxHeight:.infinity)
        }.background(Chrome.background).foregroundStyle(Chrome.primary).tint(Chrome.mint).frame(minWidth:900,minHeight:600)
            .background(SessionWindowShortcuts(closeSession: {
                if let a = currentAuthenticator { closeAuthenticator(a.id); return true }
                if let note = currentNote { closeNote(note); return true }
                if let tab = currentDatabase { closePostgres(tab); return true }
                guard let tab = model.tabs.first(where: { $0.id == model.selected }) ?? model.tabs.last else { return false }
                model.close(tab)
                return true
            },switchSession:switchSession,focusSearch:searchHosts).frame(width:0,height:0))
            .background {
                Group {
                    if !sidebarVisible {
                        Button("") {
                            showNew = true
                        }.keyboardShortcut("n")
                    }
                    if currentNote == nil {
                    Button("") { if let tab = currentTab { history = tab } else { searchHosts() } }.keyboardShortcut("f")
                    Button("",action:searchHosts).keyboardShortcut("i")
                    }
                    ForEach(1...9,id: \.self) { number in
                        Button("") {
                            let tabs = tabIDs
                            if number <= tabs.count { model.selected = tabs[number - 1] }
                        }.keyboardShortcut(KeyEquivalent(Character(String(number))))
                    }
                }.hidden()
            }
            .sheet(isPresented:$showNew,onDismiss: {
                #if !WORKSPACE_BASELINE
                guard let (kind, group) = pendingProject else { return }
                pendingProject = nil
                createProject(kind, group)
                #endif
            }) {
                ProjectChooser(group:defaultGroup, groups:destinations, bundle:editorBundle,
                               notesReady:book.ready, authReady:authenticatorsReady) { kind, group in
                    pendingProject = (kind, group)
                    showNew = false
                }.preferredColorScheme(prefs.scheme)
            }
            .sheet(item:$notePrompt,onDismiss: { if let n = currentNote { editors[n.id]?.focus() } }) { prompt in
                NoteForm(prompt:prompt,groups:destinations) { name,group in try savePrompt(prompt,name:name,group:group) }
            }
            #if WORKSPACE_BASELINE
            .sheet(item: $baselineUpload) { UploadSheet(session: $0) }
            #endif
            .sheet(item:$history,onDismiss:focusTerminal) { tab in TerminalHistory(session:tab) }
            .sheet(item:$authenticatorEditor) { a in AuthenticatorEditor(profile:a,save:saveAuthenticator) }
            .sheet(item:$postgresEditor) { profile in
                PostgresProfileEditor(profile:profile,
                                      isNew:!postgresProfiles.contains { $0.id == profile.id },
                                      hosts:model.hosts,save:savePostgres,connect:openPostgres,test:testPostgres)
            }
            .sheet(item:$connecting,onDismiss:{ replacement = nil; focusTerminal() }) { host in
                #if WORKSPACE_BASELINE
                ConnectSheet(host: host) { _, _, _, _ in }
                    .preferredColorScheme(prefs.scheme)
                #else
                ConnectSheet(host:host) { h,c,s,r in model.connect(h,credential:c,save:s,remember:r,replacing:replacement) }.preferredColorScheme(prefs.scheme)
                #endif
            }
            .alert("PocketSSH",isPresented:Binding(get:{ !model.message.isEmpty },set:{ if !$0 { model.message = "" } })) {
                if let host = model.failedConnection {
                    Button(L("编辑连接…")) { model.message = ""; model.failedConnection = nil; connecting = host }
                }
                Button(L("确定")) { model.message = ""; model.failedConnection = nil; focusTerminal() }
            } message: { Text(Localization.message(model.message)) }
            .onChange(of:model.selected) { old,new in
                if let old,book.openIDs.contains(old),!book.save() { model.message = book.error }
                if searchFocused || treeFocused,let old,!tabIDs.contains(old) {
                    if let n=currentNote { prepareEditor(n,focus:false) }
                    return
                }
                selectActive()
                if let n = currentNote { activate(n) }
                else if new == nil,let last = book.opened.last { activate(last) }
                else if currentDatabase == nil { focusTerminal() }
            }
            .onChange(of:model.tabs.count) { _,count in if count == 0 { focusTerminal() } }
            .onChange(of:collapsedGroups) { _,groups in
                UserDefaults.standard.set(groups.map(WorkspaceIndex.folderKey),forKey:"workspace.collapsed")
            }
            .onChange(of:collapsedCategories) { _,groups in
                UserDefaults.standard.set(Array(groups),forKey:"workspace.collapsedCategories")
            }
            .onChange(of:categoryView) { _,_ in
                if let id=selectedHost,let owner=listing.owners[id] { collapsed.remove(owner) }
                else { selection=nil }
            }
            .onAppear {
                listedCategoryView=categoryView
                collapsedCategories=Set(UserDefaults.standard.stringArray(forKey:"workspace.collapsedCategories") ?? [])
                model.load()
                loadPostgresProfiles()
                loadAuthenticators()
                book.load()
                #if WORKSPACE_BASELINE
                configureBaseline()
                #else
                if book.ready { noteStandby.schedule(editorBundle) }
                #endif
                let saved=Set(UserDefaults.standard.stringArray(forKey:"workspace.collapsed") ?? [])
                collapsedGroups=Set(projectGroups.filter { saved.contains(WorkspaceIndex.folderKey($0)) })
                if !book.ready { model.message = book.error }
                if let n = currentNote { activate(n) }
            }
            .onReceive(autoSync.$revision.dropFirst()) { _ in
                loadPostgresProfiles()
                loadAuthenticators()
                editors = editors.filter { book.openIDs.contains($0.key) }
                if let n = currentNote {
                    prepareEditor(n,focus:!searchFocused && !treeFocused && editors[n.id]?.web.window?.firstResponder === editors[n.id]?.web)
                }
                else if let id = model.selected,!tabIDs.contains(id) { model.selected = tabIDs.last }
                do { if let data = try Vault.read("hosts.v1") { model.hosts = try JSONDecoder().decode([Host].self,from:data) } }
                catch { model.message = L("同步资料读取失败，原资料已保留") }
            }
            .task(id:model.selected) {
                #if !WORKSPACE_BASELINE
                model.load()
                autoSync.startIfNeeded()
                await model.observeChanges()
                #endif
            }
            .onDisappear {
                noteStandby.clear()
                book.save()
                workspaceEpoch = UUID()
                for tab in model.tabs { tab.disconnect() }
                openingProfiles.values.forEach { $0.cancel() }
                // Keep only draft text and credential-free profile metadata on window reopen.
                model.postgresTabs = model.postgresTabs.compactMap { tab in
                    tab.close()
                    guard tab.hasDraft else { return nil }
                    let draft = PostgresSession(handle:0, profile:tab.profile, writable:false)
                    draft.closed = true
                    draft.sql = tab.sql
                    return draft
                }
                if let first = model.postgresTabs.first { model.selected = first.id }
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
            DelayedProgress().controlSize(.mini)
        }
    }
}

private extension Workspace {
    var currentNote:MarkdownNote? {
        guard let id = model.selected, book.openIDs.contains(id) else { return nil }
        return book.item(id)
    }
    var tabIDs:[UUID] { model.postgresTabs.map(\.id) + model.tabs.map(\.id) + authenticatorTabs + book.openIDs }
    var projectGroups:[String] { Array(Set(connections.map(\.group)).union(book.groups)).sorted(by:WorkspaceIndex.groupOrder) }
    var destinations:[String] { projectGroups.filter { $0 != "未分组" } + ["未分组"] }
    var defaultGroup:String {
        if categoryView { return "未分组" }
        if case .group(let group)=selection,projectGroups.contains(group) { return group }
        return connections.first { $0.id == selectedHost }?.group ?? "未分组"
    }
    var editorBundle:Bundle {
        Bundle.main.url(forResource:"PocketSSH_PocketSSH",withExtension:"bundle").flatMap { Bundle(url:$0) } ?? Bundle.module
    }
    func prepareEditor(_ note:MarkdownNote,focus:Bool) {
        if editors[note.id] == nil || editors[note.id]?.generation != book.generation[note.id] {
            let bundle = Bundle.main.url(forResource:"PocketSSH_PocketSSH",withExtension:"bundle").flatMap { Bundle(url:$0) } ?? Bundle.module
            editors[note.id] = NoteEditor(note,book:book,bundle:bundle,initialFocus:focus,standby:noteStandby)
        }
    }
    func activate(_ note:MarkdownNote) {
        book.open(note.id)
        prepareEditor(note,focus:true)
        selectedHost = note.id
        searchFocused = false; treeFocused = false
        model.selected = note.id
        selectActive()
        DispatchQueue.main.async { if !searchFocused && model.selected == note.id { editors[note.id]?.focus() } }
    }
    func closeNote(_ note:MarkdownNote) {
        guard let editor = editors[note.id] else { return }
        editor.flush { ok in
            guard ok else { model.message = book.error.isEmpty ? L("便签保存失败") : book.error; return }
            book.close(note.id)
            editors[note.id] = nil
            if model.selected == note.id { model.selected = tabIDs.last }
        }
    }
    func change(_ work:()throws->Void) {
        do { try work() } catch { model.message = error.localizedDescription }
    }
    func savePrompt(_ prompt:NotePrompt, name:String, group:String) throws {
        if prompt.folder {
            if prompt.originalFolder == name { return }
            guard !destinations.contains(name) else { throw CoreFailure(message:L("分组已存在")) }
            if let original=prompt.originalFolder { try reorganize(original,to:name); return }
            try book.group(name)
            query = ""; collapsedGroups.remove(name); selection = .group(name)
            return
        }
        var note = MarkdownNote(title:name,group:group)
        if let existing = prompt.note {
            guard let saved = book.item(existing.id) else { throw CoreFailure(message:L("便签不存在")) }
            note = saved; note.title = name; note.group = group; note.touch()
        }
        try book.put(note)
        query = ""; collapsedGroups.remove(group)
        activate(note)
    }
    func exportNote(_ id:UUID) {
        guard let note = book.item(id) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = note.title.replacingOccurrences(of:"/",with:"-") + ".md"
        panel.message = L("导出的 Markdown 和图片均未加密。")
        #if WORKSPACE_BASELINE
        let response = NotePanelBaseline.run(panel)
        #else
        let response = panel.runModal()
        #endif
        guard response == .OK,let url = panel.url else { return }
        Task { @MainActor in
            do {
                for ref in AttachmentStore.references(note.text) { try await book.attachments.ensureCached(ref) }
                try book.attachments.export(note.text,to:url)
            } catch { model.message = error.localizedDescription }
        }
    }
    func deleteNote(_ note:MarkdownNote) {
        let alert = NSAlert()
        alert.messageText = L("删除便签「{0}」？",note.title)
        alert.informativeText = L("删除后无法恢复。")
        alert.addButton(withTitle:L("取消"))
        alert.addButton(withTitle:L("删除"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        change {
            try book.remove(note.id)
            editors[note.id] = nil
            if model.selected == note.id { model.selected = tabIDs.last }
        }
    }
    @ViewBuilder func moveMenu(_ item:WorkspaceItem) -> some View {
        Menu(L("移动到分组")) {
            ForEach(destinations,id:\.self) { group in
                Button(group == "未分组" ? L("未分组") : group) {
                    _ = moveProject("pocketssh-item:"+item.id.uuidString,to:group)
                }.disabled(group == item.group)
            }
        }
    }
    @ViewBuilder func newItems(_ group:String) -> some View {
        ForEach(ProjectKind.allCases.filter { $0 != .folder }, id: \.self) { kind in
            Button { createProject(kind, group) } label: { Label(kind.title, systemImage:kind.icon) }
                .disabled(!kind.enabled(notes:book.ready, auth:authenticatorsReady))
        }
    }

    private func createProject(_ kind:ProjectKind, _ group:String) {
        guard kind.enabled(notes:book.ready, auth:authenticatorsReady) else { return }
        switch kind {
        case .ssh: connecting = Host(name:"",address:"",user:"",port:22,group:group)
        case .mysql, .postgres:
            postgresEditor = PostgresProfile(name:"",group:group == "未分组" ? "" : group,host:"",
                port:kind == .mysql ? 3306 : 5432,user:"",database:"",engine:kind == .mysql ? "mysql" : "postgres")
        case .note: notePrompt = NotePrompt(group:group)
        case .auth: authenticatorEditor = AuthenticatorProfile(group:group)
        case .folder: notePrompt = NotePrompt(group:"",folder:true)
        }
    }
    func moveProject(_ value:String,to group:String) -> Bool {
        guard value.hasPrefix("pocketssh-item:"),let id = UUID(uuidString:String(value.dropFirst("pocketssh-item:".count))),
              let row = connections.first(where: { $0.id == id }), row.group != group else { return false }
        change {
            switch row {
            case .authenticator(var a): a.group = group; try saveAuthenticator(a)
            case .note(var n): n.group = group; n.touch(); try book.put(n)
            case .ssh(var h): h.group = group; h.modified=Date(); try model.replaceHosts(model.hosts.map { $0.id == id ? h : $0 })
            case .postgres(var p): p.group = group; try savePostgres(p)
            }
            collapsed.remove(group)
            selectedHost=id
        }
        return true
    }
    func noteRow(_ note:MarkdownNote,match:String?) -> some View {
        SidebarProjectRow(item:.note(note),selected:selectedHost == note.id,focused:treeFocused,directory:directoryMode,match:match) { EmptyView() }
            .onTapGesture(count:2) { activate(note) }
            .simultaneousGesture(TapGesture().onEnded { selectedHost = note.id; searchFocused = false; treeFocused = true })
            .contextMenu {
                Button(L("打开")) { activate(note) }
                Button(L("重命名")) { notePrompt = NotePrompt(note:note,group:note.group) }
                Button(L("复制便签")) {
                    change { let copy = note.copy(suffix:L("副本")); try book.put(copy); activate(copy) }
                }
                Button(L("复制正文")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(note.text,forType:.string) }
                Button(L("导出 Markdown…")) { exportNote(note.id) }
                moveMenu(.note(note))
                Divider()
                Button(L("删除"),role:.destructive) { deleteNote(note) }
            }
    }
    @ViewBuilder var noteTabs: some View {
        ForEach(book.opened) { note in
            WorkspaceTab(title:note.title,detail:note.group + " · Markdown",selected:model.selected == note.id,
                         select:{ activate(note) },close:{ closeNote(note) }) {
                Image(systemName:"note.text").foregroundStyle(Chrome.mint)
            }.id(note.id)
        }
    }
    @ViewBuilder var statusBar: some View {
        HStack {
            if let note = currentNote {
                Text("Markdown")
                Text(L("{0} 字",note.text.count)).monospacedDigit()
                Spacer()
                Text(note.modified,style:.time).monospacedDigit()
                Text(!book.error.isEmpty ? L("保存失败") : book.dirty ? L("等待保存") : L("已保存"))
                    .foregroundStyle(book.error.isEmpty ? Chrome.mint : Color.orange)
            } else {
                Spacer()
                Text(currentDatabase?.profile.engineName ?? "SSH · UTF-8")
                Divider().frame(height:12)
                Text(L("{0} 个会话",model.tabs.count + model.postgresTabs.count))
            }
        }
    }
}

private extension Workspace {
    func loadAuthenticators() {
        do {
            authenticators = try Vault.read(AuthenticatorProfile.vaultAccount).map(AuthenticatorProfile.decode) ?? []
            authenticatorsReady = true
            authenticatorTabs.removeAll { id in !authenticators.contains { $0.id == id } }
        } catch { authenticatorsReady = false; model.message = error.localizedDescription }
    }
    func saveAuthenticator(_ input:AuthenticatorProfile) throws {
        try requireEditable()
        var value = input
        value.name = value.name.trimmingCharacters(in:.whitespacesAndNewlines)
        value.group = value.group.trimmingCharacters(in:.whitespacesAndNewlines)
        if value.group.isEmpty { value.group = "未分组" }
        value.secret = value.secret.filter { !$0.isWhitespace }.uppercased()
        value.modified = Date()
        var next = authenticators.filter { $0.id != value.id }; next.append(value)
        let data = try JSONEncoder().encode(next)
        _ = try AuthenticatorProfile.decode(data)
        try Vault.store.commit([AuthenticatorProfile.vaultAccount:data])
        authenticators = next
        autoSync.schedule(after:5)
    }
    func openAuthenticator(_ a:AuthenticatorProfile) {
        if !authenticatorTabs.contains(a.id) { authenticatorTabs.append(a.id) }
        model.selected = a.id; selectedHost = a.id; searchFocused = false; treeFocused = false
    }
    func closeAuthenticator(_ id:UUID) {
        authenticatorTabs.removeAll { $0 == id }
        if model.selected == id { model.selected = tabIDs.last }
    }
    func deleteAuthenticator(_ a:AuthenticatorProfile) {
        let alert = NSAlert()
        alert.messageText = L("删除验证器「{0}」？",a.name)
        alert.informativeText = L("删除将同步到其他设备。请确认仍有其他登录方式。")
        alert.addButton(withTitle:L("取消")); alert.addButton(withTitle:L("删除"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        change {
            try requireEditable()
            let next = authenticators.filter { $0.id != a.id }
            try Vault.store.commit([AuthenticatorProfile.vaultAccount:try JSONEncoder().encode(next),
                LocalVault.deletionAccount:try Vault.store.recordDeletion("authenticator",item:a.json)])
            authenticators = next; closeAuthenticator(a.id); autoSync.schedule(after:5)
        }
    }
    func authenticatorRow(_ a:AuthenticatorProfile) -> some View {
        SidebarProjectRow(item:.authenticator(a),selected:selectedHost == a.id,focused:treeFocused,directory:directoryMode) { EmptyView() }
            .onTapGesture(count:2) { openAuthenticator(a) }
            .simultaneousGesture(TapGesture().onEnded { selectedHost=a.id; searchFocused=false; treeFocused=true })
            .contextMenu {
                Button(L("打开")) { openAuthenticator(a) }
                Button(L("编辑验证器")) { authenticatorEditor=a }
                #if !WORKSPACE_BASELINE
                moveMenu(.authenticator(a))
                Divider()
                Button(L("删除"),role:.destructive) { deleteAuthenticator(a) }
                #endif
            }
    }
    @ViewBuilder var authenticatorTabViews:some View {
        ForEach(authenticatorTabs,id:\.self) { id in
            if let a = authenticators.first(where: { $0.id == id }) {
                WorkspaceTab(title:a.name,detail:a.account,selected:model.selected == id,
                    select:{ model.selected=id; selectActive() },close:{ closeAuthenticator(id) }) {
                    Image(systemName:"number.circle").foregroundStyle(Chrome.mint)
                }.id(id)
            }
        }
    }
}
