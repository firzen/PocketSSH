import Foundation

struct AuthenticatorProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var group = "未分组"
    var issuer = ""
    var account = ""
    var secret = ""
    var algorithm = "SHA1"
    var digits = 6
    var period = 30
    var modified: Date?
    static let vaultAccount = "authenticators.v1"
    var json: [String:Any] {
        get throws { try JSONSerialization.jsonObject(with:JSONEncoder().encode(self)) as! [String:Any] }
    }
    static func decode(_ data:Data) throws -> [Self] {
        let values = try JSONDecoder().decode([Self].self,from:data)
        guard Set(values.map(\.id)).count == values.count else { throw CoreFailure(message:L("验证器资料无效")) }
        for value in values {
            guard !value.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw CoreFailure(message:L("验证器资料无效")) }
            _ = try Core.call(["op":"authenticator_validate","item":value.json])
        }
        return values
    }
    static func imported(_ uri:String) throws -> Self {
        let result = try Core.call(["op":"authenticator_import","uri":uri])
        guard let item = result["item"] as? [String:Any] else { throw CoreFailure(message:L("验证器资料无效")) }
        var value = Self()
        value.issuer = item["issuer"] as? String ?? ""
        value.account = item["account"] as? String ?? ""
        value.secret = item["secret"] as? String ?? ""
        value.algorithm = item["algorithm"] as? String ?? "SHA1"
        value.digits = item["digits"] as? Int ?? 6
        value.period = item["period"] as? Int ?? 30
        value.name = value.issuer.isEmpty ? value.account : value.issuer
        return value
    }
}
