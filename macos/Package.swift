// swift-tools-version: 6.0
import PackageDescription
import Foundation
let coreArchive = ProcessInfo.processInfo.environment["POCKETSSH_CORE_ARCHIVE"] ?? URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("target/release/libpocketssh_core.a").path
let package = Package(name: "PocketSSH", platforms: [.macOS(.v14)], targets: [
    .executableTarget(name: "PocketSSH", resources: [.copy("Resources/Fonts"), .copy("Resources/Editor"), .copy("Resources/mysql.png"), .copy("Resources/postgres.png")], linkerSettings: [
        .unsafeFlags([coreArchive]),
        .linkedFramework("Security"), .linkedFramework("SystemConfiguration"), .linkedLibrary("resolv")
    ])
], swiftLanguageModes: [.v5])
