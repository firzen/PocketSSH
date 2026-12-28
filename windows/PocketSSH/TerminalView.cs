using System.Globalization;
using System.Text.Json;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
namespace PocketSSH;
internal sealed class TerminalView : FrameworkElement
{
    public ulong Session { get; }
    public bool Closed { get; private set; }
    public void Disconnect() { if (Closed) return; Core.Call(new { op = "close", id = Session }); Closed = true; LastError = null; StatusChanged?.Invoke(); InvalidateVisual(); }
    public ulong Revision { get; private set; }
    public JsonElement Frame { get; private set; }
    private double cellWidth = 9, cellHeight = 19;
    private int rows = 24, cols = 80;
    public TerminalView(ulong session)
    {
        Session = session; Focusable = true; ClipToBounds = true;
        TextInput += (_, e) => { Send(e.Text); e.Handled = true; };
        PreviewKeyDown += KeyInput;
        MouseDown += (_, _) => Focus();
        MouseWheel += (_, e) => { Run(new { op = "scroll", id = Session, lines = e.Delta > 0 ? 3 : -3 }, "滚动"); e.Handled = true; };
        SizeChanged += (_, _) => Resize();
        InputMethod.SetIsInputMethodEnabled(this, true);
    }
    public void Update(JsonElement frame) { Frame = frame; Revision = frame.GetProperty("revision").GetUInt64(); InvalidateVisual(); }
    public event Action? StatusChanged;
    public string? LastError { get; private set; }
    private string? failedOperation;
    private void Run(object request, string operation)
    {
        if (Closed) return;
        try
        {
            Core.Call(request);
            if (failedOperation != operation) return;
            LastError = null;
            failedOperation = null;
        }
        catch (Exception ex)
        {
            LastError = operation + "失败 · " + ex.Message;
            failedOperation = operation;
        }
        StatusChanged?.Invoke();
    }
    private void Send(string text, bool key = false, bool paste = false) => Run(new { op = "input", id = Session, text, key, paste }, "输入");
    private void Resize()
    {
        int r = Math.Clamp((int)(ActualHeight / cellHeight), 2, 120), c = Math.Clamp((int)(ActualWidth / cellWidth), 10, 300);
        if (r == rows && c == cols) return; rows = r; cols = c; Run(new { op = "resize", id = Session, rows, cols }, "调整终端尺寸");
    }
    private void KeyInput(object sender, KeyEventArgs e)
    {
        var modifiers = Keyboard.Modifiers;
        if (modifiers.HasFlag(ModifierKeys.Control) && modifiers.HasFlag(ModifierKeys.Shift) && e.Key == Key.C)
        { if (Frame.ValueKind == JsonValueKind.Object) Clipboard.SetText(Frame.GetProperty("text").GetString() ?? ""); e.Handled = true; return; }
        if ((modifiers.HasFlag(ModifierKeys.Control) && modifiers.HasFlag(ModifierKeys.Shift) && e.Key == Key.V) || (modifiers.HasFlag(ModifierKeys.Shift) && e.Key == Key.Insert))
        {
            e.Handled = true;
            if (!Clipboard.ContainsText()) return;
            var clipboardText = Clipboard.GetText();
            if ((clipboardText.Contains('\n') || clipboardText.Contains('\r')) &&
                MessageBox.Show(Window.GetWindow(this), "粘贴内容包含换行，可能直接执行命令。继续粘贴？\n\n" +
                    (clipboardText.Length > 400 ? clipboardText[..400] + "…" : clipboardText), "PocketSSH",
                    MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
            Send(clipboardText, paste: true);
            return;
        }
        bool application = Frame.ValueKind == JsonValueKind.Object && Frame.GetProperty("applicationCursor").GetBoolean();
        var prefix = application ? "\x1bO" : "\x1b[";
        string? text = e.Key switch
        {
            Key.Return => "\r", Key.Back => "\x7f", Key.Tab => modifiers.HasFlag(ModifierKeys.Shift) ? "\x1b[Z" : "\t", Key.Escape => "\x1b",
            Key.Up => prefix + "A", Key.Down => prefix + "B", Key.Right => prefix + "C", Key.Left => prefix + "D",
            Key.Home => prefix + "H", Key.End => prefix + "F", Key.Delete => "\x1b[3~", Key.Insert => "\x1b[2~",
            Key.PageUp => "\x1b[5~", Key.PageDown => "\x1b[6~", Key.F1 => "\x1bOP", Key.F2 => "\x1bOQ", Key.F3 => "\x1bOR", Key.F4 => "\x1bOS", _ => null
        };
        if (modifiers == ModifierKeys.Control && e.Key >= Key.A && e.Key <= Key.Z) text = ((char)(e.Key - Key.A + 1)).ToString();
        if (text is null) return; Send(text, key: true); e.Handled = true;
    }
    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc); dc.DrawRectangle((System.Windows.Media.Brush)FindResource("TerminalBackground"), null, new Rect(RenderSize));
        var typeface = new Typeface("Cascadia Mono, Consolas, Microsoft YaHei UI");
        var measure = new FormattedText("M", CultureInfo.InvariantCulture, FlowDirection.LeftToRight, typeface, 15, (System.Windows.Media.Brush)FindResource("Primary"), VisualTreeHelper.GetDpi(this).PixelsPerDip);
        cellWidth = measure.WidthIncludingTrailingWhitespace; cellHeight = Math.Ceiling(measure.Height); Resize();
        if (Frame.ValueKind != JsonValueKind.Object) return;
        foreach (var cell in Frame.GetProperty("cells").EnumerateArray())
        {
            double x = cell[1].GetInt32() * cellWidth, y = cell[0].GetInt32() * cellHeight;
            var width = cell[7].GetBoolean() ? cellWidth * 2 : cellWidth;
            dc.DrawRectangle(Brush(cell[4].GetUInt32()), null, new Rect(x, y, width, cellHeight));
            var text = cell[2].GetString(); if (string.IsNullOrEmpty(text)) continue;
            var font = cell[5].GetBoolean() ? new Typeface(typeface.FontFamily, FontStyles.Normal, FontWeights.Bold, FontStretches.Normal) : typeface;
            var formatted = new FormattedText(text, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, font, 15, Brush(cell[3].GetUInt32()), VisualTreeHelper.GetDpi(this).PixelsPerDip);
            dc.DrawText(formatted, new Point(x, y));
            if (cell[6].GetBoolean()) dc.DrawLine(new Pen(Brush(cell[3].GetUInt32()), 1), new Point(x, y + cellHeight - 2), new Point(x + width, y + cellHeight - 2));
        }
        if (!Frame.GetProperty("hideCursor").GetBoolean())
        {
            var cursor = Frame.GetProperty("cursor");
            dc.DrawRectangle(null, new Pen((System.Windows.Media.Brush)FindResource("Primary"), 1), new Rect(cursor[1].GetInt32() * cellWidth, cursor[0].GetInt32() * cellHeight, cellWidth, cellHeight));
        }
    }
    private static SolidColorBrush Brush(uint color) => new(Color.FromRgb((byte)(color >> 16), (byte)(color >> 8), (byte)color));
}
