import AppKit

private func check(_ condition:Bool,_ message:String) throws {
    if !condition { throw NSError(domain:"PocketSSH.SettingsTests",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
}
@main struct SettingsChecks {
    static func main() throws {
        _ = NSApplication.shared
        let suite="PocketSSH.SettingsTests.\(UUID().uuidString)"
        let defaults=UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let prefs=AppPreferences(defaults:defaults)
        try check(prefs.language == "system","New installations must follow the system language")
        try check(prefs.terminalFont == "SourceCodePro-Regular","New installations must use Source Code Pro")
        defaults.set("System",forKey:"terminalFont")
        defaults.removeObject(forKey:"sourceCodeProDefaultApplied")
        try check(AppPreferences(defaults:defaults).terminalFont == "SourceCodePro-Regular","Legacy default was not migrated")
        defaults.set("System",forKey:"terminalFont")
        try check(AppPreferences(defaults:defaults).terminalFont == "System","Explicit System choice was not preserved after migration")
        prefs.language = "en"
        try check(AppPreferences(defaults:defaults).language == "en","Language choice was not persisted")
        try check(prefs.locale.language.languageCode?.identifier == "en","English locale was not applied")
        prefs.language = "zh"
        try check(prefs.locale.language.languageCode?.identifier == "zh","Chinese locale was not applied")
        prefs.language = "system"
        try check(AppPreferences(defaults:defaults).language == "system","System language choice was not persisted")
        let canvas=TerminalCanvas(frame:NSRect(x:0,y:0,width:800,height:480))
        var rows=0,cols=0
        canvas.resize={ rows=$0;cols=$1 }
        canvas.configure(prefs);canvas.layout()
        let initialRows=rows,initialCols=cols
        prefs.terminalSize=28
        canvas.configure(prefs);canvas.layout()
        try check(rows<initialRows && cols<initialCols,"Larger text did not resize the remote terminal grid")
        defaults.set("light",forKey:"terminalTheme");prefs.terminalFont="Menlo"
        canvas.configure(prefs);canvas.layout()
        let restored=AppPreferences(defaults:defaults)
        try check(restored.terminalSize==28 && restored.terminalFont=="Menlo","Terminal preferences were not persisted")
        try check(restored.terminalBackground==0x121920 && restored.terminalForeground==0xe5e5e5,"Legacy theme changed default colors")
        let darkRows=rows,darkCols=cols
        prefs.appearance="light";canvas.configure(prefs);canvas.layout()
        let light=AppPreferences(defaults:defaults)
        try check(light.appearance=="light" && light.terminalBackground==0xfafbf7 && light.terminalForeground==0x202326,"Light appearance was not persisted or terminal colors did not change")
        try check(rows==darkRows && cols==darkCols,"Changing colors changed the terminal grid")
        prefs.appearance="dark";canvas.configure(prefs);canvas.layout()
        try check(AppPreferences(defaults:defaults).appearance=="dark","Dark appearance was not persisted")
        prefs.resetTerminal();canvas.configure(prefs);canvas.layout()
        try check(prefs.terminalSize==14 && prefs.terminalFont=="SourceCodePro-Regular","Reset did not restore terminal defaults")
        print("PASS: isolated preferences, persistence, font resize updates grid, light and dark appearance, stable grid on recolor, legacy theme ignored, reset")
    }
}
