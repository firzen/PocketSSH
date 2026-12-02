import Foundation

@main struct LocalizationTests {
    static func main() {
        if CommandLine.arguments.contains("--expect-english") { precondition(L("设置") == "Settings") }
        if CommandLine.arguments.contains("--expect-chinese") { precondition(L("设置") == "设置") }
        for language in ["zh", "zh-CN", "zh-Hant-TW", "zh_Hans_CN"] {
            precondition(Localization.text("设置",languages:[language]) == "设置")
        }
        for languages in [["en-US"], ["fr-FR","zh-CN"], [String]()] {
            precondition(Localization.text("设置",languages:languages) == "Settings")
        }
        precondition(Localization.languages(selection:"en",system:["zh-CN"]) == ["en"])
        precondition(Localization.languages(selection:"zh",system:["en-US"]) == ["zh-Hans"])
        precondition(Localization.languages(selection:"system",system:["fr-FR"]) == ["fr-FR"])
        precondition(Localization.message("Sync successful",languages:["zh"]) == "同步成功")
        let path = "/中文/{1}/server $HOME"
        precondition(Localization.format("上传 {0}（{1}/{2}）",arguments:[path,"2","3"],languages:["en"]) == "Uploading \(path) (2/3)")
        precondition(Localization.format("上传 {0}（{1}/{2}）",arguments:[path,"2","3"],languages:["zh"]) == "上传 \(path)（2/3）")
        precondition(Localization.text("custom production host",languages:["en"]) == "custom production host")
        precondition(Localization.message("主机指纹已变化，连接已阻止",languages:["en"]) == "Host fingerprint changed. Connection blocked.")
        precondition(Localization.message("SSH 握手超时（已重试一次）",languages:["en"]) == "SSH handshake timed out (retried once)")
        precondition(Localization.message("OneDrive 请求失败（HTTP 503）",languages:["en"]) == "OneDrive request failed (HTTP 503)")
        precondition(Localization.message("S3 请求失败（HTTP 500），请检查地址、Region 和权限",languages:["en"]) == "S3 request failed (HTTP 500). Check the endpoint, region, and permissions.")
        precondition(Localization.message("无法读取文件：\(path)",languages:["en"]) == "Unable to read file: \(path)")
        precondition(Localization.message("无法读取文件：\(path)",languages:["zh"]) == "无法读取文件：\(path)")
        print("PASS: system language selection, English fallback, safe interpolation, and core diagnostics")
    }
}
