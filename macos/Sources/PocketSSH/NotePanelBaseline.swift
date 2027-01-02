#if WORKSPACE_BASELINE
import AppKit

@MainActor
final class NotePanelBaseline: NSObject, NSOpenSavePanelDelegate {
    private let directory: URL

    private init(directory: URL) {
        self.directory = directory
    }

    static func run(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        guard let path = ProcessInfo.processInfo.environment["POCKETSSH_NOTE_FIXTURES"] else {
            return .cancel
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        let delegate = NotePanelBaseline(directory: directory)
        panel.delegate = delegate
        panel.directoryURL = directory
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = false
        panel.level = .modalPanel
        let timer = Timer(timeInterval: 0.5, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard panel.isVisible, panel.windowNumber > 0,
                      panel.directoryURL?.resolvingSymlinksInPath().path == directory.path else { return }
                try? String(panel.windowNumber).write(
                    to: directory.deletingLastPathComponent().appendingPathComponent("panel-id"),
                    atomically: true, encoding: .utf8
                )
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        _ = withExtendedLifetime(delegate) { panel.runModal() }
        return .cancel
    }

    func panel(_ sender: Any, didChangeToDirectoryURL url: URL?) {
        guard url?.resolvingSymlinksInPath().path != directory.path else { return }
        (sender as? NSSavePanel)?.directoryURL = directory
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.deletingLastPathComponent().resolvingSymlinksInPath().path == directory.path &&
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    func panel(_ sender: Any, validate url: URL) throws {
        throw CocoaError(.userCancelled)
    }
}
#endif
