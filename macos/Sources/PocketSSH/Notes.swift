import Foundation
import Combine
import CryptoKit

struct MarkdownNote: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var group: String
    var text = ""
    var modified = Date()
    var revision = UUID()

    mutating func touch() { modified = Date(); revision = UUID() }
    func copy(suffix: String) -> Self {
        var item = self
        item.id = UUID()
        item.title = L("{0} {1}",title,suffix)
        item.touch()
        return item
    }
    static func validate(_ items: [Self]) throws {
        guard Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ !$0.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !$0.group.isEmpty }) else {
            throw CoreFailure(message:L("便签资料无效"))
        }
    }

    // A missing item represents deletion only when it was in this provider's baseline.
    static func merge(local:[Self], remote:[Self], baseline:[UUID:UUID]) -> [Self] {
        let cloud = Dictionary(uniqueKeysWithValues:remote.map { ($0.id,$0) })
        let ids = Set(local.map(\.id))
        var result: [Self] = []
        for item in local {
            let previous = baseline[item.id]
            guard let other = cloud[item.id] else {
                if previous != item.revision { result.append(item) }
                continue
            }
            if item.revision == previous { result.append(other) }
            else {
                result.append(item)
                if other.revision != previous && other.revision != item.revision {
                    result.append(other.copy(suffix:L("（冲突副本）")))
                }
            }
        }
        result += remote.filter { !ids.contains($0.id) && baseline[$0.id] != $0.revision }
        return result
    }
}

@MainActor final class NoteBook: ObservableObject {
    static let shared = NoteBook()
    private struct Archive: Codable {
        var version = 1
        var items: [MarkdownNote] = []
        var groups: Set<String> = []
    }
    // The vault is the atomic commit point. Body files are immutable and
    // use independent random keys so a password change only rewrites the vault.
    private struct Body: Codable {
        let file: UUID
        let key: Data
        let digest: Data
    }
    private struct DiskArchive: Codable {
        let version: Int
        let headers: [MarkdownNote]
        let groups: [String]
        let bodies: [String:Body]
    }
    private var bodies = [String:Body]()
    private var bodyDirectory:URL { vault.directory.appendingPathComponent("notes-v4",isDirectory:true) }
    private func bodyURL(_ id:UUID)->URL { bodyDirectory.appendingPathComponent(id.uuidString+".enc") }
    private func restoreArchive(_ data:Data) throws -> Archive {
        if let disk = try? JSONDecoder().decode(DiskArchive.self,from:data) {
            guard disk.version == 4,disk.bodies.count == disk.headers.count else { throw AttachmentStore.invalid }
            var items = disk.headers
            for i in items.indices {
                guard let ref = disk.bodies[items[i].id.uuidString],ref.key.count == 32 else { throw AttachmentStore.invalid }
                let box = try AES.GCM.SealedBox(combined:Data(contentsOf:bodyURL(ref.file)))
                let clear = try AES.GCM.open(box,using:SymmetricKey(data:ref.key))
                guard Data(SHA256.hash(data:clear)) == ref.digest,let text = String(data:clear,encoding:.utf8) else { throw AttachmentStore.invalid }
                items[i].text = text
            }
            bodies = disk.bodies
            return Archive(items:items,groups:Set(disk.groups))
        }
        let legacy = try JSONDecoder().decode(Archive.self,from:data)
        guard legacy.version == 1 else { throw CoreFailure(message:L("便签资料无效")) }
        return legacy
    }
    private func stage(_ next:Archive) throws -> DiskArchive {
        var headers = next.items
        var refs = [String:Body]()
        if !headers.isEmpty {
            try FileManager.default.createDirectory(at:bodyDirectory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        }
        for i in headers.indices {
            let id = headers[i].id.uuidString
            let data = Data(headers[i].text.utf8)
            headers[i].text = ""
            let digest = Data(SHA256.hash(data:data))
            if let ref = bodies[id],ref.digest == digest,FileManager.default.fileExists(atPath:bodyURL(ref.file).path) {
                refs[id] = ref
                continue
            }
            let key = SymmetricKey(size:.bits256)
            let ref = Body(file:UUID(),key:key.withUnsafeBytes { Data($0) },digest:digest)
            guard let bytes = try AES.GCM.seal(data,using:key).combined else { throw AttachmentStore.invalid }
            try bytes.write(to:bodyURL(ref.file),options:.atomic)
            refs[id] = ref
        }
        return DiskArchive(version:4,headers:headers,groups:next.groups.sorted(),bodies:refs)
    }
    private let vault: LocalVault
    let attachments:AttachmentStore
    private var tracked = Set<String>()
    private static let cleanupAccount = "workspace-attachment-cleanup.v1"
    private func cleanup(_ removed:Set<String>) {
        error = attachments.unlink(removed,keeping:tracked) ? "" : L("本机附件清理失败")
    }
    private var syncing = Set<String>()
    private func references(_ items:[MarkdownNote]) -> Set<String> {
        items.reduce(into:Set<String>()) { $0.formUnion(AttachmentStore.references($1.text)) }
    }
    func beginTransfer() { syncing = references(notes) }
    func endTransfer() {
        syncing.removeAll()
        if !dirty && !tracked.isSubset(of:references(notes)) {
            do { try persist() } catch { self.error = error.localizedDescription; dirty = true }
        }
    }
    private var file: URL { vault.directory.appendingPathComponent("notes.enc") }
    static let account = "workspace-notes.v3"
    var didChange: ((Int)->Void)?
    private var timer: Task<Void,Never>?
    private var loaded = false
    var positions: [UUID:[Double]] = [:]
    @Published private var archive = Archive()
    @Published private(set) var dirty = false
    @Published private(set) var error = ""
    @Published private(set) var openIDs: [UUID] = []
    @Published private(set) var generation: [UUID:UUID] = [:]
    var notes: [MarkdownNote] { archive.items }
    var groups: Set<String> { archive.groups }
    var opened: [MarkdownNote] { openIDs.compactMap(item) }
    var ready: Bool { loaded }
    init(vault: LocalVault = Vault.store) { self.vault = vault; attachments = AttachmentStore(vault:vault) }
    func item(_ id:UUID) -> MarkdownNote? { notes.first { $0.id == id } }
    func open(_ id:UUID) { if !openIDs.contains(id) { openIDs.append(id) } }
    func close(_ id:UUID) { openIDs.removeAll { $0 == id }; generation[id] = nil }

    #if WORKSPACE_BASELINE
    func installBaseline(_ note: MarkdownNote) {
        archive = Archive(items: [note], groups: [note.group])
        openIDs = [note.id]
        loaded = true
    }
    #endif

    func load() {
        guard !loaded else { return }
        do {
            let existing = try vault.read(Self.account)
            var data = existing
            if data == nil && FileManager.default.fileExists(atPath:file.path) {
                guard let key = try vault.read("notes-key.v1"), key.count == 32 else {
                    throw CoreFailure(message:L("便签资料无效"))
                }
                data = try AES.GCM.open(AES.GCM.SealedBox(combined:Data(contentsOf:file)),using:SymmetricKey(data:key))
            }
            if let data {
                let saved = try restoreArchive(data)
                try MarkdownNote.validate(saved.items)
                archive = saved
            }
            if existing == nil {
                // Commit generated IDs once, including hosts created before UUIDs were stored.
                let hosts = try vault.read("hosts.v1").map { try JSONDecoder().decode([Host].self,from:$0) } ?? []
                let profiles = try vault.read(PostgresProfile.vaultAccount).map(PostgresProfile.decode) ?? []
                archive.groups.formUnion((hosts.map(\.group) + profiles.map(\.group) + notes.map(\.group)).filter { !$0.isEmpty })
                try store(archive,updates:["hosts.v1":try JSONEncoder().encode(hosts)])
            }
            tracked = references(notes)
            let pending = try vault.read(Self.cleanupAccount).map { try JSONDecoder().decode(Set<String>.self,from:$0) } ?? []
            loaded = true
            cleanup(pending)
        } catch { self.error = L("便签读取失败，原文件已保留") }
    }

    private func persist() throws {
        guard loaded else { throw CoreFailure(message:L("便签资料无效")) }
        try store(archive,updates:[:])
    }
    private func store(_ next:Archive,updates:[String:Data],password:String? = nil,remember:Bool? = nil) throws {
        let keep = references(next.items).union(syncing)
        let removed = tracked.subtracting(keep)
        try attachments.restore(keep)
        attachments.remember(removed)
        var transaction = updates
        let disk = try stage(next)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        transaction[Self.account] = try encoder.encode(disk)
        transaction[Self.cleanupAccount] = try JSONEncoder().encode(removed.union(attachments.pending).subtracting(keep))
        try vault.commit(transaction,password:password,remember:remember,removingAttachments:removed)
        let obsolete = Set(bodies.values.map(\.file)).subtracting(disk.bodies.values.map(\.file))
        bodies = disk.bodies
        for id in obsolete { try? FileManager.default.removeItem(at:bodyURL(id)) }
        tracked = keep
        cleanup(removed)

    }
    @discardableResult func save() -> Bool {
        timer?.cancel()
        if !dirty { if loaded && !attachments.pending.isEmpty { cleanup([]) }; return loaded }
        do { try persist(); dirty = false; return true }
        catch { self.error = error.localizedDescription; return false }
    }
    func edit(_ id: UUID, text: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }), notes[i].text != text else { return }
        let refs = AttachmentStore.references(text)
        tracked.formUnion(refs)
        do { try attachments.restore(refs) } catch { self.error = error.localizedDescription }
        archive.items[i].text = text
        archive.items[i].touch()
        dirty = true
        didChange?(15)
        timer?.cancel()
        timer = Task {
            do { try await Task.sleep(for:.seconds(1)) } catch { return }
            save()
        }
    }
    private func commit(updates:[String:Data] = [:],_ mutate:(inout Archive)->Void) throws {
        guard save() else { throw CoreFailure(message:error) }
        let old = archive
        mutate(&archive)
        do {
            try MarkdownNote.validate(notes)
            try store(archive,updates:updates)
            didChange?(5)
        } catch { archive = old; throw error }
    }
    func put(_ note:MarkdownNote) throws {
        try commit { data in
            if let i = data.items.firstIndex(where: { $0.id == note.id }) { data.items[i] = note }
            else { data.items.append(note) }
        }
    }
    func remove(_ id:UUID) throws {
        var updates = [String:Data]()
        if let note = item(id) {
            var raw = try JSONSerialization.jsonObject(with:JSONEncoder().encode(note)) as! [String:Any]
            var keys = [String:String]()
            for ref in AttachmentStore.references(note.text) {
                keys[ref] = try attachments.key(ref).base64EncodedString()
            }
            if !keys.isEmpty { raw["attachmentKeys"] = keys }
            updates[LocalVault.deletionAccount] = try vault.recordDeletion("markdown",item:raw)
        }
        try commit(updates:updates) { $0.items.removeAll { $0.id == id } }
        close(id)
        positions[id] = nil
    }
    func group(_ name:String, remove:Bool = false) throws {
        try commit { if remove { $0.groups.remove(name) } else { $0.groups.insert(name) } }
    }
    // One vault commit for all project types. Open sessions keep their original connection.
    func reorganize(_ source:String,to destination:String,hosts:[Host],profiles:[PostgresProfile],updates:[String:Data] = [:]) throws {
        guard loaded,source != destination,source != "未分组" else { throw CoreFailure(message:L("分组不可用")) }
        var next = archive
        next.groups.remove(source)
        if destination != "未分组" { next.groups.insert(destination) }
        for i in next.items.indices where next.items[i].group == source {
            next.items[i].group = destination
            // A folder rename is not an edit to each note's content.
            next.items[i].revision = UUID()
        }
        try store(next,updates:updates.merging(["hosts.v1":try JSONEncoder().encode(hosts),
                                PostgresProfile.vaultAccount:try JSONEncoder().encode(profiles)]) { _,new in new })
        timer?.cancel()
        archive=next
        dirty=false
        didChange?(5)
    }
    // Apply edits made while the upload was in flight against the sent snapshot.
    // The local vault commits all collections and their cloud baseline in one rename.
    func apply(remote:[MarkdownNote],groups:Set<String>,sent:[MarkdownNote],sentGroups:Set<String>,
               updates:[String:Data],password:String,remember:Bool) throws {
        guard loaded else { throw CoreFailure(message:L("便签资料无效")) }
        try MarkdownNote.validate(remote)
        let before = notes
        let final = MarkdownNote.merge(local:before,remote:remote,baseline:Dictionary(uniqueKeysWithValues:sent.map { ($0.id,$0.revision) }))
        var next = archive
        next.items = final
        next.groups = groups.subtracting(sentGroups.subtracting(archive.groups)).union(archive.groups.subtracting(sentGroups))
        next.groups.formUnion(final.map(\.group))
        tracked.formUnion(references(remote))
        try store(next,updates:updates,password:password,remember:remember)
        timer?.cancel()
        archive = next
        dirty = false
        for old in before where item(old.id)?.revision != old.revision {
            if let updated=item(old.id) {
                if updated.text != old.text { generation[old.id] = UUID() }
            } else {
                positions[old.id] = nil
                close(old.id)
            }
        }
        if before != sent || next.groups != groups { didChange?(5) }
    }
}
