import SwiftUI
import AppKit

final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()
    @Published var section = "外观"
    private let defaults: UserDefaults
    @Published var language: String { didSet { defaults.set(language,forKey:"language") } }
    @Published var interfaceSize: Double { didSet { defaults.set(interfaceSize,forKey:"interfaceSize") } }
    @Published var terminalSize: Double { didSet { defaults.set(terminalSize,forKey:"terminalSize") } }
    @Published var terminalFont: String { didSet { defaults.set(terminalFont,forKey:"terminalFont") } }
    init(defaults:UserDefaults = .standard) {
        self.defaults = defaults
        language = defaults.string(forKey:"language") ?? "system"
        interfaceSize = defaults.object(forKey:"interfaceSize") as? Double ?? 0
        terminalSize = defaults.object(forKey:"terminalSize") as? Double ?? 14
        terminalFont = defaults.string(forKey:"terminalFont") ?? "System"
    }
    var locale: Locale {
        Locale(identifier: language == "zh" ? "zh-Hans" : language == "en" ? "en" : Locale.preferredLanguages.first ?? "en")
    }
    let scheme: ColorScheme = .dark
    let terminalBackground = 0x12151c
    let terminalForeground = 0xe5e5e5
    func apply() { NSApp.appearance = NSAppearance(named:.darkAqua) }
    func resetTerminal() { terminalSize = 14; terminalFont = "System" }
}
