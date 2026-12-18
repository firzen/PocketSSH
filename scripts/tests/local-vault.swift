import Foundation

final class LocalVaultTests {
    private var directory: URL!
    func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    func tearDownWithError() throws { try? FileManager.default.removeItem(at:directory) }
    private func secret() -> String { UUID().uuidString + UUID().uuidString }
    private var file: URL { directory.appendingPathComponent("workspace.enc") }
    private var autoFile: URL { directory.appendingPathComponent("auto-unlock.secret") }
    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath:url.path)
        return (attributes[.posixPermissions] as! NSNumber).intValue
    }
    func testRestartAutoUnlockAndDisablingRemember() throws {
        let password = secret(), value = Data(secret().utf8)
        let vault = LocalVault(directory:directory)
        try vault.initialize(password:password,remember:true,initial:["test":value])
        try check(try permissions(directory) == 0o700)
        try check(try permissions(file) == 0o600)
        try check(try permissions(autoFile) == 0o600)
        try check(try Data(contentsOf:file).range(of:value) == nil)
        let restart = LocalVault(directory:directory)
        try restart.autoUnlock()
        try check(try restart.read("test") == value)
        try restart.setRemembered(false)
        try checkFalse(restart.remembersPassword)
        let manual = LocalVault(directory:directory)
        try expectFailure(try manual.autoUnlock())
        try expectFailure(try manual.read("test"))
        try manual.unlock(password:password,remember:false)
        try check(try manual.read("test") == value)
        try checkFalse(manual.remembersPassword)
    }
    func testWrongPasswordAndTamperingDoNotOverwrite() throws {
        let password = secret()
        let vault = LocalVault(directory:directory)
        try vault.initialize(password:password,remember:false,initial:["test":Data(secret().utf8)])
        let original = try Data(contentsOf:file)
        try vault.verifyPassword(password)
        try expectFailure(try vault.verifyPassword(secret()))
        try check(!vault.remembersPassword)
        try check(try Data(contentsOf:file) == original)

        let restart = LocalVault(directory:directory)
        try expectFailure(try restart.unlock(password:secret(),remember:true))
        try check(restart.password == nil)
        try checkFalse(restart.remembersPassword)
        try expectFailure(try restart.save(Data(),account:"test"))
        try check(try Data(contentsOf:file) == original)
        var corrupt = original; corrupt[corrupt.count / 2] ^= 1
        try corrupt.write(to:file)
        try expectFailure(try restart.unlock(password:password,remember:false))
        try expectFailure(try restart.initialize(password:password,remember:false,initial:[:]))
        try check(try Data(contentsOf:file) == corrupt)
    }
    func testPasswordChangeRetainsDataAndUpdatesAutoUnlock() throws {
        let old = secret(), next = secret(), value = Data(secret().utf8)
        let vault = LocalVault(directory:directory)
        try vault.initialize(password:old,remember:true,initial:["test":value])
        try vault.commit(["other":value],password:next,remember:true)
        let restart = LocalVault(directory:directory)
        try expectFailure(try restart.unlock(password:old,remember:false))
        try restart.autoUnlock()
        try check(restart.password == next)
        try check(try restart.read("test") == value)
        try check(try restart.read("other") == value)
        try restart.commit([:],password:secret(),remember:false)
        try checkFalse(restart.remembersPassword)
    }
    func testStaleInstanceAndShortPasswordFailClosed() throws {
        let password = secret(), value = Data(secret().utf8)
        let first = LocalVault(directory:directory)
        try expectFailure(try first.initialize(password:"short",remember:true,initial:[:]))
        try checkFalse(first.exists)
        try first.initialize(password:password,remember:false,initial:["test":value])
        let second = LocalVault(directory:directory)
        try second.unlock(password:password,remember:false)
        try first.save(value,account:"other")
        let current = try Data(contentsOf:file)
        try expectFailure(try second.save(Data(),account:"test"))
        try check(try Data(contentsOf:file) == current)
    }
    func testMigrationFallbackPreservesCredentialsAndConfiguration() throws {
        let password = secret()
        let host = Host(name:"migration",address:"192.0.2.1",user:"tester",port:22,
                        credential:Credential(password:secret(),pem:secret(),passphrase:secret()))
        let hosts = try JSONEncoder().encode([host])
        var config = S3Settings(); config.secretKey = secret()
        let configData = try JSONEncoder().encode(config)
        let records = try Vault.legacyRecords { account,service in
            if account == "hosts.v1" { return nil }
            if account == "workspace.v1" && service == "flutter_secure_storage_service" { return hosts }
            if account == "s3.v1" { return configData }
            return nil
        }
        let vault = LocalVault(directory:directory)
        try vault.initialize(password:password,remember:false,initial:records)
        let profilePassword = secret()
        let profile = PostgresProfile(name:"test",group:"test",host:"192.0.2.1",
                                      user:"tester",database:"postgres",password:profilePassword)
        let profiles = try JSONEncoder().encode([profile])
        try vault.commit([PostgresProfile.vaultAccount:profiles])
        try check(try Data(contentsOf:file).range(of:Data(profilePassword.utf8)) == nil)
        let duplicates = try JSONEncoder().encode([profile,profile])
        try expectFailure(try vault.commit([PostgresProfile.vaultAccount:duplicates]))
        let restart = LocalVault(directory:directory)
        try restart.unlock(password:password,remember:false)
        try check(try restart.read(PostgresProfile.vaultAccount) == profiles)
        try check(try restart.read("hosts.v1") == hosts)
        try check(try restart.read("s3.v1") == configData)
    }
    func testInvalidMigrationOrDeniedAccessLeavesNoNewWorkspace() throws {
        try expectFailure(try Vault.legacyRecords { _,_ in
            throw CoreFailure(message:"migration denied")
        })
        let vault = LocalVault(directory:directory)
        try expectFailure(try vault.initialize(password:secret(),remember:true,
                                                 initial:["hosts.v1":Data(secret().utf8)]))
        try checkFalse(vault.exists)
        try checkFalse(vault.remembersPassword)
    }

}

private func check(_ expression: @autoclosure () throws -> Bool, line: Int = #line) throws {
    guard try expression() else { throw CoreFailure(message:"Storage check failed at line \(line)") }
}
private func checkFalse(_ expression: @autoclosure () throws -> Bool, line: Int = #line) throws {
    try check(!expression(),line:line)
}
private func expectFailure<T>(_ expression: @autoclosure () throws -> T, line: Int = #line) throws {
    do { _ = try expression() } catch { return }
    throw CoreFailure(message:"Expected rejection at line \(line)")
}
@main struct LocalVaultTestRunner {
    static func main() throws {
        let tests = LocalVaultTests()
        let cases: [(String,() throws -> Void)] = [
            ("restart and manual unlock",tests.testRestartAutoUnlockAndDisablingRemember),
            ("wrong password and tampering",tests.testWrongPasswordAndTamperingDoNotOverwrite),
            ("password change",tests.testPasswordChangeRetainsDataAndUpdatesAutoUnlock),
            ("stale instance and short password",tests.testStaleInstanceAndShortPasswordFailClosed),
            ("legacy migration",tests.testMigrationFallbackPreservesCredentialsAndConfiguration),
            ("invalid or denied migration",tests.testInvalidMigrationOrDeniedAccessLeavesNoNewWorkspace)
        ]
        for (name,test) in cases {
            try tests.setUpWithError()
            do { try test(); try tests.tearDownWithError() }
            catch { try? tests.tearDownWithError(); throw error }
            print("PASS: " + name)
        }
        print("6 local storage checks passed")
    }
}
