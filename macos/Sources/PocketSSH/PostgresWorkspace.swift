import AppKit
import SwiftUI

@MainActor final class PostgresSession: ObservableObject, Identifiable {
    let id = UUID()
    let handle: UInt64
    let profile: PostgresProfile
    let writable: Bool
    @Published var sql = ""
    @Published var sqlSelection: String?
    @Published var statement: String?
    @Published var objectMessage = ""
    @Published var resultMixed = false
    @Published var emptyResult = false
    var hasFilters: Bool { !appliedSort.isEmpty || !appliedFilter.isEmpty }
    @Published var resultLimited = false
    @Published var activeOperation = ""
    @Published var objectMode = "数据"
    @Published var objects: [[String?]] = [] {
        didSet {
            tableNames = Dictionary(grouping: objects.compactMap { row -> [String]? in
                guard row.count >= 2, let schema = row[0], let name = row[1] else { return nil }
                return [schema, name]
            }, by: { $0[0] }).mapValues { $0.map { $0[1] } }
        }
    }
    private var tableNames: [String:[String]] = [:]
    private var knownColumns: [String:[String]] = [:]
    private static let keywords = """
        SELECT FROM WHERE AND OR NOT NULL AS DISTINCT JOIN LEFT RIGHT INNER OUTER FULL CROSS ON USING
        ORDER BY GROUP HAVING LIMIT OFFSET ASC DESC WITH UNION ALL EXISTS BETWEEN LIKE ILIKE IS IN
        INSERT INTO VALUES UPDATE SET DELETE RETURNING CREATE ALTER DROP TABLE VIEW INDEX PRIMARY KEY
        CASE WHEN THEN ELSE END BEGIN COMMIT ROLLBACK EXPLAIN ANALYZE COUNT SUM AVG MIN MAX COALESCE
        CURRENT_DATE CURRENT_TIMESTAMP TRUE FALSE
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init)

    func completions(prefix: String, qualifier: String?) -> [String] {
        let lower = prefix.lowercased()
        func identifier(_ name: String) -> String {
            if name.range(of:"^[a-z_][a-z0-9_$]*$",options:.regularExpression) != nil,
               !Self.keywords.contains(name.uppercased()) { return name }
            return "\"" + name.replacingOccurrences(of:"\"",with:"\"\"") + "\""
        }
        var result: [String] = []
        var seen = Set<String>()
        func add(_ name: String, keyword: Bool = false) {
            guard name.lowercased().hasPrefix(lower) else { return }
            let candidate = keyword ? name : identifier(name)
            if seen.insert(candidate).inserted { result.append(candidate) }
        }
        if let qualifier {
            for name in tableNames[qualifier] ?? knownColumns[qualifier] ?? [] {
                add(name)
                if result.count >= 80 { break }
            }
        } else {
            for word in Self.keywords { add(word, keyword:true) }
            for column in Set(knownColumns.values.flatMap { $0 }).sorted() { add(column) }
            for schema in tableNames.keys.sorted() {
                add(schema)
                for table in tableNames[schema] ?? [] {
                    add(table)
                    if result.count >= 80 { return result }
                }
            }
        }
        return result
    }
    @Published var columns: [String] = []
    @Published var rows: [[String?]] = []
    @Published var message = ""
    @Published var busy = false
    @Published var closed = false
    @Published var object: [String?]?
    @Published var page = 0
    @Published var sortColumn = ""
    @Published var descending = false
    @Published var filterColumn = ""
    @Published var filterValue = ""
    private var appliedSort = ""
    private var appliedDescending = false
    private var appliedFilter = ""
    private var appliedValue = ""
    @Published var showingPreview = false
    @Published var viewingSQL = true

    private var rowLocators: [String?] = []
    private var pendingBrowse: (() -> Void)?
    private var browseRevision = 0
    @Published private(set) var resultUnavailable = false
    private var browseOptions: [[String]: (Int, String, Bool, String, String)] = [:]
    struct TablePosition {
        var widths: [CGFloat]
        var origin: NSPoint
    }
    var tablePositions: [[String]: TablePosition] = [:]
    var tablePositionKey: [String] {
        viewingSQL ? ["SQL"] : [objectMode] + (object?.compactMap { $0 } ?? [])
    }
    var editorSelection = NSRange(location:0,length:0)
    @Published var objectSearch = ""
    @Published var collapsedSchemas: Set<String> = []

    init(handle:UInt64, profile:PostgresProfile, writable:Bool) {
        self.writable = writable
        self.handle = handle
        var copy = profile
        copy.password = nil
        self.profile = copy
    }

    func runSQL() {
        guard !closed, !busy, viewingSQL else { return }
        let selected = sqlSelection?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if sqlSelection != nil && selected.isEmpty {
            message = L("请选择 SQL，或点击运行全部")
        } else if !selected.isEmpty {
            run(selected)
        } else if let statement = statement, !statement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            run(statement)
        } else {
            message = L("请选择 SQL，或点击运行全部")
        }
    }

    func run(_ statement:String? = nil, objectsOnly:Bool = false) {
        guard !busy, !closed else { return }
        let query = statement?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == false ? statement ?? sql : sql
        if !objectsOnly && query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { return }
        if !objectsOnly && viewingSQL && writable {
            do {
                let review = try Core.call(["op":"pg_review","sql":query])
                if review["confirm"] as? Bool != false {
                    let prompt = NSAlert()
                    prompt.alertStyle = .warning
                    prompt.messageText = L("确认执行 SQL？")
                    let scope = statement == nil ? L("运行全部") : sqlSelection == nil ? L("当前语句") : L("选中语句")
                    prompt.informativeText = [profile.name + " / " + profile.database,scope,L("此操作可能更改数据，执行后无法保证撤销。")].joined(separator:"\n")
                    prompt.addButton(withTitle:L("取消"))
                    prompt.addButton(withTitle:L("确认执行")).hasDestructiveAction = true
                    guard prompt.runModal() == .alertSecondButtonReturn else { return }
                }
            } catch { message = error.localizedDescription; return }
        }
        if !objectsOnly { showingPreview = false }
        execute(["op":objectsOnly ? "pg_objects" : "pg_query","id":handle,"sql":query],objectsOnly:objectsOnly)
    }
    private func execute(_ request:[String:Any], objectsOnly:Bool = false) {
        guard !busy, !closed else { return }
        busy = true
        activeOperation = request["op"] as? String ?? ""
        let revision = browseRevision
        let started = Date()
        if objectsOnly { objectMessage = "" }
        else { message = L("正在执行"); resultUnavailable = true }
        Task {
            defer {
                busy = false
                activeOperation = ""
                let next = pendingBrowse
                pendingBrowse = nil
                if !closed { next?() }
            }
            do {
                let result = try await Task.detached {
                    try Core.call(request)
                }.value
                guard !closed else { return }
                let values = (result["rows"] as? [[Any]] ?? []).map { $0.map { $0 as? String } }
                if objectsOnly {
                    objects = values
                    objectMessage = result["limited"] as? Bool == true ? L("对象列表已达到上限") : ""
                } else {
                    guard revision == browseRevision else { return }
                    resultUnavailable = false
                    rowLocators = (result["locators"] as? [Any] ?? []).map { $0 as? String }
                    rows = values
                    columns = (result["columns"] as? [[String:String]] ?? []).map { $0["name"] ?? "" }
                    if !viewingSQL, let object, object.count >= 2, let name = object[1] {
                        if showingPreview { knownColumns[name] = columns }
                        else if objectMode == "结构" { knownColumns[name] = values.compactMap { $0.first ?? nil } }
                    }
                    resultLimited = result["limited"] as? Bool == true
                    let returnsRows = !columns.isEmpty || result["row_result"] as? Bool == true
                    emptyResult = returnsRows && values.isEmpty && !resultLimited
                    let count = !returnsRows ? L("影响 {0} 行",result["affected"] as? Int ?? 0) : L("{0} 行",values.count)
                    message = count + " · " + String(Int(Date().timeIntervalSince(started) * 1000)) + " ms"
                    if resultLimited && !showingPreview { message += " · " + L("达到结果显示上限") }
                    resultMixed = result["mixed"] as? Bool == true
                    if resultMixed { message += " · " + L("仅显示首个结果集，请分别执行") }
                }
            } catch {
                guard !closed else { return }
                let detail = error.localizedDescription
                let code = detail.split(separator:" ").last.map(String.init) ?? ""
                let explanations = ["42601":L("SQL 语法错误"),"25006":L("当前事务为只读"),"57014":L("查询已取消或超时"),"42501":L("权限不足")]
                let status = explanations[code].map { $0 + " · " + detail } ?? detail
                if objectsOnly { objectMessage = status }
                else if revision == browseRevision { message = status }
                if !detail.hasPrefix("PostgreSQL SQLSTATE ") || code.hasPrefix("08") {
                    if request["op"] as? String != "pg_preview" || code.hasPrefix("08") { closed = true }
                }
            }
        }
    }

    func stop() {
        pendingBrowse = nil
        let handle = self.handle
        Task {
            do { _ = try await Task.detached { try Core.call(["op":"pg_cancel","id":handle]) }.value }
            catch { if busy { message = error.localizedDescription } }
        }
    }

    var hasDraft: Bool { !sql.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }

    static func confirmClose(_ tabs: [PostgresSession]) -> Bool {
        let draft = tabs.contains { $0.hasDraft }
        let busy = tabs.contains { $0.busy && !$0.closed }
        guard draft || busy else { return true }
        let alert = NSAlert()
        alert.messageText = draft ? L("放弃编辑器中的 SQL？") : L("关闭会话？")
        var warnings: [String] = []
        if busy { warnings.append(L("正在执行的 SQL 会请求取消，已生效的更改不会撤销。")) }
        if draft { warnings.append(L("关闭后无法恢复编辑器内容。")) }
        alert.informativeText = warnings.joined(separator:"\n")
        alert.addButton(withTitle:L("取消"))
        alert.addButton(withTitle:draft ? L("放弃并关闭") : L("关闭"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    func close() {
        closed = true
        guard handle != 0 else { return }
        let handle = self.handle
        Task.detached { _ = try? Core.call(["op":"pg_close","id":handle]) }
    }

    func browse(_ object:[String?], structure:Bool = false, indexes:Bool = false) {
        guard object.count >= 2, let schema = object[0], let table = object[1] else { return }
        guard !closed else { return }
        let mode = indexes ? "索引" : structure ? "结构" : "数据"
        if self.object == object, !viewingSQL, objectMode == mode, !resultUnavailable { return }
        if self.object == object, !viewingSQL, busy, objectMode == mode { return }
        if self.object != object {
            if let current = self.object {
                browseOptions[current.compactMap { $0 }] = (page, appliedSort, appliedDescending, appliedFilter, appliedValue)
            }
            columns = []; rows = []; resultLimited = false
            let options = browseOptions[object.compactMap { $0 }] ?? (0, "", false, "", "")
            (page, appliedSort, appliedDescending, appliedFilter, appliedValue) = options
            (sortColumn, descending, filterColumn, filterValue) = (appliedSort, appliedDescending, appliedFilter, appliedValue)
        }
        if objectMode != mode || viewingSQL { columns = []; rows = []; resultLimited = false }
        self.object = object
        objectMode = mode
        viewingSQL = false
        showingPreview = !indexes && !structure
        resultUnavailable = true
        message = L("正在执行")
        browseRevision += 1
        let request = { [weak self] in
            self?.loadObject(schema:schema, table:table, structure:structure, indexes:indexes)
        }
        if busy { pendingBrowse = { request() } }
        else { request() }
    }

    private func loadObject(schema: String, table: String, structure: Bool, indexes: Bool) {
        func literal(_ value:String) -> String {
            "E'" + value.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"'",with:"''") + "'"
        }
        if indexes {
            viewingSQL = false
            run("SELECT indexname, indexdef FROM pg_catalog.pg_indexes WHERE schemaname = \(literal(schema)) AND tablename = \(literal(table)) ORDER BY indexname")
        } else if structure {
            viewingSQL = false
            run("SELECT column_name, data_type, is_nullable, column_default FROM information_schema.columns WHERE table_schema = \(literal(schema)) AND table_name = \(literal(table)) ORDER BY ordinal_position")
        } else {
            refreshPreview()
        }
    }

    func applyPreview() {
        page = 0
        appliedSort = sortColumn; appliedDescending = descending
        appliedFilter = filterColumn; appliedValue = filterValue
        refreshPreview()
    }

    func refreshPreview() {
        guard let object, object.count >= 2, let schema = object[0], let table = object[1] else { return }
        showingPreview = true; viewingSQL = false
        execute(["op":"pg_preview","id":handle,"schema":schema,"table":table,"offset":page * 20,
                 "sort_column":appliedSort,"descending":appliedDescending,"filter_column":appliedFilter,"filter_value":appliedValue])
    }

    func inspect(row:Int,column:Int) async throws -> String {
        guard rows.indices.contains(row), rows[row].indices.contains(column) else { return "" }
        let displayed = rows[row][column] ?? "NULL"
        guard showingPreview, !busy, !resultUnavailable, rowLocators.indices.contains(row),
              let locator = rowLocators[row], let object, let schema = object[0], let table = object[1],
              columns.indices.contains(column) else { return displayed }
        let request: [String:Any] = ["op":"pg_preview","id":handle,"schema":schema,"table":table,
                                     "detail_column":columns[column],"locator":locator]
        busy = true
        activeOperation = "pg_preview"
        defer {
            busy = false
            activeOperation = ""
            let next = pendingBrowse
            pendingBrowse = nil
            if !closed { next?() }
        }
        let result = try await Task.detached { try Core.call(request) }.value
        let text = result["value"] as? String ?? "NULL"
        return result["limited"] as? Bool == true ? text + "\n\n" + L("长文本详情已达到显示上限") : text
    }

    func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = showingPreview ? "postgres-preview.csv" : "postgres-result.csv"
        if showingPreview { panel.message = L("仅导出当前页。长文本可能已截断，二进制字段显示字节数。") }
        else if resultLimited || resultMixed { panel.message = L("仅导出已显示的结果。") }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        func csv(_ fields:[String?]) -> String {
            fields.map { value in value.map { "\"" + $0.replacingOccurrences(of:"\"",with:"\"\"") + "\"" } ?? "" }.joined(separator:",")
        }
        do { try ([csv(columns.map(Optional.some))] + rows.map(csv)).joined(separator:"\r\n").write(to:url,atomically:true,encoding:.utf8) }
        catch { message = error.localizedDescription }
    }
}

struct PostgresPanel: View {
    @ObservedObject var session: PostgresSession
    @AppStorage("compactUI") private var compact = false

    @State private var filters = false
    let editConnection: () -> Void

    private var header: some View {
        HStack(spacing:10) {
            Button(action:editConnection) {
                HStack(spacing:6) {
                    Image(systemName:"cylinder")
                    Text(session.profile.name).fontWeight(.semibold).lineLimit(1)
                    Image(systemName:"chevron.down").font(.caption2)
                }
            }.foregroundStyle(Chrome.mint).help(L("编辑连接…"))
            Text("/  " + session.profile.database).foregroundStyle(Chrome.secondary).lineLimit(1)
            if session.profile.tls == .disabled {
                Image(systemName:"lock.open").foregroundStyle(.orange).help(L("关闭 TLS"))
            }
            Spacer()
            Label(session.closed ? L("已断开") : session.writable ? L("读写") : L("只读"),
                  systemImage:session.closed ? "bolt.slash" : session.writable ? "exclamationmark.triangle" : "lock")
                .font(.callout.weight(.medium)).fixedSize().padding(.horizontal,9).padding(.vertical,4)
                .foregroundStyle(session.closed ? Chrome.secondary : session.writable ? Color.orange : Chrome.mint)
                .background((session.writable ? Color.orange : Chrome.mint).opacity(0.11),in:RoundedRectangle(cornerRadius:6))
        }.buttonStyle(.plain).padding(.horizontal,12).frame(height:compact ? 36 : 44).background(Chrome.sidebar)
    }

    private var modes: some View {
        HStack(spacing:0) {
            ForEach(["数据","结构","索引","SQL"], id:\.self) { mode in
                let selected = session.viewingSQL ? mode == "SQL" : mode == session.objectMode
                Button {
                    if mode == "SQL" {
                        if !session.viewingSQL {
                            session.viewingSQL = true
                            session.showingPreview = false
                            session.columns = []; session.rows = []; session.message = ""
                            session.emptyResult = false
                        }
                    } else if let object = session.object {
                        session.browse(object,structure:mode == "结构",indexes:mode == "索引")
                    }
                } label: {
                    Text(L(mode)).padding(.horizontal,14).frame(height:compact ? 32 : 39)
                        .contentShape(Rectangle())
                        .foregroundStyle(selected ? Chrome.mint : Chrome.secondary)
                        .overlay(alignment:.bottom) { if selected { Chrome.mint.frame(height:2) } }
                }.disabled(session.busy || (mode != "SQL" && (session.closed || session.object == nil)))
            }
            Spacer()
            Button(L("停止")) { session.stop() }.keyboardShortcut(".",modifiers:.command)
                .disabled(!session.busy || session.activeOperation.isEmpty)
        }.padding(.horizontal,12).buttonStyle(.plain)
        .overlay(alignment:.bottom) { Chrome.stroke.frame(height:1) }
    }

    private var filterPanel: some View {
        VStack(alignment:.leading,spacing:12) {
            Picker(L("排序"),selection:$session.sortColumn) {
                Text(L("默认")).tag("")
                ForEach(session.columns,id:\.self) { Text($0).tag($0) }
            }
            Toggle(L("降序"),isOn:$session.descending)
            Picker(L("筛选"),selection:$session.filterColumn) {
                Text(L("默认")).tag("")
                ForEach(session.columns,id:\.self) { Text($0).tag($0) }
            }
            TextField(L("筛选值"),text:$session.filterValue).disabled(session.filterColumn.isEmpty)
            HStack {
                Button(L("清除")) {
                    session.sortColumn = ""; session.descending = false
                    session.filterColumn = ""; session.filterValue = ""
                    filters = false; session.applyPreview()
                }
                Spacer()
                Button(L("应用")) { filters = false; session.applyPreview() }.keyboardShortcut(.defaultAction)
            }
        }.buttonStyle(.automatic).padding(16).frame(width:300).disabled(session.busy || session.closed)
    }

    private var tools: some View {
        HStack(spacing:12) {
            if session.viewingSQL {
                Group {
                    Button(action:session.runSQL) { Label(L("运行 SQL"),systemImage:"play.fill").foregroundStyle(Chrome.mint) }
                        .keyboardShortcut("r",modifiers:.command).help(L("运行 SQL") + " (⌘R / ⌘↩)")
                    Button(L("运行全部")) { session.run() }.help(L("运行全部") + " (⌘⇧↩)")
                }.disabled(session.closed || session.busy || session.sql.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            } else {
                Text((session.object ?? []).prefix(2).compactMap { $0 }.joined(separator:"."))
                    .lineLimit(1).truncationMode(.middle).fontWeight(.semibold)
            }
            Spacer(minLength:0)
            if session.showingPreview {
                Group {
                    Button { filters.toggle() } label: {
                        Image(systemName:session.hasFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }.popover(isPresented:$filters) { filterPanel }.help(L("筛选"))
                    Button { session.refreshPreview() } label: { Image(systemName:"arrow.clockwise") }.help(L("刷新"))
                }.disabled(session.busy || session.closed)
            }
            Button(action:session.export) { Label(L("导出 CSV"),systemImage:"square.and.arrow.up") }
                .disabled(session.columns.isEmpty || session.busy || session.resultUnavailable)
        }.padding(.horizontal,12).frame(height:compact ? 32 : 39).buttonStyle(.borderless)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            header
            modes
            tools
            Divider()
            if session.viewingSQL {
                VSplitView {
                    PostgresSQLEditor(text:$session.sql,selection:$session.sqlSelection,statement:$session.statement,session:session)
                        .frame(minHeight:100,idealHeight:160)
                    resultTable
                }
            } else { resultTable }
            HStack(spacing:8) {
                if session.busy { DelayedProgress().controlSize(.mini) }
                if session.showingPreview {
                    Button { session.page -= 1; session.refreshPreview() } label: { Image(systemName:"chevron.left") }
                        .disabled(session.busy || session.page == 0 || session.closed).help(L("上一页"))
                    Text(session.resultUnavailable || session.rows.isEmpty ? "—" : "\(session.page * 20 + 1)–\(session.page * 20 + session.rows.count)")
                        .monospacedDigit().fixedSize()
                    Button { session.page += 1; session.refreshPreview() } label: { Image(systemName:"chevron.right") }
                        .disabled(session.busy || session.resultUnavailable || !session.resultLimited || session.closed).help(L("下一页"))
                    Text(L("预览值可能已截断")).lineLimit(1)
                }
                Spacer(minLength:0)
                Text(session.message).monospacedDigit().textSelection(.enabled).layoutPriority(1)
            }.font(.caption).foregroundStyle(Chrome.secondary).buttonStyle(.borderless)
                .padding(.horizontal,12).frame(minHeight:32).background(Chrome.sidebar)
        }.background(Chrome.background)
    }
    private var resultTable: some View {
        PostgresResultTable(columns:session.columns,rows:session.rows,available:!session.resultUnavailable,session:session,key:session.tablePositionKey,sort: session.showingPreview && !session.busy && !session.closed && !session.resultUnavailable ? { index in
            guard session.columns.indices.contains(index) else { return }
            let column = session.columns[index]
            session.descending = session.sortColumn == column && !session.descending
            session.sortColumn = column; session.applyPreview()
        } : nil).frame(minHeight:150)
            .opacity(session.resultUnavailable ? 0 : 1)
            .allowsHitTesting(!session.resultUnavailable)
            .overlay {
                if session.resultUnavailable && !session.viewingSQL {
                    Text(session.message).foregroundStyle(Chrome.secondary).textSelection(.enabled)
                } else if !session.busy && !session.resultUnavailable && session.emptyResult {
                    Text(L("没有结果")).font(.callout).foregroundStyle(Chrome.secondary)
                }
            }
    }

}

private struct PostgresSQLEditor: NSViewRepresentable {
    @Binding var text:String
    @Binding var selection:String?
    @Binding var statement:String?
    let session: PostgresSession

    private static let tokens = try! NSRegularExpression(pattern: #"(?is)--[^\r\n]*|/\*.*?\*/|\$([a-z_][a-z_0-9]*)?\$.*?\$\1?\$|\be'(?:\\.|''|[^'])*'|'(?:''|[^'])*'|"(?:""|[^"])*"|\b(?:select|from|where|join|on|as|and|or|not|null|insert|into|values|update|set|delete|returning|order|by|group|having|limit|offset|with|create|alter|drop|begin|commit|rollback)\b|\b[0-9]+(?:\.[0-9]+)?\b|;"#)

    final class Editor: NSTextView {
        weak var session: PostgresSession?

        private var suggestions: [String] = []
        private var activeIndex = 0
        private var replacement = NSRange(location:NSNotFound,length:0)
        private var pending: DispatchWorkItem?
        private var popup: NSPanel?

        private func dismissSuggestions() {
            pending?.cancel()
            pending = nil
            if let popup {
                popup.parent?.removeChildWindow(popup)
                popup.orderOut(nil)
            }
            suggestions.removeAll()
        }

        override func insertText(_ value: Any, replacementRange: NSRange) {
            dismissSuggestions()
            super.insertText(value,replacementRange:replacementRange)
            guard !hasMarkedText(), selectedRange().length == 0 else { return }
            let caret = selectedRange()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.selectedRange() == caret else { return }
                self.showSuggestions()
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline:.now() + .milliseconds(130),execute:work)
        }

        private func showSuggestions() {
            guard let window, window.firstResponder === self, !hasMarkedText() else { return }
            let range = rangeForUserCompletion
            guard range.location != NSNotFound else { return }
            let source = string as NSString
            let prefix = source.substring(with:range)
            let before = source.substring(to:range.location)
            guard prefix.first?.isLetter == true || prefix.first == "_" || before.last == "." else { return }
            let preceding = before as NSString
            let line = preceding.lineRange(for:NSRange(location:preceding.length,length:0))
            let currentLine = preceding.substring(from:line.location)
            guard !currentLine.contains("--"),
                  before.filter({ $0 == "'" }).count.isMultiple(of:2),
                  before.filter({ $0 == "\"" }).count.isMultiple(of:2),
                  before.components(separatedBy:"*/").last?.contains("/*") != true else { return }
            let matches = completions(forPartialWordRange:range,indexOfSelectedItem:nil) ?? []
            suggestions = Array(matches.filter { $0.caseInsensitiveCompare(prefix) != .orderedSame }.prefix(8))
            guard !suggestions.isEmpty else { return }
            replacement = range
            activeIndex = 0
            let panel = popup ?? NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],
                                         backing:.buffered,defer:false)
            popup = panel
            panel.hasShadow = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hidesOnDeactivate = true
            let size = NSSize(width:260,height:CGFloat(suggestions.count * 25 + 8))
            let content = NSView(frame:NSRect(origin:.zero,size:size))
            content.wantsLayer = true
            content.layer?.cornerRadius = 8
            content.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            for (index,title) in suggestions.enumerated() {
                let button = NSButton(title:title,target:self,action:#selector(chooseSuggestion(_:)))
                button.tag = index
                button.frame = NSRect(x:4,y:size.height - CGFloat((index + 1) * 25 + 4),width:252,height:25)
                button.isBordered = false
                button.alignment = .left
                button.font = .monospacedSystemFont(ofSize:13,weight:.regular)
                button.lineBreakMode = .byTruncatingTail
                button.toolTip = title
                button.wantsLayer = true
                button.layer?.cornerRadius = 5
                content.addSubview(button)
            }
            panel.contentView = content
            highlightSuggestion()
            let caret = firstRect(forCharacterRange:NSRange(location:range.location,length:0),actualRange:nil)
            let screen = window.screen?.visibleFrame ?? window.frame
            let x = max(screen.minX,min(caret.minX,screen.maxX-size.width))
            let y = caret.minY - size.height - 3
            panel.setFrame(NSRect(origin:NSPoint(x:x,y:y < screen.minY ? caret.maxY + 3 : y),size:size),display:true)
            window.addChildWindow(panel,ordered:.above)
        }

        private func highlightSuggestion() {
            for button in popup?.contentView?.subviews ?? [] {
                button.layer?.backgroundColor = button.tag == activeIndex
                    ? NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor : nil
            }
        }

        @objc private func chooseSuggestion(_ button:NSButton) {
            acceptSuggestion(button.tag)
        }

        private func acceptSuggestion(_ index:Int) {
            guard suggestions.indices.contains(index), selectedRange().location == NSMaxRange(replacement),
                  NSMaxRange(replacement) <= (string as NSString).length else { dismissSuggestions(); return }
            let value = suggestions[index]
            dismissSuggestions()
            super.insertText(value,replacementRange:replacement)
        }

        override func keyDown(with event:NSEvent) {
            if runShortcut(event) { return }
            if !suggestions.isEmpty && !hasMarkedText() {
                switch event.keyCode {
                case 125,126:
                    activeIndex = (activeIndex + (event.keyCode == 125 ? 1 : -1) + suggestions.count) % suggestions.count
                    highlightSuggestion()
                    return
                case 36,48,76:
                    acceptSuggestion(activeIndex)
                    return
                case 53:
                    dismissSuggestions()
                    return
                default: break
                }
            }
            dismissSuggestions()
            super.keyDown(with:event)
        }

        override func mouseDown(with event:NSEvent) {
            dismissSuggestions()
            super.mouseDown(with:event)
        }

        override func resignFirstResponder() -> Bool {
            dismissSuggestions()
            return super.resignFirstResponder()
        }

        override func viewWillMove(toWindow newWindow:NSWindow?) {
            dismissSuggestions()
            super.viewWillMove(toWindow:newWindow)
        }

        private func runShortcut(_ event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            let enter = event.keyCode == 36 || event.keyCode == 76
            if (modifiers == .command && (enter || event.charactersIgnoringModifiers == "r")) ||
                (enter && modifiers == [.command, .shift]) {
                dismissSuggestions()
                MainActor.assumeIsolated {
                    if modifiers.contains(.shift), let session, session.viewingSQL {
                        session.run()
                    } else {
                        session?.runSQL()
                    }
                }
                return true
            }
            return false
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            runShortcut(event) || super.performKeyEquivalent(with:event)
        }

        override var rangeForUserCompletion: NSRange {
            let caret = selectedRange()
            guard caret.length == 0, caret.location <= (string as NSString).length else { return NSRange(location:NSNotFound,length:0) }
            let text = string as NSString
            let before = text.substring(to:caret.location)
            let prefix = before.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
            let length = String(prefix.reversed()).utf16.count
            return NSRange(location:caret.location - length,length:length)
        }

        override func completions(forPartialWordRange range:NSRange, indexOfSelectedItem index:UnsafeMutablePointer<Int>?) -> [String]? {
            guard range.location != NSNotFound, NSMaxRange(range) <= (string as NSString).length else { return [] }
            let text = string as NSString
            let before = text.substring(to:range.location)
            let qualifier = before.last == "." ? String(before.dropLast().reversed().prefix {
                $0.isLetter || $0.isNumber || $0 == "_"
            }.reversed()) : nil
            let prefix = text.substring(with:range)
            index?.pointee = 0
            return MainActor.assumeIsolated { session?.completions(prefix:prefix,qualifier:qualifier) ?? [] }
        }

        override func insertTab(_ sender: Any?) {
            let range = rangeForUserCompletion
            if !hasMarkedText(), range.location != NSNotFound,
               range.length > 0 || (string as NSString).substring(to:range.location).hasSuffix("."),
               let matches = completions(forPartialWordRange:range,indexOfSelectedItem:nil), !matches.isEmpty {
                if matches.count == 1 { insertText(matches[0],replacementRange:range) }
                else { complete(sender) }
            } else {
                super.insertTab(sender)
            }
        }

        override func insertNewline(_ sender: Any?) {
            let buffer = string as NSString
            let line = buffer.lineRange(for:NSRange(location:selectedRange().location,length:0))
            let indent = buffer.substring(with:line).prefix { $0 == " " || $0 == "\t" }
            super.insertNewline(sender)
            if !indent.isEmpty { insertText(String(indent), replacementRange:selectedRange()) }
        }
    }

    final class EditorDelegate:NSObject,NSTextViewDelegate {
        var owner:PostgresSQLEditor
        private var boundaries: [NSTextCheckingResult] = []
        private var canSplit = true
        private var incremental = true
        private var editedRange: NSRange?
        func textView(_ textView:NSTextView, shouldChangeTextIn affectedCharRange:NSRange, replacementString:String?) -> Bool {
            editedRange = affectedCharRange
            return true
        }
        init(_ owner:PostgresSQLEditor) { self.owner = owner }
        func textDidChange(_ notification:Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            owner.text = editor.string
            highlight(editor)
            updateSelection(editor)
        }
        func textViewDidChangeSelection(_ notification:Notification) {
            if let editor = notification.object as? NSTextView { updateSelection(editor) }
        }
        func highlight(_ editor: NSTextView) {
            guard let storage = editor.textStorage else { return }
            let source = editor.string as NSString
            let simple = editor.string.rangeOfCharacter(from:CharacterSet(charactersIn:"'\"$\\")) == nil && !editor.string.contains("/*")
            let start: Int
            if incremental, simple, let edit = editedRange, edit.location <= source.length {
                let previous = max(0, edit.location - 1)
                start = source.lineRange(for:NSRange(location:previous,length:0)).location
            } else {
                start = 0
            }
            incremental = simple
            editedRange = nil
            let range = NSRange(location:start,length:source.length-start)
            storage.beginEditing()
            storage.addAttribute(.foregroundColor,value:NSColor.labelColor,range:range)
            let matches = PostgresSQLEditor.tokens.matches(in:editor.string,range:range)
            boundaries.removeAll { $0.range.location >= start }
            boundaries.append(contentsOf:matches.filter { source.substring(with:$0.range) == ";" })
            canSplit = editor.string.rangeOfCharacter(from:CharacterSet(charactersIn:"$\\")) == nil && !editor.string.contains("/*")
            for match in matches {
                let token = source.substring(with:match.range)
                if token == ";" { continue }
                let color: NSColor
                if token.hasPrefix("--") || token.hasPrefix("/*") { color = .secondaryLabelColor }
                else if token.contains("'") || token.hasPrefix("$") || token.hasPrefix("\"") { color = .systemGreen }
                else if token.first?.isNumber == true { color = .systemOrange }
                else { color = .systemBlue }
                storage.addAttribute(.foregroundColor,value:color,range:match.range)
            }
            storage.endEditing()
            if let ruler = editor.enclosingScrollView?.verticalRulerView as? LineRuler {
                ruler.updateLines(source)
                ruler.needsDisplay = true
            }
        }

        private func updateSelection(_ editor:NSTextView) {
            let range = editor.selectedRange()
            let string = editor.string as NSString
            owner.selection = range.length > 0 && NSMaxRange(range) <= string.length
                ? string.substring(with:range) : nil
            MainActor.assumeIsolated { owner.session.editorSelection = range }
            guard canSplit else { owner.statement = nil; return }
            let start = boundaries.last { $0.range.location < range.location }.map { NSMaxRange($0.range) } ?? 0
            let end = boundaries.first { $0.range.location >= range.location }.map { NSMaxRange($0.range) } ?? string.length
            owner.statement = string.substring(with:NSRange(location:start,length:end-start))
        }
    }

    func makeCoordinator() -> EditorDelegate { EditorDelegate(self) }
    final class LineRuler: NSRulerView {
        private var starts = [0]

        func updateLines(_ source:NSString) {
            var offsets = [0]
            var cursor = 0
            while cursor < source.length {
                cursor = NSMaxRange(source.lineRange(for:NSRange(location:cursor,length:0)))
                if cursor < source.length { offsets.append(cursor) }
            }
            starts = offsets
        }

        override func drawHashMarksAndLabels(in rect: NSRect) {
            guard let editor = clientView as? NSTextView, let layout = editor.layoutManager,
                  let container = editor.textContainer else { return }
            let visible = editor.visibleRect.offsetBy(dx:-editor.textContainerOrigin.x,dy:-editor.textContainerOrigin.y)
            let glyphs = layout.glyphRange(forBoundingRect:visible,in:container)
            guard glyphs.length > 0 else { return }
            let character = layout.characterIndexForGlyph(at:glyphs.location)
            var lo = 0
            var hi = starts.count
            while lo < hi {
                let middle = (lo + hi) / 2
                if starts[middle] <= character { lo = middle + 1 } else { hi = middle }
            }
            for index in max(0,lo - 1)..<starts.count {
                let cursor = starts[index]
                let number = index + 1
                let glyph = layout.glyphIndexForCharacter(at:cursor)
                let y = layout.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil).minY + editor.textContainerOrigin.y
                let point = convert(NSPoint(x:0,y:y),from:editor)
                if rect.minY - 18...rect.maxY ~= point.y {
                    String(number).draw(at:NSPoint(x:5,y:point.y),withAttributes:[
                        .font:NSFont.monospacedDigitSystemFont(ofSize:10,weight:.regular),
                        .foregroundColor:NSColor.secondaryLabelColor])
                }
                if point.y > rect.maxY { break }
            }
        }
    }

    func makeNSView(context:Context) -> NSScrollView {
        let scroll = NSScrollView()
        let editor = Editor(frame:NSRect(x:0,y:0,width:400,height:150))
        editor.session = session
        editor.textContainerInset = NSSize(width:8,height:10)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        scroll.documentView = editor
        scroll.hasVerticalScroller = true
        let ruler = LineRuler(scrollView:scroll,orientation:.verticalRuler)
        ruler.clientView = editor
        ruler.ruleThickness = 42
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        editor.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.usesFindBar = true
        editor.delegate = context.coordinator
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        context.coordinator.owner = self
        guard let editor = scroll.documentView as? NSTextView else { return }
        editor.backgroundColor = NSColor(Chrome.background)
        if editor.string != text {
            editor.string = text
            context.coordinator.highlight(editor)
            let selection = session.editorSelection
            if NSMaxRange(selection) <= (text as NSString).length { editor.setSelectedRange(selection) }
        }
    }
}

private struct PostgresResultTable: NSViewRepresentable {
    let columns: [String]
    let rows: [[String?]]
    let available: Bool
    let session: PostgresSession
    let key: [String]
    let sort: ((Int) -> Void)?
    final class ResultView: NSTableView {
        override func menu(for event:NSEvent) -> NSMenu? {
            guard let model = dataSource as? Model, model.available else { return nil }
            let point = convert(event.locationInWindow,from:nil)
            let row = self.row(at:point)
            let column = self.column(at:point)
            guard model.rows.indices.contains(row) else { return nil }
            if !selectedRowIndexes.contains(row) { selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false) }
            let menu = NSMenu()
            if model.rows[row].indices.contains(column) {
                let cell = menu.addItem(withTitle:L("复制单元格"),action:#selector(copyCell(_:)),keyEquivalent:"")
                cell.target = self
                cell.representedObject = model.rows[row][column] ?? "NULL"
            }
            menu.addItem(withTitle:L("复制所选行"),action:#selector(copy(_:)),keyEquivalent:"").target = self
            menu.addItem(withTitle:L("复制所选行及表头"),action:#selector(copyWithHeaders(_:)),keyEquivalent:"").target = self
            return menu
        }

        @objc func copyCell(_ sender:NSMenuItem) {
            guard (dataSource as? Model)?.available == true, let value = sender.representedObject as? String else { return }
            writeClipboard(value)
        }

        @objc func copyWithHeaders(_ sender:Any?) { copyRows(includeHeaders:true) }
        @objc func copy(_ sender:Any?) { copyRows(includeHeaders:false) }

        private func writeClipboard(_ value:String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value,forType:.string)
        }

        private func copyRows(includeHeaders:Bool) {
            guard let model = dataSource as? Model, model.available else { return }
            let values = selectedRowIndexes.compactMap { index in
                model.rows.indices.contains(index) ? model.rows[index].map { $0 ?? "NULL" }.joined(separator:"\t") : nil
            }
            guard !values.isEmpty else { return }
            let header = tableColumns.map(\.title).joined(separator:"\t")
            writeClipboard(((includeHeaders ? [header] : []) + values).joined(separator:"\n"))
        }
    }

    final class Model: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var rows: [[String?]] = []
        var sort: ((Int) -> Void)?
        var available = true
        weak var session: PostgresSession?
        var key: [String]?
        func savePosition(_ scroll:NSScrollView) {
            guard let key, let table = scroll.documentView as? NSTableView else { return }
            MainActor.assumeIsolated {
                session?.tablePositions[key] = .init(widths:table.tableColumns.map(\.width),origin:scroll.contentView.bounds.origin)
            }
        }
        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            if let index = Int(tableColumn.identifier.rawValue) { sort?(index) }
        }
        @objc func inspect(_ table: NSTableView) {
            guard available else { return }
            let row = table.clickedRow
            let column = table.clickedColumn
            guard rows.indices.contains(row), rows[row].indices.contains(column),
                  table.tableColumns.indices.contains(column) else { return }
            let title = table.tableColumns[column].title
            let displayed = rows[row][column] ?? "NULL"
            Task { @MainActor in
                let text: String
                do { text = try await session?.inspect(row:row,column:column) ?? displayed }
                catch { text = error.localizedDescription }
                guard let window = table.window else { return }
                let alert = NSAlert()
                alert.messageText = title
                let scroll = NSTextView.scrollableTextView()
                scroll.frame.size = NSSize(width:440,height:180)
                if let editor = scroll.documentView as? NSTextView {
                    editor.string = text
                    editor.isEditable = false
                }
                alert.accessoryView = scroll
                alert.beginSheetModal(for:window,completionHandler:nil)
            }
        }
        func numberOfRows(in tableView:NSTableView) -> Int { rows.count }
        func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int) -> NSView? {
            guard rows.indices.contains(row),
                  let index = tableColumn.flatMap({ Int($0.identifier.rawValue) }) else { return nil }
            let values = rows[row]
            guard values.indices.contains(index) else { return nil }
            let value = values[index]
            let cell = NSTextField(labelWithString:value ?? "NULL")
            cell.lineBreakMode = .byTruncatingTail
            cell.isSelectable = true
            if index == 0 {
                cell.textColor = .systemBlue
                cell.font = .monospacedSystemFont(ofSize:12,weight:.regular)
            }
            if value == nil {
                cell.textColor = .secondaryLabelColor
                cell.font = NSFontManager.shared.convert(.systemFont(ofSize:NSFont.systemFontSize),toHaveTrait:.italicFontMask)
            }
            return cell
        }
    }
    func makeCoordinator() -> Model { Model() }
    func makeNSView(context:Context) -> NSScrollView {
        let view = ResultView()
        view.allowsMultipleSelection = true
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.target = context.coordinator
        view.doubleAction = #selector(Model.inspect(_:))
        view.usesAlternatingRowBackgroundColors = false
        view.rowHeight = 28
        view.gridStyleMask = [.solidHorizontalGridLineMask]
        view.gridColor = NSColor(Chrome.stroke)
        view.backgroundColor = NSColor(Chrome.background)
        view.columnAutoresizingStyle = .noColumnAutoresizing
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        guard let view = scroll.documentView as? NSTableView else { return }
        view.backgroundColor = NSColor(Chrome.background)
        view.gridColor = NSColor(Chrome.stroke)
        context.coordinator.sort = sort
        context.coordinator.available = available
        guard available else { return }
        let changed = context.coordinator.key != key
        if changed {
            context.coordinator.savePosition(scroll)
            context.coordinator.key = key
            context.coordinator.session = session
        }
        guard changed || context.coordinator.rows != rows || view.tableColumns.map(\.title) != columns else { return }
        if view.tableColumns.map(\.title) != columns {
            view.tableColumns.forEach { view.removeTableColumn($0) }
            for (index,title) in columns.enumerated() {
                let column = NSTableColumn(identifier:NSUserInterfaceItemIdentifier(String(index)))
                column.title = title
                let sample = rows.prefix(30).compactMap { $0.indices.contains(index) ? $0[index]?.prefix(42).count : nil }
                column.width = CGFloat(min(340,max(90,max(title.count,sample.max() ?? 0) * 8 + 24)))
                view.addTableColumn(column)
            }
        }
        // AppKit may request old visible rows synchronously while columns change.
        context.coordinator.rows = rows
        view.reloadData()
        if changed {
            let position = session.tablePositions[key]
            if let widths = position?.widths, widths.count == columns.count {
                for (column,width) in zip(view.tableColumns,widths) { column.width = width }
            }
            scroll.contentView.scroll(to:position?.origin ?? .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    static func dismantleNSView(_ scroll:NSScrollView,coordinator:Model) {
        coordinator.savePosition(scroll)
    }
}

@MainActor final class PostgresOpening: ObservableObject {
    @Published var stage = ""
    private var ticket: UInt64?
    func cancel() {
        guard let ticket else { return }
        self.ticket = nil
        _ = try? Core.call(["op":"pg_abort","id":ticket])
        stage = L("连接已取消")
    }

    func start(_ request: [String:Any]) async throws -> UInt64 {
        guard let id = try Core.call(["op":"pg_prepare"])["id"] as? UInt64 else {
            throw CoreFailure(message:L("无法创建数据库会话"))
        }
        ticket = id
        stage = request["ssh"] == nil ? L("正在连接数据库") : L("正在连接 SSH 隧道")
        let monitor = Task {
            while ticket == id && request["ssh"] != nil {
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                if let info = try? Core.call(["op":"pg_stage","id":id]), info["database"] as? Bool == true {
                    stage = L("正在连接数据库")
                    break
                }
            }
        }
        defer {
            monitor.cancel()
            if ticket == id {
                ticket = nil
                _ = try? Core.call(["op":"pg_abort","id":id])
            }
            stage = ""
        }
        let reply = await Task.detached {
            Result { try Core.call(request.merging(["ticket":id]) { _,new in new }) }
        }.value
        guard ticket == id && !Task.isCancelled else {
            if let handle = try? reply.get()["id"] as? UInt64 {
                _ = try? Core.call(["op":"pg_close","id":handle])
            }
            throw CancellationError()
        }
        guard let handle = try reply.get()["id"] as? UInt64 else { throw CoreFailure(message:L("无法创建数据库会话")) }
        return handle
    }
}

struct PostgresOpeningStatus: View {
    @ObservedObject var attempt: PostgresOpening
    var body: some View {
        Button { attempt.cancel() } label: { Image(systemName:"xmark.circle") }
            .buttonStyle(.plain).help(attempt.stage + " · " + L("取消"))
    }
}

struct PostgresProfileEditor: View {
    @StateObject private var attempt = PostgresOpening()
    @Environment(\.dismiss) private var dismiss
    @State var profile: PostgresProfile
    @State private var enteredPassword = ""
    @State private var passwordVisible = false
    @State private var remember = true
    let isNew: Bool
    @State private var error = ""
    @State private var testSucceeded = false
    @State private var portText = ""
    @State private var saveOnConnect = true
    private var validPort: Bool {
        portText.allSatisfy { $0.isASCII && $0.isNumber } && (UInt16(portText) ?? 0) > 0
    }
    let hosts: [Host]
    let save: (PostgresProfile) throws -> Void
    let connect: (PostgresProfile,Bool,PostgresProfile?,PostgresOpening) async throws -> Void
    let test: (PostgresProfile,PostgresOpening) async throws -> Void
    @State private var testing = false
    @State private var writable = false
    @State private var connecting = false
    @State private var advanced = false
    private var working: Bool { testing || connecting }

    private func resetTest() { testSucceeded = false; error = "" }

    private func field(_ title: String, _ value: Binding<String>) -> some View {
        GridRow {
            Text(title)
            TextField(title, text: value).labelsHidden()
        }
    }

    private var settings: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text(L("连接名称")).frame(minWidth: 72, alignment: .trailing).gridColumnAlignment(.trailing)
                TextField(L("连接名称"), text: $profile.name).labelsHidden()
            }
            field(L("分组"), $profile.group)
            GridRow {
                Text(L("主机地址"))
                HStack(spacing: 8) {
                    TextField(L("主机地址"), text: $profile.host).labelsHidden()
                    Text(L("端口"))
                    TextField(L("端口"), text: $portText).labelsHidden().frame(width: 64)
                        .onChange(of: portText) { _, value in
                            resetTest()
                            if validPort, let port = UInt16(value) { profile.port = port }
                        }
                }
            }
            if !validPort {
                GridRow {
                    Color.clear.frame(width: 0, height: 0)
                    Text(L("端口必须为 1–65535")).foregroundStyle(.red).font(.caption)
                }
            }
            field(L("用户名"), $profile.user)
            field(L("数据库名"), $profile.database)
            GridRow {
                Text(L("密码"))
                HStack {
                    Group {
                        if passwordVisible { TextField(L("密码"),text:$enteredPassword) }
                        else { SecureField(L("密码"),text:$enteredPassword) }
                    }.labelsHidden()
                    Button { passwordVisible.toggle() } label: {
                        Image(systemName:passwordVisible ? "eye.slash" : "eye")
                    }.buttonStyle(.borderless)
                        .accessibilityLabel(L(passwordVisible ? "隐藏密码" : "显示密码"))
                        .help(L(passwordVisible ? "隐藏密码" : "显示密码"))
                }
            }
            GridRow {
                Color.clear.frame(width: 0, height: 0)
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(L("加密保存数据库密码"), isOn: $remember)
                    Toggle(L("连接时保存配置"), isOn: $saveOnConnect)
                }
            }
            GridRow {
                Text(L("连接模式"))
                Picker(L("连接模式"), selection: $writable) {
                    Text(L("只读")).tag(false)
                    Text(L("读写")).tag(true)
                }.labelsHidden().pickerStyle(.segmented)
            }
        }
    }

    private var security: some View {
        DisclosureGroup(isExpanded: $advanced) {
            VStack(alignment: .leading, spacing: 8) {
                Picker(L("SSH 隧道"), selection: $profile.sshHostID) {
                    Text(L("直接连接")).tag(UUID?.none)
                    ForEach(hosts) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("TLS", selection: $profile.tls) {
                    Text(L("验证证书和主机名")).tag(PostgresProfile.TLS.verifyFull)
                    Text(L("关闭 TLS")).tag(PostgresProfile.TLS.disabled)
                }
                if profile.tls == .verifyFull {
                    TextField("CA PEM", text: Binding(get: { profile.ca ?? "" }, set: { profile.ca = $0.isEmpty ? nil : $0 }), axis: .vertical)
                        .lineLimit(1...4)
                } else {
                    Text(L("关闭 TLS 后，数据库流量可能以明文传输。")).font(.caption).foregroundStyle(.orange)
                }
            }.padding(.top, 8)
        } label: {
            HStack {
                Text(L("SSH 隧道与 TLS"))
                Spacer()
                Text(profile.sshHostID == nil ? L("直接连接") : "SSH").foregroundStyle(.secondary)
                Text("·").foregroundStyle(.secondary)
                Text(profile.tls == .disabled ? L("TLS 已关闭") : "TLS")
                    .foregroundStyle(profile.tls == .disabled ? Color.orange : Color.secondary)
            }
        }
    }

    private func showFailure(_ failure: Error) {
        if profile.tls == .verifyFull, (failure as? CoreFailure)?.message == "服务器不支持 TLS" {
            advanced = true
            error = L("服务器不支持 TLS。请检查服务器设置，或手动关闭 TLS 后重试。")
        } else {
            error = failure.localizedDescription
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(title: "PostgreSQL", subtitle: L(isNew ? "新建连接" : "编辑连接"), symbol: "cylinder")
            settings.disabled(working)
            Divider()
            security.disabled(working)
            Divider()
            if working { Text(attempt.stage).foregroundStyle(Chrome.secondary) }
            if !error.isEmpty { Text(error).foregroundStyle(testSucceeded ? Chrome.mint : Color.red) }
            HStack {
                Button(L("测试连接")) {
                    var copy = profile
                    copy.password = enteredPassword
                    testing = true
                    testSucceeded = false; error = ""
                    let start = Date()
                    Task {
                        defer { testing = false }
                        do {
                            try await test(copy,attempt)
                            testSucceeded = true
                            self.error = L("数据库连接成功") + " · " + String(Int(Date().timeIntervalSince(start) * 1000)) + " ms"
                        } catch is CancellationError { self.error = L("连接已取消") } catch { showFailure(error) }
                    }
                }.disabled(working || !validPort)
                if working { DelayedProgress().controlSize(.mini) }
                Spacer()
                Button(L("取消")) { if working { attempt.cancel() } else { dismiss() } }.keyboardShortcut(.cancelAction)
                Button(L("保存")) {
                    var copy = profile
                    copy.password = remember ? enteredPassword : nil
                    do { try save(copy); dismiss() }
                    catch { testSucceeded = false; self.error = error.localizedDescription }
                }.disabled(working || !validPort)
                Button(L(saveOnConnect ? "保存并连接" : "连接")) {
                    var copy = profile
                    copy.password = enteredPassword
                    var saved = copy
                    saved.password = remember ? enteredPassword : nil
                    let record = saveOnConnect ? saved : nil
                    connecting = true
                    resetTest()
                    Task {
                        defer { connecting = false }
                        do { try await connect(copy,writable,record,attempt); dismiss() }
                        catch is CancellationError { self.error = L("连接已取消") } catch { showFailure(error) }
                    }
                }.keyboardShortcut(.defaultAction).buttonStyle(AccentButton(verticalPadding: 0, height: 30)).disabled(working || !validPort)
            }.controlSize(.large)
        }.padding(28).frame(width:540).background(Chrome.panel)
        .interactiveDismissDisabled(working)
        .onDisappear { attempt.cancel() }
        .onChange(of: profile) { _, _ in
            resetTest()
        }
        .onChange(of: enteredPassword) { _, _ in resetTest() }
        .onAppear { portText = String(profile.port); enteredPassword = profile.password ?? ""; remember = isNew || profile.password != nil }
        .onDisappear { passwordVisible = false; enteredPassword = "" }
    }
}

struct PostgresObjects: View {
    @ObservedObject var session: PostgresSession

    @AppStorage("compactUI") private var compact = false
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(L("数据库对象")).font(.headline)
                Spacer()
                Button { session.run(objectsOnly:true) } label: {
                    Image(systemName:"arrow.clockwise").frame(width:26,height:26)
                }.buttonStyle(.plain)
                 .help(L("刷新"))
                 .accessibilityLabel(L("刷新"))
                 .disabled(session.busy || session.closed)
            }
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(Chrome.secondary)
                TextField(L("搜索表或视图"),text:$session.objectSearch).textFieldStyle(.plain)
            }.padding(.horizontal,8).frame(height:compact ? 27 : 32)
                .background(Chrome.background,in:RoundedRectangle(cornerRadius:7))
                .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(Chrome.stroke))
            if !session.objectMessage.isEmpty { Text(session.objectMessage).font(.caption) }
            if !session.busy && session.objectMessage.isEmpty && session.objects.isEmpty {
                Text(L("没有可用的表或视图")).foregroundStyle(Chrome.secondary)
            }
            if !session.objectSearch.isEmpty && !session.objects.isEmpty && !session.objects.contains(where: {
                $0.prefix(2).compactMap { $0 }.joined(separator:".").localizedCaseInsensitiveContains(session.objectSearch)
            }) { Text(L("没有匹配的表或视图")).foregroundStyle(Chrome.secondary) }
            PostgresObjectOutline(session:session,objects:session.objects,searchText:session.objectSearch,
                                  selected:session.object,compact:compact)
        }.font(.system(size:13)).background(Chrome.sidebar)
    }
}

private struct PostgresObjectOutline: NSViewRepresentable {
    let session: PostgresSession
    let objects: [[String?]]
    let searchText: String
    let selected: [String?]?
    let compact: Bool

    final class Node: NSObject {
        let title: String
        let object: [String?]?
        var children: [Node] = []
        init(_ title:String, object:[String?]? = nil) {
            self.title = title
            self.object = object
        }
    }

    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        var owner: PostgresObjectOutline
        var roots: [Node] = []
        var groups: [String:Node] = [:]
        var leaves: [[String?]:Node] = [:]
        var source: [[String?]] = []
        var search = ""
        var updating = false

        init(_ owner:PostgresObjectOutline) { self.owner = owner }

        func outlineView(_ view:NSOutlineView, numberOfChildrenOfItem item:Any?) -> Int {
            (item as? Node)?.children.count ?? roots.count
        }
        func outlineView(_ view:NSOutlineView, child index:Int, ofItem item:Any?) -> Any {
            ((item as? Node)?.children ?? roots)[index]
        }
        func outlineView(_ view:NSOutlineView, isItemExpandable item:Any) -> Bool {
            (item as? Node)?.object == nil
        }
        func outlineView(_ view:NSOutlineView, shouldSelectItem item:Any) -> Bool {
            (item as? Node)?.object != nil && MainActor.assumeIsolated { !owner.session.closed }
        }
        func outlineViewSelectionDidChange(_ notification:Notification) {
            guard !updating, let view = notification.object as? NSOutlineView, view.selectedRow >= 0,
                  let object = (view.item(atRow:view.selectedRow) as? Node)?.object else { return }
            MainActor.assumeIsolated { owner.session.browse(object) }
        }
        func outlineViewItemDidExpand(_ notification:Notification) { saveExpansion(notification, expanded:true) }
        func outlineViewItemDidCollapse(_ notification:Notification) { saveExpansion(notification, expanded:false) }
        private func saveExpansion(_ notification:Notification, expanded:Bool) {
            guard !updating, search.isEmpty, let node = notification.userInfo?["NSObject"] as? Node else { return }
            MainActor.assumeIsolated {
                if expanded { owner.session.collapsedSchemas.remove(node.title) }
                else { owner.session.collapsedSchemas.insert(node.title) }
            }
        }
        func outlineView(_ view:NSOutlineView, viewFor column:NSTableColumn?, item:Any) -> NSView? {
            guard let node = item as? Node else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("pg-object")
            let cell = view.makeView(withIdentifier:identifier,owner:nil) as? NSTableCellView ?? makeCell(identifier)
            cell.textField?.stringValue = node.object == nil ? "\(node.title)  \(node.children.count)" : node.title
            cell.textField?.font = .systemFont(ofSize:13,weight:node.object == nil ? .semibold : .regular)
            cell.textField?.textColor = NSColor(node.object == nil ? Chrome.secondary : Chrome.primary)
            cell.imageView?.contentTintColor = NSColor(Chrome.secondary)
            cell.imageView?.image = NSImage(systemSymbolName:node.object == nil ? "folder" :
                                            node.object?.last == "VIEW" ? "eye" : "tablecells",accessibilityDescription:nil)
            cell.toolTip = node.object?.prefix(2).compactMap { $0 }.joined(separator:".") ?? node.title
            return cell
        }

        private func makeCell(_ identifier:NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = identifier
            let text = NSTextField(labelWithString:"")
            text.lineBreakMode = .byTruncatingTail
            text.maximumNumberOfLines = 1
            let icon = NSImageView()
            [icon,text].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview($0) }
            cell.textField = text
            cell.imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:3),
                icon.centerYAnchor.constraint(equalTo:cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant:14),
                icon.heightAnchor.constraint(equalToConstant:14),
                text.leadingAnchor.constraint(equalTo:icon.trailingAnchor,constant:6),
                text.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-4),
                text.centerYAnchor.constraint(equalTo:cell.centerYAnchor)
            ])
            return cell
        }

        @MainActor func update(_ view:NSOutlineView) {
            let session = owner.session
            updating = true
            defer { updating = false }
            if source != owner.objects {
                source = owner.objects
                let retained = Set(source)
                leaves = leaves.filter { retained.contains($0.key) }
                groups = [:]
                for object in source {
                    guard object.count >= 2, let schema = object[0], let name = object[1] else { continue }
                    if leaves[object] == nil { leaves[object] = Node(name,object:object) }
                    if groups[schema] == nil { groups[schema] = Node(schema) }
                }
            } else if search == owner.searchText && !roots.isEmpty {
                synchronizeSelection(view)
                return
            }
            search = owner.searchText
            for node in groups.values { node.children.removeAll(keepingCapacity:true) }
            for object in source {
                guard let leaf = leaves[object], let schema = object[0] else { continue }
                if search.isEmpty || "\(schema).\(leaf.title)".localizedCaseInsensitiveContains(search) {
                    groups[schema]?.children.append(leaf)
                }
            }
            roots = groups.values.filter { !$0.children.isEmpty }.sorted { $0.title < $1.title }
            view.reloadData()
            for group in roots {
                if !search.isEmpty || !session.collapsedSchemas.contains(group.title) { view.expandItem(group) }
                else { view.collapseItem(group) }
            }
            synchronizeSelection(view)
        }

        @MainActor private func synchronizeSelection(_ view:NSOutlineView) {
            let row = owner.selected.flatMap { leaves[$0] }.map { view.row(forItem:$0) } ?? -1
            if row >= 0, view.selectedRow != row { view.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false) }
            else if row < 0, view.selectedRow >= 0 { view.deselectAll(nil) }
        }
    }

    final class Outline: NSOutlineView {
        override func mouseDown(with event:NSEvent) {
            let point = convert(event.locationInWindow,from:nil)
            let row = self.row(at:point)
            let modifiers = event.modifierFlags.intersection([.control,.command,.shift,.option])
            if modifiers.isEmpty, row >= 0, let node = item(atRow:row) as? Node, node.object != nil,
               let coordinator = delegate as? Coordinator, coordinator.outlineView(self,shouldSelectItem:node) {
                window?.makeFirstResponder(self)
                selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
                return
            }
            super.mouseDown(with:event)
        }

        override func menu(for event:NSEvent) -> NSMenu? {
            let row = self.row(at:convert(event.locationInWindow,from:nil))
            guard row >= 0, let object = (item(atRow:row) as? Node)?.object else { return nil }
            let menu = NSMenu()
            for (title,action) in [(L("查看结构"),#selector(showStructure(_:))),
                                   (L("查看索引"),#selector(showIndexes(_:))),
                                   (L("复制表名"),#selector(copyName(_:)))] {
                let item = menu.addItem(withTitle:title,action:action,keyEquivalent:"")
                item.target = self
                item.representedObject = object
            }
            return menu
        }
        @objc func showStructure(_ item:NSMenuItem) { open(item,structure:true) }
        @objc func showIndexes(_ item:NSMenuItem) { open(item,structure:false) }
        private func open(_ item:NSMenuItem,structure:Bool) {
            guard let object = item.representedObject as? [String?], let controller = delegate as? Coordinator else { return }
            MainActor.assumeIsolated { controller.owner.session.browse(object,structure:structure,indexes:!structure) }
        }
        @objc func copyName(_ item:NSMenuItem) {
            guard let object = item.representedObject as? [String?] else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(object.prefix(2).compactMap { $0 }.joined(separator:"."),forType:.string)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context:Context) -> NSScrollView {
        let scroll = NSScrollView()
        let view = Outline()
        let column = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("objects"))
        view.addTableColumn(column)
        view.outlineTableColumn = column
        view.headerView = nil
        view.indentationPerLevel = 12
        view.style = .plain
        view.backgroundColor = .clear
        view.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        view.autoresizingMask = [.width]
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        guard let view = scroll.documentView as? NSOutlineView else { return }
        context.coordinator.owner = self
        view.rowHeight = compact ? 26 : 30
        context.coordinator.update(view)
    }
}

struct PostgresTab:View {
    @ObservedObject var session:PostgresSession
    let selected:Bool
    let select:()->Void
    let close:()->Void
    var body:some View {
        WorkspaceTab(title:session.profile.name,
                     detail:"PostgreSQL · \(session.profile.user)@\(session.profile.host):\(session.profile.port)",
                     selected:selected,select:select,close:close) {
            if session.closed {
                Image(systemName:"circle").font(.system(size:8)).foregroundStyle(Chrome.secondary)
                    .accessibilityLabel(L("已断开"))
            } else if session.busy {
                DelayedProgress().controlSize(.mini)
            } else {
                Image(systemName:"circle.fill").font(.system(size:8)).foregroundStyle(Chrome.mint)
                    .accessibilityLabel(L("已连接"))
            }
        }
    }
}
