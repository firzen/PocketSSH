import Foundation
import Security
import Darwin

/// Encrypted local storage. Keychain access is limited to explicit one-time migration.
final class LocalVault {
    let directory: URL
    private(set) var password: String?
    private var entries: [String:Data]?
    private var diskImage: Data?
    private struct Contents: Codable {
        var version = 1
        var entries: [String:Data]
    }
    private var file: URL { directory.appendingPathComponent("workspace.enc") }
    private var unlockFile: URL { directory.appendingPathComponent("auto-unlock.secret") }
    var exists: Bool { FileManager.default.fileExists(atPath:file.path) }
    var remembersPassword: Bool { FileManager.default.fileExists(atPath:unlockFile.path) }
    init(directory: URL) { self.directory = directory }

    #if WORKSPACE_BASELINE
    fileprivate init(baselineDirectory: URL) {
        directory = baselineDirectory
        entries = [:]
    }
    #endif

    private func crypt(_ data: Data, password: String, encrypt: Bool) throws -> Data {
        let result = try Core.call(["op":encrypt ? "vault_encrypt" : "vault_decrypt",
                                   "password":password,"bytes":data.base64EncodedString()])
        guard let text = result["bytes"] as? String, let bytes = Data(base64Encoded:text) else {
            throw CoreFailure(message:L("本机加密结果无效"))
        }
        return bytes
    }
    private func validate(_ entries: [String:Data]) throws {
        if let data = entries[AuthenticatorProfile.vaultAccount] { _ = try AuthenticatorProfile.decode(data) }
        if let data = entries["hosts.v1"] { _ = try JSONDecoder().decode([Host].self,from:data) }
        if let data = entries[PostgresProfile.vaultAccount] { _ = try PostgresProfile.decode(data) }
        if let data = entries["trust.v1"] { _ = try JSONDecoder().decode([String:String].self,from:data) }
        if let data = entries["s3.v1"] { _ = try JSONDecoder().decode(S3Settings.self,from:data) }
    }
    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,
                                               attributes:[.posixPermissions:0o700])
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:directory.path)
    }
    private func writePrivate(_ data: Data, to destination: URL) throws {
        try prepareDirectory()
        let temporary = directory.appendingPathComponent(".write-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath:temporary.path,contents:nil,
                                             attributes:[.posixPermissions:0o600]) else {
            throw CoreFailure(message:L("无法创建本机加密文件"))
        }
        defer { try? FileManager.default.removeItem(at:temporary) }
        let handle = try FileHandle(forWritingTo:temporary)
        do { try handle.write(contentsOf:data); try handle.synchronize(); try handle.close() }
        catch { try? handle.close(); throw error }
        guard rename(temporary.path,destination.path) == 0 else {
            throw CoreFailure(message:L("无法保存本机加密文件，原资料保持不变"))
        }
    }
    func autoUnlock() throws {
        guard let saved = String(data:try Data(contentsOf:unlockFile),encoding:.utf8), !saved.isEmpty else {
            throw CoreFailure(message:L("自动解锁文件无效，请手动输入统一加密密码"))
        }
        try unlock(password:saved,remember:true)
    }
    func unlock(password: String, remember: Bool) throws {
        let bytes = try Data(contentsOf:file)
        let clear = try crypt(bytes,password:password,encrypt:false)
        let contents = try JSONDecoder().decode(Contents.self,from:clear)
        guard contents.version == 1 else { throw CoreFailure(message:L("不支持的本机资料版本，禁止覆盖")) }
        try validate(contents.entries)
        try prepareDirectory()
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        // Only update remembered credentials after successful authenticated decryption.
        self.password = password
        do { try setRemembered(remember) }
        catch { self.password = nil; throw error }
        entries = contents.entries; diskImage = bytes
    }
    func verifyPassword(_ candidate: String) throws {
        guard password != nil else { throw CoreFailure(message:L("请先解锁本机资料")) }
        let clear = try crypt(Data(contentsOf:file),password:candidate,encrypt:false)
        let contents = try JSONDecoder().decode(Contents.self,from:clear)
        guard contents.version == 1 else { throw CoreFailure(message:L("不支持的本机资料版本")) }
        try validate(contents.entries)
    }
    func setRemembered(_ enabled: Bool) throws {
        guard let password else { throw CoreFailure(message:L("请先解锁本机资料")) }
        if enabled { try writePrivate(Data(password.utf8),to:unlockFile) }
        else if remembersPassword { try FileManager.default.removeItem(at:unlockFile) }
    }
    func read(_ account: String) throws -> Data? {
        guard let entries else { throw CoreFailure(message:L("请先解锁本机资料")) }
        return entries[account]
    }
    // Keep the previous key so existing conflict deletion records survive upgrades.
    static let deletionAccount = "workspace-conflict-deletions.v1"
    func deletionReceipts() throws -> [String:[String]] {
        guard let data = try read(Self.deletionAccount) else { return [:] }
        return try JSONDecoder().decode([String:[String]].self,from:data)
    }
    func recordDeletion(_ kind:String,item:[String:Any]) throws -> Data {
        let result = try Core.call(["op":"workspace_deletion","kind":kind,"item":item,"receipts":try deletionReceipts()])
        guard let receipts = result["receipts"] as? [String:[String]] else { throw CoreFailure(message:L("工作区资料无效，未覆盖原资料")) }
        return try JSONEncoder().encode(receipts)
    }
    func save(_ data: Data, account: String) throws { try commit([account:data]) }
    func initialize(password: String, remember: Bool, initial: [String:Data]) throws {
        guard !exists, entries == nil else { throw CoreFailure(message:L("已有本机资料，请解锁后使用")) }
        try validate(initial)
        let bytes = try crypt(JSONEncoder().encode(Contents(entries:initial)),password:password,encrypt:true)
        try writePrivate(bytes,to:file)
        entries = initial; self.password = password; diskImage = bytes
        try setRemembered(remember)
    }
    func commit(_ updates: [String:Data], password newPassword: String? = nil, remember: Bool? = nil, removingAttachments:Set<String> = []) throws {
        #if WORKSPACE_BASELINE
        guard var next = entries, newPassword == nil, remember == nil, removingAttachments.isEmpty else {
            throw CoreFailure(message: "Unsupported operation in SwiftUI Workspace baseline.")
        }
        next.merge(updates) { _, new in new }
        try validate(next)
        entries = next
        #else
        guard var next = entries, let currentPassword = password, let diskImage else {
            throw CoreFailure(message:L("本机资料尚未解锁，禁止覆盖已有资料"))
        }
        // Prevent a second window/process from silently overwriting a newer workspace.
        guard try Data(contentsOf:file) == diskImage else {
            throw CoreFailure(message:L("本机资料已被其他实例修改，请重新启动后解锁"))
        }
        for (account,data) in updates { next[account] = data }
        if !removingAttachments.isEmpty {
            for id in removingAttachments { next.removeValue(forKey:"attachment."+id) }
            next = next.filter { key,value in
                !key.hasPrefix("attachment-index.") || !removingAttachments.contains(String(decoding:value,as:UTF8.self))
            }
        }
        try validate(next)
        let target = newPassword ?? currentPassword
        let keepPassword = remember ?? remembersPassword
        if next == entries && target == currentPassword && keepPassword == remembersPassword { return }
        let bytes = try crypt(JSONEncoder().encode(Contents(entries:next)),password:target,encrypt:true)
        if target != currentPassword || !keepPassword { try setRemembered(false) }
        try writePrivate(bytes,to:file)
        entries = next; password = target; self.diskImage = bytes
        if keepPassword { try setRemembered(true) }
        #endif
    }
}

enum Vault {
    #if WORKSPACE_BASELINE
    static let store: LocalVault = {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketSSH-baseline-" + UUID().uuidString, isDirectory: true)
        return LocalVault(baselineDirectory: directory)
    }()
    #else
    static let store = LocalVault(directory:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("PocketSSH",isDirectory:true).appendingPathComponent("vault",isDirectory:true))
    #endif
    static func read(_ account: String) throws -> Data? { try store.read(account) }
    static func save(_ data: Data, account: String) throws { try store.save(data,account:account) }

    static func legacyRecords() throws -> [String:Data] {
        #if WORKSPACE_BASELINE
        return [:]
        #else
        return try legacyRecords(read:legacyRead)
        #endif
    }
    static func legacyRecords(read: (String,String) throws -> Data?) throws -> [String:Data] {
        let service = "com.example.pocketssh.native"
        var result: [String:Data] = [:]
        if let hosts = try read("hosts.v1",service) { result["hosts.v1"] = hosts }
        else if let hosts = try read("workspace.v1","flutter_secure_storage_service") {
            result["hosts.v1"] = hosts
        }
        for account in ["trust.v1","s3.v1"] { result[account] = try read(account,service) }
        if let data = result["hosts.v1"] { _ = try JSONDecoder().decode([Host].self,from:data) }
        if let data = result["trust.v1"] { _ = try JSONDecoder().decode([String:String].self,from:data) }
        if let data = result["s3.v1"] { _ = try JSONDecoder().decode(S3Settings.self,from:data) }
        return result
    }
    private static func legacyRead(_ account: String, service: String = "com.example.pocketssh.native") throws -> Data? {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,
                                  kSecAttrAccount as String:account,kSecReturnData as String:true,
                                  kSecMatchLimit as String:kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary,&result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CoreFailure(message:L("旧钥匙串资料读取失败，未迁移或覆盖原资料")) }
        guard let data = result as? Data else { throw CoreFailure(message:L("旧钥匙串资料格式无效")) }
        return data
    }
}
