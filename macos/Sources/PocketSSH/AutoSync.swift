import Foundation
import Combine
import Network
import CryptoKit

@MainActor final class AutoSync: ObservableObject {
    static let shared = AutoSync()
    @Published private(set) var busy = false
    @Published private(set) var revision = 0
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    private var started = false
    private let successNotice: @MainActor () -> Void
    private let vault: LocalVault
    typealias Transport = ([String:Any]) async throws -> [String:Any]
    private let book: NoteBook
    private var pending: Task<Void,Never>?
    private let monitor = NWPathMonitor()
    @Published private(set) var offline = false
    @Published private(set) var waiting = false
    private var configured:Bool {
        let provider=(try? vault.read("sync-provider.v1")).flatMap { String(data:$0,encoding:.utf8) }
        if provider == "none" { return false }
        return provider == "onedrive" || (try? vault.read("autosync.v1")) != nil
    }
    var caption:String {
        if busy { return L("同步中") }
        if !configured { return L("同步") }
        if offline { return L("离线") }
        if failed { return L("同步失败") }
        if waiting { return L("等待同步") }
        return revision > 0 ? L("已同步") : L("同步")
    }
    var symbol:String {
        if !configured { return "arrow.triangle.2.circlepath" }
        if offline { return "icloud.slash" }
        if failed { return "exclamationmark.triangle" }
        if waiting { return "clock" }
        return revision > 0 ? "checkmark.circle" : "arrow.triangle.2.circlepath"
    }
    var canSyncNow: Bool { configured && vault.password != nil && !busy }

    func retry() { retry(reason: "重试") }

    func retry(reason: String) {
        pending?.cancel()
        pending=nil
        Task { do { try await automatic(reason:reason) }
               catch { failed=true; status=error.localizedDescription } }
    }
    func disconnected() {
        pending?.cancel(); pending=nil; waiting=false; failed=false; status=""
    }
    private var retryOnNetwork = false
    private let transport: ([String:Any]) async throws -> [String:Any]
    init(vault: LocalVault = Vault.store,successNotice: @escaping @MainActor () -> Void = { SyncSuccessNotice.show() },
         transport: @escaping ([String:Any]) async throws -> [String:Any] = { request in
             try await Task.detached(priority:.utility) { try Core.call(request) }.value
         }, book:NoteBook? = nil) {
        self.vault = vault
        self.transport = transport
        self.successNotice = successNotice
        self.book = book ?? (vault === Vault.store ? NoteBook.shared : NoteBook(vault:vault))
        self.book.attachments.fetch = { [weak self] id in
            guard let self else { throw AttachmentStore.invalid }
            return try await self.download(id)
        }
        self.book.didChange = { [weak self] delay in self?.schedule(after:delay) }
    }

    private func synchronize(_ input:[String:Any],target:[String],settings:[String:Data],password:String,remember:Bool) async throws {
        book.load()
        guard book.save() else { throw CoreFailure(message:book.error) }
        let hosts = try vault.read("hosts.v1").map { try JSONDecoder().decode([Host].self,from:$0) } ?? []
        let profiles = try vault.read(PostgresProfile.vaultAccount).map(PostgresProfile.decode) ?? []
        let authenticators = try vault.read(AuthenticatorProfile.vaultAccount).map(AuthenticatorProfile.decode) ?? []
        book.beginTransfer()
        defer { book.endTransfer() }
        let sent = book.notes
        let sentGroups = book.groups
        let digest = SHA256.hash(data:try JSONEncoder().encode(target))
        let suffix = Data(digest).base64EncodedString()
        let account = "workspace-baseline.v4." + suffix
        let legacy = "workspace-baseline.v3." + suffix
        var request = input
        request["hosts"] = hosts.map(\.json)
        request["postgres"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(profiles))
        request["authenticators"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(authenticators))
        let storage = book.attachments
        let blobsAccount = account+".attachments"
        let known = try vault.read(blobsAccount).map { try JSONDecoder().decode(Set<String>.self,from:$0) } ?? []
        let cleanupAccount = blobsAccount+".pending"
        var pendingRemoval = try vault.read(cleanupAccount).map { try JSONDecoder().decode(Set<String>.self,from:$0) } ?? []
        let newRefs = Set(sent.flatMap { AttachmentStore.references($0.text) }).subtracting(known)
        if !newRefs.isEmpty {
            pendingRemoval.formUnion(newRefs)
            try vault.save(JSONEncoder().encode(pendingRemoval),account:cleanupAccount)
        }
        var payload = try JSONSerialization.jsonObject(with:JSONEncoder().encode(sent)) as! [[String:Any]]
        var verified = Set<String>()
        func transfer(_ id:String,upload:Data? = nil,remove:Bool = false) async throws -> [String:Any] {
            var operation = input
            operation["op"] = input["config"] == nil ? "onedrive_attachment" : "s3_attachment"
            operation["attachment"] = id
            if remove { operation["remove"] = true; operation["password"] = password }
            if let upload { operation["ciphertext"] = upload.base64EncodedString() }
            return try await transport(operation)
        }
        func upload(_ id:String) async throws {
            try await storage.ensureCached(id)
            let result = try await transfer(id,upload:storage.encrypted(id))
            guard result["verified"] as? Bool == true else { throw AttachmentStore.invalid }
            verified.insert(id)
        }
        for (i,note) in sent.enumerated() {
            var keys = [String:String]()
            for id in AttachmentStore.references(note.text) {
                keys[id] = try storage.key(id).base64EncodedString()
                if !verified.contains(id) && (!known.contains(id) || input["confirmed"] as? Bool == true) {
                    try await upload(id)
                }
            }
            if !keys.isEmpty { payload[i]["attachmentKeys"] = keys }
        }
        request["notes"] = payload
        request["groups"] = sentGroups.sorted()
        request["password"] = password
        request["workspaceDeletions"] = try vault.deletionReceipts()
        if let baseline = try vault.read(account) ?? vault.read(legacy) {
            request["workspaceBaseline"] = try JSONSerialization.jsonObject(with:baseline)
        }
        request["verifiedAttachments"] = verified.sorted()
        var result = try await transport(request)
        if let missing = result["requiredUploads"] as? [String] {
            for id in missing {
                guard known.contains(id) else { throw AttachmentStore.invalid }
                try await upload(id)
            }
            request["verifiedAttachments"] = verified.sorted()
            result = try await transport(request)
        }
        guard let raw = result["hosts"] as? [[String:Any]],
              let postgres = result["postgres"] as? [[String:Any]],
              let notes = result["notes"] as? [[String:Any]],
              let groups = result["groups"] as? [String],
              let baseline = result["workspaceBaseline"] as? [String:Any],
              baseline["items"] is [String:String], baseline["groups"] is [String] else {
            throw CoreFailure(message:L("工作区资料无效，未覆盖原资料"))
        }
        let merged = try JSONDecoder().decode([Host].self,from:JSONSerialization.data(withJSONObject:raw))
        let mergedNotes = try JSONDecoder().decode([MarkdownNote].self,from:JSONSerialization.data(withJSONObject:notes))
        let pgData = try JSONSerialization.data(withJSONObject:postgres,options:.sortedKeys)
        _ = try PostgresProfile.decode(pgData)
        guard let auth = result["authenticators"] as? [[String:Any]] else { throw CoreFailure(message:L("验证器资料无效")) }
        let authData = try JSONSerialization.data(withJSONObject:auth,options:.sortedKeys)
        _ = try AuthenticatorProfile.decode(authData)
        var updates = settings
        updates[AuthenticatorProfile.vaultAccount] = authData
        if let confirmed = result["confirmedDeletions"] as? [String:String] {
            var receipts = try vault.deletionReceipts()
            for (id,revision) in confirmed where receipts[id]?.contains(revision) != true {
                receipts[id,default:[]].append(revision)
            }
            updates[LocalVault.deletionAccount] = try JSONEncoder().encode(receipts)
        }
        var received = Set<String>()
        for (i,note) in mergedNotes.enumerated() {
            let keys = notes[i]["attachmentKeys"] as? [String:String] ?? [:]
            let refs = AttachmentStore.references(note.text)
            guard Set(keys.keys) == refs else { throw AttachmentStore.invalid }
            for id in refs where received.insert(id).inserted {
                guard let key = Data(base64Encoded:keys[id]!),key.count == 32 else { throw AttachmentStore.invalid }
                if (try? storage.key(id)) == key { continue }
                updates["attachment."+id] = key
            }
        }
        pendingRemoval.formUnion(known)
        pendingRemoval.subtract(received)
        updates[cleanupAccount] = try JSONEncoder().encode(pendingRemoval.sorted())
        updates[blobsAccount] = try JSONEncoder().encode(received.sorted())
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        updates["hosts.v1"] = try encoder.encode(merged)
        updates[PostgresProfile.vaultAccount] = pgData
        updates[account] = try JSONSerialization.data(withJSONObject:baseline,options:.sortedKeys)
        try book.apply(remote:mergedNotes,groups:Set(groups),sent:sent,sentGroups:sentGroups,
                       updates:updates,password:password,remember:remember)
        revision += 1
        if !pendingRemoval.isEmpty {
            for id in pendingRemoval {
                let response = try await transfer(id,remove:true)
                guard response["removed"] as? Bool == true || response["retained"] as? Bool == true else {
                    throw CoreFailure(message:L("云端附件清理失败"))
                }
            }
            try vault.save(JSONEncoder().encode(Set<String>()),account:cleanupAccount)
        }
        retryOnNetwork = false
        waiting = pending != nil
        failed = false
        status = L("同步完成")
        successNotice()
    }

    func perform(config:S3Settings,password:String,remember:Bool,
                 test:Bool = false,rebuild:Bool = false) async throws {
        guard !busy else { throw CoreFailure(message:L("同步正在进行，请稍后重试")) }
        busy = true
        defer { busy = false }
        let request:[String:Any] = ["op":test ? "s3_test" : (rebuild ? "sync_rebuild" : "sync"),
            "workspaceVersion":4,"confirmed":rebuild,"config":config.json]
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let configData = try encoder.encode(config)
        if test {
            _ = try await transport(request)
            try vault.save(configData,account:"s3.v1")
            return
        }
        try await synchronize(request,target:["s3",config.endpoint,config.bucket,config.prefix],
            settings:["s3.v1":configData,"autosync.v1":configData,"sync-provider.v1":Data("s3".utf8)],
            password:password,remember:remember)
    }
    func performOneDrive(password:String,remember:Bool,test:Bool = false,rebuild:Bool = false,automatic:Bool = false) async throws {
        guard !busy else {throw CoreFailure(message:L("同步正在进行，请稍后重试"))}
        busy=true
        defer {busy=false}
        let (access,target) = try await driveAccess(automatic:automatic)
        let request:[String:Any] = ["op":test ? "onedrive_test" : (rebuild ? "onedrive_rebuild" : "onedrive_sync"),
            "workspaceVersion":4,"access_token":access,"target":target,"confirmed":rebuild]
        if test { _ = try await transport(request); return }
        try await synchronize(request,target:["onedrive",target],
            settings:["sync-provider.v1":Data("onedrive".utf8),
                      "onedrive-auto.v1":try JSONSerialization.data(withJSONObject:["target":target])],
            password:password,remember:remember)
    }

    private func driveAccess(automatic:Bool) async throws -> (String,String) {
        guard let data=try vault.read("onedrive-auth.v1"),
              var auth=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let refresh=auth["refresh_token"] as? String,
              let target=auth["target"] as? String else {throw CoreFailure(message:L("请先登录 OneDrive"))}
        var saved:[String:Any] = [:]
        if let data=try vault.read("onedrive-auto.v1") {saved=(try JSONSerialization.jsonObject(with:data) as? [String:Any]) ?? [:]}
        if automatic && saved["target"] as? String != target {throw CoreFailure(message:L("OneDrive 账号已变化，请先手动同步"))}
        if (auth["expires_at"] as? NSNumber)?.doubleValue ?? 0 < Date().timeIntervalSince1970+120 {
            let refreshed=try await transport(["op":"onedrive_auth_refresh","refresh_token":refresh])
            for (key,value) in refreshed {auth[key]=value}
            // Persist rotated refresh token before further network activity.
            try vault.save(JSONSerialization.data(withJSONObject:auth),account:"onedrive-auth.v1")
        }
        guard let access=auth["access_token"] as? String else {throw CoreFailure(message:L("请重新登录 OneDrive"))}
        return (access,target)
    }
    private func download(_ id:String) async throws -> Data {
        guard let provider = try vault.read("sync-provider.v1") else { throw AttachmentStore.invalid }
        var request:[String:Any] = ["workspaceVersion":4,"attachment":id]
        switch String(decoding:provider,as:UTF8.self) {
        case "onedrive":
            let (access,target) = try await driveAccess(automatic:true)
            request["op"]="onedrive_attachment"
            request["access_token"]=access
            request["target"]=target
        case "s3":
            guard let data=try vault.read("autosync.v1") else { throw AttachmentStore.invalid }
            request["op"]="s3_attachment"
            request["config"]=try JSONDecoder().decode(S3Settings.self,from:data).json
        default: throw AttachmentStore.invalid
        }
        let result=try await transport(request)
        guard let text=result["ciphertext"] as? String,let bytes=Data(base64Encoded:text) else { throw AttachmentStore.invalid }
        return bytes
    }

    func schedule(after seconds:Int) {
        pending?.cancel()
        waiting=true
        pending = Task { [weak self] in
            do {
                try await Task.sleep(for:.seconds(seconds))
                guard let self else { return }
                if self.offline { self.pending=nil; self.retryOnNetwork = true; return }
                try await self.automatic(reason:"修改后")
            } catch is CancellationError { return }
            catch { self?.retryOnNetwork = true }
        }
    }
    func startIfNeeded() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let recovered = self.offline && path.status == .satisfied
                self.offline = path.status != .satisfied
                if recovered && (self.retryOnNetwork || self.failed) { self.schedule(after:1) }
            }
        }
        monitor.start(queue:DispatchQueue(label:"PocketSSH.network"))
        Task {
            do { try await automatic(reason:"启动") }
            catch { failed = true; status = L("启动同步失败：") + error.localizedDescription }
        }
    }
    func automatic(reason:String) async throws {
        if reason == "退出" { pending?.cancel(); pending=nil }
        while busy { try await Task.sleep(nanoseconds:50_000_000) }
        try Task.checkCancellation()
        if reason == "修改后" { pending = nil }
        let selectedProvider=try vault.read("sync-provider.v1").flatMap {String(data:$0,encoding:.utf8)}
        if selectedProvider=="none" {return}
        if selectedProvider=="onedrive" {
            guard let password=vault.password else {return}
            status=L("{0}同步中…",L(reason))
            do {try await performOneDrive(password:password,remember:vault.remembersPassword,automatic:true);status=L("{0}同步完成",L(reason))}
            catch {failed = true; status=L("{0}同步失败：{1}",L(reason),error.localizedDescription);throw error}
            return
        }
        guard let data = try vault.read("autosync.v1"), let password = vault.password else { return }
        let config = try JSONDecoder().decode(S3Settings.self,from:data)
        status = L("{0}同步中…",L(reason))
        do {
            try await perform(config:config,password:password,remember:vault.remembersPassword)
            failed = false; status = L("{0}同步完成",L(reason))
        } catch { failed = true; status = L("{0}同步失败：{1}",L(reason),error.localizedDescription); throw error }
    }
    var canSyncOnExit: Bool { vault.password != nil }
}
