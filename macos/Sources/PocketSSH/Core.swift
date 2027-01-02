import Foundation
@_silgen_name("pocketssh_call") private func rustCall(_ input: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("pocketssh_free") private func rustFree(_ pointer: UnsafeMutablePointer<CChar>?)
struct CoreFailure: Error, LocalizedError {
    let message: String
    var rebuildSuggested: Bool = false
    var errorDescription: String? { Localization.message(message) }
}
enum Core {
    static func call(_ request: [String: Any]) throws -> [String: Any] {
        #if WORKSPACE_BASELINE
        throw CoreFailure(message: "SwiftUI Workspace baseline has no core connection.")
        #else
        let bytes = try JSONSerialization.data(withJSONObject: request)
        guard let input = String(data: bytes, encoding: .utf8), let output = input.withCString({ rustCall($0) }) else { throw CoreFailure(message: L("核心未返回结果")) }
        defer { rustFree(output) }
        let raw = Data(bytes: output, count: strlen(output))
        guard let result = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else { throw CoreFailure(message: L("核心响应无效")) }
        guard result["ok"] as? Bool == true else { throw CoreFailure(message: result["error"] as? String ?? L("核心操作失败"),rebuildSuggested: result["rebuildSuggested"] as? Bool ?? false) }
        return result["data"] as? [String: Any] ?? [:]
        #endif
    }
}
struct Credential: Codable, Equatable {
    var password = ""; var pem = ""; var passphrase = ""
    enum CodingKeys: String,CodingKey { case password,pem,passphrase }
    init(password:String = "",pem:String = "",passphrase:String = "") { self.password=password;self.pem=pem;self.passphrase=passphrase }
    init(from decoder:Decoder) throws { let c=try decoder.container(keyedBy:CodingKeys.self);password=try c.decodeIfPresent(String.self,forKey:.password) ?? "";pem=try c.decodeIfPresent(String.self,forKey:.pem) ?? "";passphrase=try c.decodeIfPresent(String.self,forKey:.passphrase) ?? "" }
}
struct Host: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String; var address: String; var user: String; var port: Int; var group = "未分组"
    var credential: Credential?
    var modified: Date?
    enum CodingKeys: String, CodingKey { case id, name, address, user, port, group, credential, modified }
    init(name:String,address:String,user:String,port:Int,group:String = "未分组",credential:Credential? = nil) {
        self.name = name; self.address = address; self.user = user; self.port = port
        self.group = group; self.credential = credential
    }
    init(from decoder:Decoder) throws {
        let c = try decoder.container(keyedBy:CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self,forKey:.id) ?? UUID()
        name = try c.decode(String.self,forKey:.name)
        address = try c.decode(String.self,forKey:.address)
        user = try c.decode(String.self,forKey:.user)
        port = try c.decode(Int.self,forKey:.port)
        group = try c.decodeIfPresent(String.self,forKey:.group) ?? "未分组"
        credential = try c.decodeIfPresent(Credential.self,forKey:.credential)
        modified = try c.decodeIfPresent(Date.self,forKey:.modified)
    }
    var json: [String: Any] { (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(self))) as? [String: Any] ?? [:] }
}
struct S3Settings: Codable {
    var endpoint = ""; var region = ""; var accessKey = ""; var secretKey = ""; var prefix = "PocketSSH"; var bucket = ""
    var json: [String: Any] { (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(self))) as? [String: Any] ?? [:] }
}
