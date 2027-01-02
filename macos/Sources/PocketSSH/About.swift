import SwiftUI
import AppKit

struct ReleaseVersion: Comparable {
    let components: [Int]
    init?(_ value: String) {
        let text = value.hasPrefix("v") ? String(value.dropFirst()) : value
        let parts = text.split(separator:".",omittingEmptySubsequences:false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              parts.allSatisfy({ Int($0) != nil }) else { return nil }
        components = parts.map { Int($0)! }
    }
    static func == (lhs:Self,rhs:Self) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
    static func < (lhs:Self,rhs:Self) -> Bool {
        for index in 0..<max(lhs.components.count,rhs.components.count) {
            let a = index < lhs.components.count ? lhs.components[index] : 0
            let b = index < rhs.components.count ? rhs.components[index] : 0
            if a != b { return a < b }
        }
        return false
    }
}

@MainActor final class ReleaseCheck: ObservableObject {
    @Published private(set) var checking = false
    @Published private(set) var status = ""
    @Published private(set) var latestVersion: String?
    static let releasesURL = URL(string:"https://github.com/firzen/PocketSSH/releases/latest")!
    let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String
    let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String
    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }
    func check() async {
        guard !checking else { return }
        checking = true
        latestVersion = nil
        status = "正在检查更新…"
        defer { checking = false }
        do {
            var request = URLRequest(url:URL(string:"https://api.github.com/repos/firzen/PocketSSH/releases/latest")!)
            request.timeoutInterval = 20
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
            request.setValue("PocketSSH",forHTTPHeaderField:"User-Agent")
            let (data,response) = try await URLSession.shared.data(for:request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 404 { status = "暂未找到正式发布版本。"; return }
            guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
            let release = try JSONDecoder().decode(Release.self,from:data)
            guard !release.draft, !release.prerelease, let latest = ReleaseVersion(release.tag_name),
                  let version, let current = ReleaseVersion(version) else {
                status = "无法比较版本，请前往发布页面查看。"; return
            }
            if latest > current {
                latestVersion = release.tag_name
                status = "发现新版本"
            } else { status = "当前已是最新版本。" }
        } catch is CancellationError {
            status = ""
        } catch {
            status = "检查更新失败，请稍后重试或前往发布页面。"
        }
    }
}

struct AboutView: View {
    @StateObject private var release = ReleaseCheck()
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:22) {
                HStack(spacing:16) {
                    Image(nsImage:NSApplication.shared.applicationIconImage).resizable().frame(width:72,height:72)
                    VStack(alignment:.leading,spacing:6) {
                        Text("PocketSSH").font(.title.bold())
                        Text(L("版本 {0}（构建 {1}）",release.version ?? "—",release.build ?? "—"))
                            .font(.subheadline).foregroundStyle(Chrome.secondary).textSelection(.enabled)
                    }
                }
                Text(L("PocketSSH 是一款 SSH 客户端，提供会话管理、多标签终端、文件传输和加密同步。"))
                    .font(.body).fixedSize(horizontal:false,vertical:true)
                VStack(alignment:.leading,spacing:12) {
                    Label(L("版本更新"),systemImage:"arrow.down.circle").font(.headline)
                    HStack(spacing:8) {
                        if release.checking { DelayedProgress().controlSize(.small) }
                        Text(L(release.status)).font(.subheadline).foregroundStyle(Chrome.secondary)
                        if let version = release.latestVersion { Text(version).font(.subheadline.bold()) }
                    }.fixedSize(horizontal:false,vertical:true)
                    HStack {
                        Button(L("检查更新")) { Task { await release.check() } }.disabled(release.checking)
                        Link(L(release.latestVersion == nil ? "查看发布页面" : "下载新版本"),destination:ReleaseCheck.releasesURL)
                    }
                    #if WORKSPACE_BASELINE
                    .disabled(true)
                    #endif
                    Text(L("更新检查通过 GitHub 获取正式发布版本，下载后手动安装。"))
                        .font(.caption).foregroundStyle(Chrome.secondary)
                }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
                    .background(Chrome.panel,in:RoundedRectangle(cornerRadius:10))
            }.padding(22)
        }
        #if !WORKSPACE_BASELINE
        .task { await release.check() }
        #endif
    }
}
