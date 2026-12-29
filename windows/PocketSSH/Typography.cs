using Microsoft.Win32;
using System.Windows;
using System.Windows.Media;

namespace PocketSSH;

internal static class Typography
{
    // Stored values 12/13/15 are preference keys shared by existing Windows workspaces.
    public static double Body { get; private set; } = 14;
    public static double Caption { get; private set; } = 12;
    public static double Title { get; private set; } = 16;
    public static double Row => Math.Max(28, Math.Ceiling(Body * 1.6 + 4));
    public static double ProjectRow(bool details) => details ? Math.Max(46, Math.Ceiling((Body + Caption) * 1.5 + 6)) : Row;
    public static FontFamily TerminalFamily(string name) => new(new Uri(AppContext.BaseDirectory),
        (name == "Source Code Pro" ? "./Fonts/#Source Code Pro" : name) + ", Consolas, Microsoft YaHei UI");
    public static double TerminalDip(int points) => Math.Clamp(points, 8, 36) * 96d / 72;
    public static System.Windows.Controls.TextBlock WithSize(this System.Windows.Controls.TextBlock text, string key)
    {
        text.SetResourceReference(System.Windows.Controls.TextBlock.FontSizeProperty, key);
        return text;
    }

    public static int Scale()
    {
        try
        {
            if (Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Accessibility", "TextScaleFactor", 100) is int scale)
                return Math.Clamp(scale, 100, 225);
        }
        catch (Exception ex) when (ex is System.Security.SecurityException or UnauthorizedAccessException or System.IO.IOException) { }
        return 100;
    }

    public static void Apply(int preference, int scale)
    {
        // WPF already handles monitor DPI. Only apply the separate accessibility multiplier here.
        double size = preference switch { 12 => 13, 15 => 16, _ => 14 };
        Body = size * scale / 100;
        Caption = Math.Max(12, size - 2) * scale / 100;
        Title = (size + 2) * scale / 100;
        var resources = Application.Current.Resources;
        resources["InterfaceSize"] = Body;
        resources["CaptionSize"] = Caption;
        resources["TitleSize"] = Title;
        resources["FolderHeight"] = Row;
        resources["UiFont"] = new FontFamily("Segoe UI Variable Text, Segoe UI Variable, " +
            SystemFonts.MessageFontFamily.Source + ", Segoe UI, Microsoft YaHei UI");
    }
}
