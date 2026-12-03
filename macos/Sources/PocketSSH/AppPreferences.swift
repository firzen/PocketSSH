import SwiftUI
import AppKit

final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()
    @Published var section = "外观"
    private let defaults: UserDefaults
    @Published var appearance: String { didSet { defaults.set(appearance,forKey:"appearance"); apply() } }
    @Published var language: String { didSet { defaults.set(language,forKey:"language") } }
    @Published var interfaceSize: Double { didSet { defaults.set(interfaceSize,forKey:"interfaceSize") } }
    @Published var terminalSize: Double { didSet { defaults.set(terminalSize,forKey:"terminalSize") } }
    @Published var terminalFont: String { didSet { defaults.set(terminalFont,forKey:"terminalFont") } }
    init(defaults:UserDefaults = .standard) {
        self.defaults = defaults
        appearance = defaults.string(forKey:"appearance") == "light" ? "light" : "dark"
        language = defaults.string(forKey:"language") ?? "system"
        interfaceSize = defaults.object(forKey:"interfaceSize") as? Double ?? 0
        terminalSize = defaults.object(forKey:"terminalSize") as? Double ?? 14
        let savedFont = defaults.string(forKey:"terminalFont")
        let migrateDefault = !defaults.bool(forKey:"sourceCodeProDefaultApplied") && savedFont == "System"
        terminalFont = migrateDefault ? "SourceCodePro-Regular" : savedFont ?? "SourceCodePro-Regular"
        defaults.set(terminalFont,forKey:"terminalFont")
        defaults.set(true,forKey:"sourceCodeProDefaultApplied")
    }
    var locale: Locale {
        Locale(identifier: language == "zh" ? "zh-Hans" : language == "en" ? "en" : Locale.preferredLanguages.first ?? "en")
    }
    var isLight: Bool { appearance == "light" }
    var scheme: ColorScheme { isLight ? .light : .dark }
    var terminalBackground: Int { isLight ? 0xfafbf7 : 0x121920 }
    var terminalForeground: Int { isLight ? 0x202326 : 0xe5e5e5 }
    func apply() { NSApp.appearance = NSAppearance(named:isLight ? .aqua : .darkAqua) }
    func resetTerminal() { terminalSize = 14; terminalFont = "SourceCodePro-Regular" }
}
