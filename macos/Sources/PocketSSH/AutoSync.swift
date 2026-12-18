import Foundation
import Combine

@MainActor final class AutoSync: ObservableObject {
    static let shared = AutoSync()
    @Published private(set) var busy = false
    @Published private(set) var revision = 0
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    private var started = false
    private let successNotice: @MainActor () -> Void
    private let vault: LocalVault
    private let transport: ([String:Any]) async throws -> [String:Any]
    init(vault: LocalVault = Vault.store,successNotice: @escaping @MainActor () -> Void = { SyncSuccessNotice.show() },
         transport: @escaping ([String:Any]) async throws -> [String:Any] = { request in
             try await Task.detached(priority:.utility) { try Core.call(request) }.value
         }) { self.vault = vault; self.transport = transport; self.successNotice = successNotice }

    private func profilePayload() throws -> [[String:Any]] {
        guard let data = try vault.read(PostgresProfile.vaultAccount) else { return [] }
        return try JSONSerialization.jsonObject(with:data) as? [[String:Any]] ?? []
    }
    private func profileUpdates(_ result:[String:Any], baseline:String) throws -> [String:Data] {
        guard let profiles = result["postgres"] as? [[String:Any]] else { return [:] }
        let data = try JSONSerialization.data(withJSONObject:profiles)
        _ = try PostgresProfile.decode(data)
        return [PostgresProfile.vaultAccount:data,baseline:data]
    }
    func perform(config:S3Settings,password:String,remember:Bool,
                 test:Bool = false,rebuild:Bool = false) async throws {
        guard !busy else { throw CoreFailure(message:L("同步正在进行，请稍后重试")) }
        busy = true
        defer { busy = false }
        let hosts = try vault.read("hosts.v1").map { try JSONDecoder().decode([Host].self,from:$0) } ?? []
        var request: [String:Any] = ["op":test ? "s3_test" : (rebuild ? "sync_rebuild" : "sync"),
            "confirmed":rebuild,"config":config.json,"password":password,
            "hosts":hosts.map(\.json)]
        request["postgres"] = try profilePayload()
        let configData = try JSONEncoder().encode(config)
        if !rebuild, let previous = try vault.read("autosync.v1"),
           let previousConfig = try JSONSerialization.jsonObject(with:previous) as? NSDictionary,
           previousConfig.isEqual(to:config.json),
           let baseline = try vault.read("sync-baseline.v1") {
            request["baseline"] = try JSONSerialization.jsonObject(with:baseline)
            if let data = try vault.read("postgres-s3-baseline.v1") {
                request["postgres_baseline"] = try JSONSerialization.jsonObject(with:data)
            }
        }
        let result = try await transport(request)
        if test { try vault.save(configData,account:"s3.v1"); return }
        guard let raw = result["hosts"] as? [[String:Any]] else { throw CoreFailure(message:L("同步结果缺少主机资料")) }
        let merged = try JSONDecoder().decode([Host].self,from:JSONSerialization.data(withJSONObject:raw))
        let updates = ["hosts.v1":try JSONEncoder().encode(merged),"s3.v1":configData,
                               "autosync.v1":configData,"sync-provider.v1":Data("s3".utf8),"sync-baseline.v1":try JSONEncoder().encode(merged)]
        try vault.commit(updates.merging(try profileUpdates(result,baseline:"postgres-s3-baseline.v1")) { _,new in new },password:password,remember:remember)
        failed = false; status = L("同步完成")
        revision += 1
        successNotice()
    }
    func performOneDrive(password:String,remember:Bool,test:Bool = false,rebuild:Bool = false,automatic:Bool = false) async throws {
        guard !busy else {throw CoreFailure(message:L("同步正在进行，请稍后重试"))}
        busy=true
        defer {busy=false}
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
        let hosts=try vault.read("hosts.v1").map {try JSONDecoder().decode([Host].self,from:$0)} ?? []
        var request:[String:Any] = ["op":test ? "onedrive_test" : (rebuild ? "onedrive_rebuild" : "onedrive_sync"),
                                   "access_token":access,"target":target,"hosts":hosts.map(\.json),"password":password,"confirmed":rebuild]
        request["postgres"] = try profilePayload()
        if !rebuild && saved["target"] as? String == target {
            request["baseline"] = saved["baseline"]
            if let data = try vault.read("postgres-onedrive-baseline.v1") {
                request["postgres_baseline"] = try JSONSerialization.jsonObject(with:data)
            }
        }
        let result=try await transport(request)
        if test {return}
        guard let raw=result["hosts"] as? [[String:Any]] else {throw CoreFailure(message:L("同步结果缺少主机资料"))}
        let merged=try JSONDecoder().decode([Host].self,from:JSONSerialization.data(withJSONObject:raw))
        let updates = ["hosts.v1":try JSONEncoder().encode(merged),"sync-provider.v1":Data("onedrive".utf8),
                          "onedrive-auto.v1":try JSONSerialization.data(withJSONObject:["target":target,"baseline":raw])]
        try vault.commit(updates.merging(try profileUpdates(result,baseline:"postgres-onedrive-baseline.v1")) { _,new in new },password:password,remember:remember)
        failed = false; status=L("同步完成");revision += 1;successNotice()
    }
    func startIfNeeded() {
        guard !started else { return }
        started = true
        Task {
            do { try await automatic(reason:"启动") }
            catch { failed = true; status = L("启动同步失败：") + error.localizedDescription }
        }
    }
    func automatic(reason:String) async throws {
        while busy { try await Task.sleep(nanoseconds:50_000_000) }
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
