import Foundation
import CryptoKit

enum TreeTarget:Hashable {
    case group(String), item(UUID)
}

enum WorkspaceItem:Identifiable {
    case ssh(Host), postgres(PostgresProfile), note(MarkdownNote), authenticator(AuthenticatorProfile)
    var id:UUID {
        switch self { case .authenticator(let a): a.id; case .ssh(let h): h.id; case .postgres(let p): p.id; case .note(let n): n.id }
    }
    var category:String {
        switch self { case .ssh: "SSH"; case .postgres: "数据库"; case .note: "便签"; case .authenticator: "验证器" }
    }
    var name:String {
        switch self { case .authenticator(let a): a.name; case .ssh(let h): h.name; case .postgres(let p): p.name; case .note(let n): n.title }
    }
    var group:String {
        let value:String
        switch self { case .authenticator(let a): value=a.group; case .ssh(let h): value=h.group; case .postgres(let p): value=p.group; case .note(let n): value=n.group }
        return value.isEmpty ? "未分组" : value
    }
    var modified:Date? {
        switch self { case .authenticator(let a): a.modified; case .ssh(let h): h.modified; case .postgres(let p): p.modified; case .note(let n): n.modified }
    }
    // Only search metadata and note revision participate in cache invalidation.
    fileprivate var fields:[String] {
        switch self {
        case .ssh(let h): [h.address,h.user,String(h.port),"SSH"]
        case .postgres(let p): [p.host,p.user,p.database,String(p.port),"PostgreSQL"]
        case .note: ["Markdown","便签"]
        case .authenticator(let a): [a.issuer,a.account,"TOTP","验证器"]
        }
    }
}

struct WorkspaceListing {
    var groups:[String] = []
    var rows:[String:[UUID]] = [:]
    var owners:[UUID:String] = [:]
    var snippets:[UUID:String] = [:]
    func targets(collapsed:Set<String>) -> [TreeTarget] {
        groups.flatMap { group -> [TreeTarget] in
            [.group(group)] + (collapsed.contains(group) ? [] : (rows[group] ?? []).map(TreeTarget.item))
        }
    }
    func step(_ selection:TreeTarget?,by delta:Int,collapsed:Set<String>,itemsOnly:Bool) -> TreeTarget? {
        var order = targets(collapsed:collapsed)
        if itemsOnly {
            let items = order.filter { if case .item = $0 { return true }; return false }
            if !items.isEmpty { order = items }
        }
        guard !order.isEmpty else { return nil }
        guard let selection,let i = order.firstIndex(of:selection) else { return delta > 0 ? order.first : order.last }
        return order[min(order.count-1,max(0,i+delta))]
    }
}

final class WorkspaceIndex {
    private struct Key:Equatable {
        let id:UUID, name:String, group:String, fields:[String], revision:UUID?, modified:Date?
        init(_ item:WorkspaceItem) {
            id=item.id; name=item.name; group=item.group; fields=item.fields + [item.category,L(item.category)]; modified=item.modified
            if case .note(let n) = item { revision=n.revision } else { revision=nil }
        }
    }
    private var keys:[Key] = []
    private var folders = Set<String>()
    private var lastQuery = ""
    private var cached = WorkspaceListing()
    private typealias Match = (key:Key,rank:Int,snippet:String?)
    private var matches:[UUID:Match] = [:]

    func listing(_ items:[WorkspaceItem],folders:Set<String>,query:String,categorized:Bool = false) -> WorkspaceListing {
        let input = items.map(Key.init)
        if lastQuery == query && self.folders == folders && input == keys { return categorized ? categories(cached,items:items) : cached }
        if query != lastQuery { matches.removeAll(keepingCapacity:true) }
        var result = WorkspaceListing()
        var dates = [UUID:Date]()
        var names = [UUID:String]()
        var next = [UUID:Match]()
        for folder in folders where query.isEmpty || folder.localizedCaseInsensitiveContains(query) {
            result.rows[folder] = []
        }
        for (key,item) in zip(input,items) {
            let rank:Int
            var snippet:String?
            if query.isEmpty { rank=0 }
            else if let old=matches[key.id],old.key == key { rank=old.rank; snippet=old.snippet }
            else if key.name.localizedCaseInsensitiveContains(query) { rank=0 }
            else if key.group.localizedCaseInsensitiveContains(query) || key.fields.contains(where:{$0.localizedCaseInsensitiveContains(query)}) { rank=1 }
            else if case .note(let note) = item,
                    let hit=note.text.range(of:query,options:.caseInsensitive,locale:.current) {
                rank=2
                snippet=String(note.text[hit.lowerBound...].prefix(72)).replacingOccurrences(of:"\n",with:" ")
            }
            else { rank=3 }
            next[key.id]=(key,rank,snippet)
            if let snippet { result.snippets[key.id]=snippet }
            guard rank < 3 else { continue }
            result.rows[key.group,default:[]].append(key.id)
            result.owners[key.id]=key.group
            names[key.id]=key.name
            dates[key.id]=key.modified
        }
        result.groups = result.rows.keys.sorted(by:Self.groupOrder)
        for group in result.groups {
            result.rows[group]?.sort {
                let lhs=dates[$0] ?? .distantPast, rhs=dates[$1] ?? .distantPast
                if lhs != rhs { return lhs > rhs }
                let cmp=names[$0]!.localizedStandardCompare(names[$1]!)
                return cmp == .orderedSame ? $0.uuidString < $1.uuidString : cmp == .orderedAscending
            }
        }
        matches=next; keys=input; self.folders=folders; lastQuery=query; cached=result
        return categorized ? categories(result,items:items) : result
    }
    private func categories(_ source:WorkspaceListing,items:[WorkspaceItem]) -> WorkspaceListing {
        var result=WorkspaceListing()
        result.snippets=source.snippets
        for item in items where source.owners[item.id] != nil {
            result.rows[item.category,default:[]].append(item.id)
            result.owners[item.id]=item.category
        }
        let order=items.sorted {
            let lhs=$0.modified ?? .distantPast, rhs=$1.modified ?? .distantPast
            if lhs != rhs { return lhs > rhs }
            let cmp=$0.name.localizedStandardCompare($1.name)
            return cmp == .orderedSame ? $0.id.uuidString < $1.id.uuidString : cmp == .orderedAscending
        }.map(\.id)
        let ranks=Dictionary(uniqueKeysWithValues:order.enumerated().map { ($0.element,$0.offset) })
        result.groups=["SSH","数据库","便签","验证器"].filter { result.rows[$0] != nil }
        for group in result.groups { result.rows[group]?.sort { ranks[$0,default:0] < ranks[$1,default:0] } }
        return result
    }
    static func groupOrder(_ lhs:String,_ rhs:String) -> Bool {
        if lhs == "未分组" { return false }
        if rhs == "未分组" { return true }
        let order=lhs.localizedStandardCompare(rhs)
        return order == .orderedSame ? lhs < rhs : order == .orderedAscending
    }
    static func folderKey(_ group:String) -> String {
        Data(SHA256.hash(data:Data(group.utf8))).base64EncodedString()
    }
}

// Prepare cross-type edits before publishing either collection to the sidebar.
struct WorkspaceConnections {
    var hosts:[Host]
    var profiles:[PostgresProfile]

    mutating func moveGroup(_ source:String,to destination:String) {
        for i in hosts.indices where hosts[i].group == source { hosts[i].group=destination }
        for i in profiles.indices where profiles[i].group == source { profiles[i].group=destination }
    }

    mutating func removeHost(_ id:UUID,replacement:UUID?) throws {
        guard hosts.contains(where:{$0.id == id}) else { throw CoreFailure(message:L("项目已变化，请重试")) }
        if profiles.contains(where:{$0.sshHostID == id}) {
            guard let replacement,replacement != id,hosts.contains(where:{$0.id == replacement}) else {
                throw CoreFailure(message:L("选择替代主机"))
            }
            let updated=Date()
            for i in profiles.indices where profiles[i].sshHostID == id {
                profiles[i].sshHostID=replacement
                profiles[i].modified=updated
            }
        }
        hosts.removeAll { $0.id == id }
    }
}
