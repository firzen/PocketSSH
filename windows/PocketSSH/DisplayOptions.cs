namespace PocketSSH;

internal sealed partial class Workspace
{
    public DisplayOptions Display { get; set; } = new();
}
internal sealed record DisplayOptions
{
    public bool SystemLanguage { get; set; }
    public bool Categories { get; set; }
    public bool Details { get; set; }
    public bool Compact { get; set; }
    public int FontSize { get; set; } = 13;
    public string TerminalFont { get; set; } = "Source Code Pro";
    public const int DefaultTerminalSize = 12;
    public int TerminalSize { get; set; } = DefaultTerminalSize;
    public bool ConfirmPaste { get; set; } = true;
    public HashSet<string> Folds { get; set; } = [];
}
