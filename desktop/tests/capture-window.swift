import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2,
      let pid = Int(CommandLine.arguments[1]),
      let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
      let window = matchingWindow(in: list, pid: pid),
      let id = window["kCGWindowNumber"] as? Int else {
    exit(1)
}
if CommandLine.arguments.dropFirst(2).first == "--note-panel",
   let bounds = window["kCGWindowBounds"] as? [String: Int],
   let x = bounds["X"], let y = bounds["Y"],
   let width = bounds["Width"], let height = bounds["Height"] {
    print("\(x),\(y),\(width),\(height)")
} else {
    print(id)
}

func matchingWindow(in list: [[String: Any]], pid: Int) -> [String: Any]? {
    let title = CommandLine.arguments.dropFirst(2).first ?? "PocketSSH Desktop Development"
    let mainTitle = "PocketSSH Desktop Development"
    let mainBounds = list.first {
        $0["kCGWindowOwnerPID"] as? Int == pid && $0["kCGWindowName"] as? String == mainTitle
    }?["kCGWindowBounds"] as? NSDictionary
    return list.first { window in
        guard window["kCGWindowOwnerPID"] as? Int == pid else { return false }
        let name = window["kCGWindowName"] as? String
        if title == "--note-panel" {
            return window["kCGWindowIsOnscreen"] as? Bool == true &&
                name != mainTitle &&
                (window["kCGWindowBounds"] as? NSDictionary).map {
                    $0 != mainBounds && ($0["Width"] as? Double ?? 0) > 100 &&
                        ($0["Height"] as? Double ?? 0) > 100
                } == true
        }
        return name == title
    }
}
