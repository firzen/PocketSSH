import Foundation

/// Translate presentation text only. Protocol values and saved host data stay unchanged.
enum Localization {
    static func languages(selection: String, system: [String]) -> [String] {
        switch selection {
        case "en": return ["en"]
        case "zh": return ["zh-Hans"]
        default: return system
        }
    }
    private static let englishSources = englishCatalog.sorted { $0.key < $1.key }.reduce(into:[String:String]()) { result,pair in
        if result[pair.value] == nil { result[pair.value] = pair.key }
    }
    static var preferredLanguages: [String] {
        languages(selection:UserDefaults.standard.string(forKey:"language") ?? "system",system:Locale.preferredLanguages)
    }
    static func usesChinese(_ languages: [String]) -> Bool {
        languages.first?.replacingOccurrences(of:"_",with:"-").split(separator:"-").first?.lowercased() == "zh"
    }
    static func text(_ source: String, languages: [String] = Localization.preferredLanguages) -> String {
        let canonical = englishSources[source] ?? source
        return usesChinese(languages) ? canonical : englishCatalog[canonical] ?? source
    }
    static func format(_ source: String, arguments: [String], languages: [String] = Localization.preferredLanguages) -> String {
        let template = text(source,languages:languages)
        // Replace in one pass so user-supplied placeholders are never interpreted again.
        guard let regex = try? NSRegularExpression(pattern:"\\{([0-9]+)\\}") else { return template }
        var result = template
        for match in regex.matches(in:template,range:NSRange(template.startIndex...,in:template)).reversed() {
            guard let indexRange = Range(match.range(at:1),in:template),let index = Int(template[indexRange]),arguments.indices.contains(index),let range = Range(match.range,in:result) else { continue }
            result.replaceSubrange(range,with:arguments[index])
        }
        return result
    }
    static func message(_ source: String, languages: [String] = Localization.preferredLanguages) -> String {
        if source.hasPrefix("ZMODEM：") {
            return (usesChinese(languages) ? "ZMODEM：" : "ZMODEM: ") + message(String(source.dropFirst(7)),languages:languages)
        }
        let retry = "（已重试一次）"
        if source.hasSuffix(retry) {
            return message(String(source.dropLast(retry.count)),languages:languages) + (usesChinese(languages) ? retry : " (retried once)")
        }
        // These are formatted core diagnostics. Preserve the variable detail verbatim.
        for (prefix,suffix,key,token) in [
            ("OneDrive 请求失败（HTTP ","）","OneDrive 请求失败（HTTP {code}）","{code}"),
            ("S3 请求失败（HTTP ","），请检查地址、Region 和权限","S3 请求失败（HTTP {}），请检查地址、Region 和权限","{}"),
            ("SFTP 初始化失败：","","SFTP 初始化失败：{e}","{e}"),
            ("无法读取文件：","","无法读取文件：{e}","{e}")
        ] where source.hasPrefix(prefix) && source.hasSuffix(suffix) && source.count >= prefix.count + suffix.count {
            let detail = String(source.dropFirst(prefix.count).dropLast(suffix.count))
            return text(key,languages:languages).replacingOccurrences(of:token,with:detail)
        }
        return text(source,languages:languages)
    }
}
func L(_ source: String, _ arguments: Any...) -> String {
    Localization.format(source,arguments:arguments.map { String(describing:$0) })
}
