import Foundation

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
        var profileBaseline = false
        var calls = 0
        var fail = false
        var lastEndpoint = ""
        var hasBaseline = false
        var notices = 0
        let sync = AutoSync(vault:vault,successNotice:{ notices += 1 },transport: { request in
            calls += 1
            hasBaseline = request["baseline"] != nil
            lastEndpoint = (request["config"] as? [String:Any])?["endpoint"] as? String ?? ""
            if fail { throw CoreFailure(message:"simulated offline") }
            profileBaseline = request["postgres_baseline"] != nil
            let profiles = request["postgres"] as? [[String:Any]] ?? []
            try check(profiles.first?["id"] as? String == profile.id.uuidString,"S3 request omitted the PostgreSQL profile")
            return ["hosts":request["hosts"] ?? [],"postgres":profiles]
        })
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
        sync.startIfNeeded();sync.startIfNeeded()
        for _ in 0..<20 { await Task.yield() }
        while sync.busy { try await Task.sleep(nanoseconds:1_000_000) }
        try check(calls == before + 1,"Startup ran more than once")
        try check(hasBaseline,"Automatic sync omitted the successful baseline")
        try check(profileBaseline,"Automatic sync omitted the PostgreSQL baseline")
        var unverified = config;unverified.endpoint = "https://unverified.invalid"
        try await sync.perform(config:unverified,password:password,remember:false,test:true)
        try await sync.automatic(reason:"退出")
        try check(lastEndpoint == config.endpoint,"Automatic sync used an unverified target")
        let original = try vault.read("hosts.v1")
        let originalBaseline = try vault.read("sync-baseline.v1")
        let noticesBeforeFailure = notices
        fail = true
        do { try await sync.automatic(reason:"退出") } catch { }
        try check(try vault.read("hosts.v1") == original && !sync.busy,"Failure changed local hosts or left busy flag set")
        try check(try vault.read("sync-baseline.v1") == originalBaseline,"Failed sync changed baseline")
        try check(notices == noticesBeforeFailure,"Failed automatic sync showed success")
        let token=UUID().uuidString
        try vault.save(JSONSerialization.data(withJSONObject:["access_token":token,"refresh_token":UUID().uuidString,"expires_at":0,"target":"drive/first"]),account:"onedrive-auth.v1")
        var operations:[String]=[]
        var driveFail=false
        var driveBaseline=false
        let driveSync=AutoSync(vault:vault,successNotice:{},transport:{ request in
            let op=request["op"] as? String ?? "";operations.append(op)
            if op=="onedrive_auth_refresh" {return ["access_token":UUID().uuidString,"refresh_token":UUID().uuidString,"expires_at":Date().timeIntervalSince1970+3600]}
            if driveFail {throw CoreFailure(message:"simulated offline")}
            driveBaseline=request["baseline"] != nil
            let profiles = request["postgres"] as? [[String:Any]] ?? []
            try check(profiles.first?["id"] as? String == profile.id.uuidString,"OneDrive request omitted the PostgreSQL profile")
            if driveBaseline { try check(request["postgres_baseline"] != nil,"OneDrive omitted the PostgreSQL baseline") }
            return ["hosts":request["hosts"] ?? [],"target":"drive/first","postgres":profiles]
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
        print("PASS: PostgreSQL payload and provider-specific baselines, S3 and OneDrive opt-in, refresh, provider isolation, baseline, account switch, failure preservation, disconnect")
    }
}
