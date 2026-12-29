import Foundation
import CryptoKit

private func response(_ request:[String:Any]) throws -> [String:Any] {
    try check(request["workspaceVersion"] as? Int == 4 && request["authenticators"] != nil && request["notes"] != nil && request["groups"] != nil,"Missing workspace collections")
    return ["hosts":request["hosts"]!, "postgres":request["postgres"]!, "authenticators":request["authenticators"]!, "notes":request["notes"]!, "groups":request["groups"]!,
            "workspaceBaseline":["items":[String:String](),"groups":request["groups"]!] as [String:Any]]
}

private func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw CoreFailure(message:message) }
}
@main struct AutoSyncChecks {
    @MainActor static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let vault = LocalVault(directory:directory)
        let password = UUID().uuidString
        try vault.initialize(password:password,remember:false,initial:[:])
        let profile = PostgresProfile(name:"test",group:"dev",host:"192.0.2.1",user:"reader",database:"postgres")
        try vault.save(JSONEncoder().encode([profile]),account:PostgresProfile.vaultAccount)
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        let secret = String((0..<32).map { _ in alphabet.randomElement()! })
        var authenticator = try AuthenticatorProfile.imported("otpauth://totp/Example:alice?secret=\(secret)&issuer=Example")
        authenticator.group = "dev"
        try vault.save(JSONEncoder().encode([authenticator]),account:AuthenticatorProfile.vaultAccount)
        let book = NoteBook(vault:vault)
        book.load()
        let removed = MarkdownNote(title:"ordinary",group:"dev",text:"old version")
        let deletedID = removed.id.uuidString
        try book.put(removed)
        try book.remove(removed.id)
        let reopenedVault = LocalVault(directory:directory)
        try reopenedVault.unlock(password:password,remember:false)
        let saved = try reopenedVault.deletionReceipts()
        try check(saved[deletedID]?.first?.count == 64,"Deletion did not survive reopening")
        try book.group("empty")
        try book.put(MarkdownNote(title:"Markdown",group:"dev",text:"# Test"))
        var profileBaseline = false
        var calls = 0
        var fail = false
        var lastEndpoint = ""
        var hasBaseline = false
        var notices = 0
        let sync = AutoSync(vault:vault,successNotice:{ notices += 1 },transport: { request in
            calls += 1
            hasBaseline = request["workspaceBaseline"] != nil
            lastEndpoint = (request["config"] as? [String:Any])?["endpoint"] as? String ?? ""
            if fail { throw CoreFailure(message:"simulated offline") }
            if request["op"] as? String == "s3_test" { return [:] }
            try check((request["authenticators"] as? [[String:Any]])?.first?["id"] as? String == authenticator.id.uuidString,"Sync omitted authenticator")
            let deletions = request["workspaceDeletions"] as? [String:[String]]
            try check(deletions?[deletedID] == saved[deletedID],"S3 omitted deletions observed in another target")
            try check((request["notes"] as? [[String:Any]])?.first?["text"] as? String == "# Test","Workspace omitted note")
            try check((request["groups"] as? [String])?.contains("empty") == true,"Workspace omitted empty group")
            profileBaseline = request["workspaceBaseline"] != nil
            let profiles = request["postgres"] as? [[String:Any]] ?? []
            try check(profiles.first?["id"] as? String == profile.id.uuidString,"S3 request omitted the PostgreSQL profile")
            return try response(request)
        },book:book)
        try await sync.automatic(reason:"启动")
        try check(calls == 0,"Unconfigured app attempted automatic sync")
        var config = S3Settings();config.endpoint = "https://example.invalid"
        try await sync.perform(config:config,password:password,remember:false,test:true)
        try check(try vault.read("autosync.v1") == nil,"Connection test enabled automatic sync")
        fail = true
        do { try await sync.perform(config:config,password:password,remember:false) }
        catch { }
        try check(try vault.read("autosync.v1") == nil,"Failed sync enabled automatic sync")
        fail = false
        try await sync.perform(config:config,password:password,remember:false)
        try check(try vault.read("autosync.v1") != nil,"Successful sync did not enable automatic sync")
        try check(!hasBaseline,"First sync sent an unrelated baseline")
        try check(notices == 1,"Test or failed sync showed a success notice")
        let before = calls
        let vaultFile = directory.appendingPathComponent("workspace.enc")
        let unchangedVault = try Data(contentsOf:vaultFile)
        sync.startIfNeeded();sync.startIfNeeded()
        for _ in 0..<20 { await Task.yield() }
        while sync.busy { try await Task.sleep(nanoseconds:1_000_000) }
        try check(calls == before + 1,"Startup ran more than once")
        try check(hasBaseline,"Automatic sync omitted the successful baseline")
        try check(try Data(contentsOf:vaultFile) == unchangedVault,"Unchanged sync rewrote the vault")
        try check(profileBaseline,"Automatic sync omitted the PostgreSQL baseline")
        let scheduled = calls
        sync.schedule(after:1)
        try check(sync.waiting && sync.caption == L("等待同步"),"Missing queued sync status")
        sync.schedule(after:0)
        try await Task.sleep(for:.milliseconds(1350))
        try check(!sync.waiting && sync.caption == L("已同步"),"Missing completed sync status")
        try check(calls == scheduled + 1,"Scheduled changes did not coalesce")
        var unverified = config;unverified.endpoint = "https://unverified.invalid"
        try await sync.perform(config:unverified,password:password,remember:false,test:true)
        try await sync.automatic(reason:"退出")
        try check(lastEndpoint == config.endpoint,"Automatic sync used an unverified target")
        let original = try vault.read("hosts.v1")
        let account = "workspace-baseline.v4." + Data(SHA256.hash(data:try JSONEncoder().encode(["s3",config.endpoint,config.bucket,config.prefix]))).base64EncodedString()
        let originalBaseline = try vault.read(account)
        let noticesBeforeFailure = notices
        fail = true
        do { try await sync.automatic(reason:"退出") } catch { }
        try check(try vault.read("hosts.v1") == original && !sync.busy,"Failure changed local hosts or left busy flag set")
        try check(try vault.read(account) == originalBaseline,"Failed sync changed baseline")
        try check(notices == noticesBeforeFailure,"Failed automatic sync showed success")
        try check(sync.failed && sync.caption == L("同步失败"),"Missing failed sync status")
        fail=false
        sync.retry()
        try await Task.sleep(for:.milliseconds(500))
        try check(!sync.failed && sync.caption == L("已同步"),"Sidebar retry did not recover")
        let token=UUID().uuidString
        try vault.save(JSONSerialization.data(withJSONObject:["access_token":token,"refresh_token":UUID().uuidString,"expires_at":0,"target":"drive/first"]),account:"onedrive-auth.v1")
        var operations:[String]=[]
        var driveFail=false
        var driveBaseline=false
        let driveSync=AutoSync(vault:vault,successNotice:{},transport:{ request in
            let op=request["op"] as? String ?? "";operations.append(op)
            if op=="onedrive_auth_refresh" {return ["access_token":UUID().uuidString,"refresh_token":UUID().uuidString,"expires_at":Date().timeIntervalSince1970+3600]}
            if driveFail {throw CoreFailure(message:"simulated offline")}
            if op == "onedrive_test" { return [:] }
            try check((request["authenticators"] as? [[String:Any]])?.first?["id"] as? String == authenticator.id.uuidString,"Sync omitted authenticator")
            let deletions = request["workspaceDeletions"] as? [String:[String]]
            try check(deletions?[deletedID] == saved[deletedID],"OneDrive omitted deletions observed in another target")
            driveBaseline=request["workspaceBaseline"] != nil
            let profiles = request["postgres"] as? [[String:Any]] ?? []
            try check(profiles.first?["id"] as? String == profile.id.uuidString,"OneDrive request omitted the PostgreSQL profile")
            if driveBaseline { try check(request["workspaceBaseline"] != nil,"OneDrive omitted the PostgreSQL baseline") }
            return try response(request)
        })
        try await driveSync.performOneDrive(password:password,remember:false,test:true)
        try check(try vault.read("sync-provider.v1") == Data("s3".utf8),"OneDrive test changed automatic provider")
        try check(operations==["onedrive_auth_refresh","onedrive_test"],"Expired token was not refreshed before test")
        try await driveSync.performOneDrive(password:password,remember:false)
        try check(!driveBaseline,"First OneDrive sync used unrelated S3 baseline")
        try check(try vault.read("sync-provider.v1")==Data("onedrive".utf8),"OneDrive success did not select automatic provider")
        try await driveSync.automatic(reason:"退出")
        try check(driveBaseline,"OneDrive automatic sync omitted baseline")
        let driveHosts=try vault.read("hosts.v1");let driveSaved=try vault.read("onedrive-auto.v1")
        driveFail=true
        do {try await driveSync.automatic(reason:"启动")} catch {}
        try check(try vault.read("hosts.v1")==driveHosts && vault.read("onedrive-auto.v1")==driveSaved,"Failed OneDrive sync modified local state")
        var auth=try JSONSerialization.jsonObject(with:vault.read("onedrive-auth.v1")!) as! [String:Any]
        auth["target"]="drive/second"
        try vault.save(JSONSerialization.data(withJSONObject:auth),account:"onedrive-auth.v1")
        let beforeSwitch=operations.count
        do {try await driveSync.automatic(reason:"启动");throw CoreFailure(message:"Account switch was not blocked")} catch {
            try check(operations.count==beforeSwitch,"Account switch automatically synchronized an unverified target")
        }
        try vault.save(Data("none".utf8),account:"sync-provider.v1")
        try await driveSync.automatic(reason:"退出")
        try check(operations.count==beforeSwitch,"Disconnected account attempted automatic sync")
        // The workspace contains keys and Markdown references only. Simulate a fresh device.
        let data = Data(UUID().uuidString.utf8)
        let ref = try book.attachments.add(data)
        try book.put(MarkdownNote(title:"photo",group:"dev",text:"![demo](attachment://"+ref+")"))
        var cloud:[[String:Any]]?
        var ciphertext:String?
        var uploads = 0
        var downloads = 0
        var removals = 0
        let simulated:AutoSync.Transport = { input in
            if input["op"] as? String == "s3_attachment" {
                try check(input["attachment"] as? String == ref,"Wrong attachment ID")
                if input["remove"] as? Bool == true {
                    removals += 1
                    if removals == 1 { throw CoreFailure(message:"offline") }
                    ciphertext = nil
                    return ["removed":true]
                }
                if let blob = input["ciphertext"] as? String {
                    uploads += 1
                    ciphertext = blob
                    try check(Data(base64Encoded:blob)!.count == data.count+28,"Expected raw AES-GCM binary")
                    return ["verified":true]
                }
                downloads += 1
                return ["ciphertext":ciphertext!]
            }
            var output = try response(input)
            if cloud == nil { cloud = input["notes"] as? [[String:Any]] }
            output["notes"] = cloud!
            return output
        }
        let source = AutoSync(vault:vault,successNotice:{},transport:simulated,book:book)
        for _ in 0..<2 { try await source.perform(config:config,password:password,remember:false) }
        let peer = LocalVault(directory:directory.appendingPathComponent("peer"))
        try peer.initialize(password:password,remember:false,initial:[:])
        let peerBook = NoteBook(vault:peer)
        let receive = AutoSync(vault:peer,successNotice:{},transport:simulated,book:peerBook)
        for _ in 0..<2 { try await receive.perform(config:config,password:password,remember:false) }
        try check(downloads == 0,"Downloaded image before first use")
        try await peerBook.attachments.ensureCached(ref)
        try await peerBook.attachments.ensureCached(ref)
        try check(try peerBook.attachments.read(ref) == data && uploads == 1 && downloads == 1,"Attachment sync or deduplication failed")
        let photo = book.notes.first { $0.title == "photo" }!
        book.edit(photo.id,text:"removed")
        cloud = nil
        do { try await source.perform(config:config,password:password,remember:false) } catch {}
        try check(removals == 1 && ciphertext != nil,"Expected a failed cloud deletion")
        try await source.perform(config:config,password:password,remember:false)
        try check(removals == 2 && ciphertext == nil,"Pending deletion did not retry")
        try await receive.perform(config:config,password:password,remember:false)
        try check(!FileManager.default.fileExists(atPath:peer.directory.appendingPathComponent("attachments/"+ref+".enc").path),"Peer retained deleted image")
        // A V3 local archive remains readable. Saving one edit must replace
        // just that file and leave the other encrypted body untouched.
        let local = LocalVault(directory:directory.appendingPathComponent("local-migration"))
        let oldNotes = [MarkdownNote(title:"one",group:"dev",text:"body one"),MarkdownNote(title:"two",group:"dev",text:"body two")]
        let oldArchive = try JSONSerialization.data(withJSONObject:["version":1,"groups":["dev"],"items":JSONSerialization.jsonObject(with:JSONEncoder().encode(oldNotes))])
        try local.initialize(password:password,remember:false,initial:[NoteBook.account:oldArchive])
        let localBook = NoteBook(vault:local)
        localBook.load()
        try check(localBook.notes == oldNotes,"V3 local archive lost data")
        try localBook.group("new")
        let folder = local.directory.appendingPathComponent("notes-v4")
        let initialFiles = Set(try FileManager.default.contentsOfDirectory(atPath:folder.path))
        localBook.edit(oldNotes[0].id,text:"edited")
        try check(localBook.save(),"Local edit failed")
        let finalFiles = Set(try FileManager.default.contentsOfDirectory(atPath:folder.path))
        try check(initialFiles.count == 2 && finalFiles.count == 2 && initialFiles.intersection(finalFiles).count == 1,"Local edit rewrote other notes")
        let reopened = NoteBook(vault:local)
        reopened.load()
        try check(reopened.notes == localBook.notes,"V4 local body read failed")
        print("PASS: V3 archive migration, incremental local bodies and unchanged vault")
        print("PASS: Cloud removal retry, peer image deletion")
        print("PASS: Encrypted attachment sync, peer download, upload and download deduplication")
        print("PASS: PostgreSQL payload and provider-specific baselines, S3 and OneDrive opt-in, refresh, provider isolation, baseline, account switch, failure preservation, disconnect")
    }
}
