import Foundation
import Security
/// All persistent host data and credentials remain in Keychain, not UserDefaults.
enum Vault {
    static func read(_ account: String, service: String = "com.example.pocketssh.native") throws -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CoreFailure(message: "无法读取系统钥匙串") }
        return result as? Data
    }
    static func remove(_ account:String) throws {
        let query:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.example.pocketssh.native",kSecAttrAccount as String:account]
        let status=SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {throw CoreFailure(message:"删除已记住的密码失败")}
    }
    static func save(_ data: Data, account: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.example.pocketssh.native", kSecAttrAccount as String: account]
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecItemNotFound {
            var item = query; item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CoreFailure(message: "保存系统钥匙串失败") }; return
        }
        guard update == errSecSuccess else { throw CoreFailure(message: "保存系统钥匙串失败") }
    }
}
