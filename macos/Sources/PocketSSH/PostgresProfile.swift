import Foundation

struct PostgresProfile: Codable, Identifiable, Equatable {
    enum TLS: String, Codable {
        case verifyFull = "verify-full"
        case disabled = "disable"
    }

    var id = UUID()
    var name: String
    var group: String
    var host: String
    var port: UInt16 = 5432
    var user: String
    var database: String
    var password: String?
    var tls: TLS = .verifyFull
    var ca: String?
    var sshHostID: UUID?
    var modified: Date?
    var engine: String?
    var engineName: String { engine == "mysql" ? "MySQL" : "PostgreSQL" }

    static let vaultAccount = "postgres-profiles.v1"

    static func decode(_ data: Data) throws -> [Self] {
        let profiles = try JSONDecoder().decode([Self].self, from: data)
        guard Set(profiles.map(\.id)).count == profiles.count,
              profiles.allSatisfy({ profile in
                  profile.port > 0 && [profile.name, profile.host, profile.user, profile.database]
                      .allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
              }) else {
            throw CoreFailure(message: L("数据库连接资料无效"))
        }
        return profiles
    }
}
