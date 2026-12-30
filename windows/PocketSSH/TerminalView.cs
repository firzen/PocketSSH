using System.Globalization;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using static PocketSSH.Localization;
using System.Text.Json;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
namespace PocketSSH;

internal sealed partial class TerminalView : Canvas
{
    public ulong Session { get; }
    public bool Closed { get; private set; }
    public void Disconnect() { if (Closed) return; Core.Call(new { op = "close", id = Session }); Closed = true; LastError = null; StatusChanged?.Invoke(); InvalidateVisual(); }
    public ulong Revision { get; private set; }
    public JsonElement Frame { get; private set; }
    private int fontPoints = DisplayOptions.DefaultTerminalSize;
    private double fontSize => Typography.TerminalDip(fontPoints);
    private Typeface typeface = new("Consolas");
    private Typeface bold = new("Consolas");
    private SolidColorBrush selection = new(Color.FromArgb(95, 120, 217, 184));
    private bool light, dragActive;
    private SolidColorBrush Accent => Brush(light ? 0x4d7d2du : 0x78d9b8u);
    internal void HighlightDrop(bool active)
    {
        if (dragActive == active) return;
        dragActive = active;
        InvalidateVisual();
    }
    private readonly Dictionary<uint, SolidColorBrush> colors = [];
    private double cellWidth = 9, cellHeight = 19;
    private int rows = 24, cols = 80;
    private int? selectionAnchor, selectionEnd;
    private bool selecting;
    private readonly TerminalScreen screen = new();
    internal string VisibleText => screen.Text;
    private readonly HashSet<int> dirty = [];
    private readonly List<DrawingGroup> drawings = [];
    private int CellAt(Point point) => Math.Clamp((int)(point.Y / cellHeight), 0, Math.Max(0, screen.Rows - 1)) * screen.Columns + Math.Clamp((int)(point.X / cellWidth), 0, Math.Max(0, screen.Columns - 1));
    private string SelectedText() => selectionAnchor is int start && selectionEnd is int end ? screen.Selection(start, end) : "";
    private void RefreshSelection()
    {
        if (selectionAnchor is not int a || selectionEnd is not int b || screen.Columns == 0) return;
        for (int i = Math.Min(a, b) / screen.Columns; i <= Math.Max(a, b) / screen.Columns; i++) dirty.Add(i);
        InvalidateVisual();
    }
    private void ClearSelection()
    {
        RefreshSelection();
        selectionAnchor = selectionEnd = null;
        if (selecting) ReleaseMouseCapture();
        selecting = false;
    }
    private void CopySelection()
    {
        var text = SelectedText();
        if (text.Length == 0) return;
        try { Clipboard.SetText(text); }
        catch (System.Runtime.InteropServices.COMException) { MessageBox.Show(Window.GetWindow(this), Translate("无法访问剪贴板", "Clipboard unavailable")); }
    }
    public TerminalView(ulong session)
    {
        // The terminal measures its own fractional cell grid.
        UseLayoutRounding = SnapsToDevicePixels = false;
        TextOptions.SetTextFormattingMode(this, TextFormattingMode.Ideal);
        TextOptions.SetTextRenderingMode(this, TextRenderingMode.Auto);
        Session = session; Focusable = true; ClipToBounds = true;
        InitializeInput();
        Configure("Source Code Pro", DisplayOptions.DefaultTerminalSize, true);
        PreviewKeyDown += KeyInput;
        MouseLeftButtonDown += (_, e) =>
        {
            Focus();
            ClearSelection();
            int cols = screen.Columns;
            if (cols == 0) return;
            int index = CellAt(e.GetPosition(this));
            selectionAnchor = selectionEnd = index;
            if (e.ClickCount >= 3)
            {
                selectionAnchor = index / cols * cols;
                selectionEnd = selectionAnchor + cols - 1;
            }
            else if (e.ClickCount == 2 && Frame.ValueKind == JsonValueKind.Object)
            {
                var word = new bool[cols];
                foreach (var cell in Frame.GetProperty("cells").EnumerateArray())
                {
                    if (cell[0].GetInt32() != index / cols) continue;
                    int col = cell[1].GetInt32();
                    if (col >= cols) break;
                    string value = cell[2].GetString() ?? "";
                    word[col] = value.Length > 0 && (char.IsLetterOrDigit(value[0]) || "_-./:@".Contains(value[0]));
                    if (cell[7].GetBoolean() && col + 1 < cols) word[col + 1] = word[col];
                }
                int left = index % cols, right = left;
                if (word[left])
                {
                    while (left > 0 && word[left - 1]) left--;
                    while (right + 1 < cols && word[right + 1]) right++;
                }
                selectionAnchor = index / cols * cols + left;
                selectionEnd = index / cols * cols + right;
            }
            else selecting = CaptureMouse();
            RefreshSelection(); e.Handled = true;
        };
        MouseMove += (_, e) => { if (!selecting) return; RefreshSelection(); selectionEnd = CellAt(e.GetPosition(this)); RefreshSelection(); InvalidateVisual(); };
        MouseLeftButtonUp += (_, e) => { if (!selecting) return; RefreshSelection(); selectionEnd = CellAt(e.GetPosition(this)); RefreshSelection(); if (selectionAnchor == selectionEnd) selectionAnchor = selectionEnd = null; selecting = false; ReleaseMouseCapture(); InvalidateVisual(); e.Handled = true; };
        LostMouseCapture += (_, _) => selecting = false;
        var menu = new System.Windows.Controls.ContextMenu();
        var copy = new System.Windows.Controls.MenuItem { Header = Translate("复制所选内容"), InputGestureText = "Ctrl+Shift+C" };
        copy.Click += (_, _) => CopySelection(); menu.Items.Add(copy);
        var paste = new MenuItem { Header = Translate("粘贴", "Paste"), InputGestureText = "Ctrl+Shift+V" };
        paste.Click += (_, _) => PasteText(); menu.Items.Add(paste);
        menu.Opened += (_, _) => copy.IsEnabled = SelectedText().Length > 0;
        ContextMenu = menu;
        int wheel = 0;
        MouseWheel += (_, e) =>
        {
            ClearSelection();
            wheel += e.Delta * 3;
            int lines = wheel / 120;
            wheel %= 120;
            if (lines != 0) Run(new { op = "scroll", id = Session, lines }, Translate("滚动", "Scroll"));
            e.Handled = true;
        };
        SizeChanged += (_, _) => Resize();
        InputMethod.SetIsInputMethodEnabled(this, true);
    }
    public event Action<JsonElement>? FrameChanged;
    public void Update(JsonElement frame)
    {
        if (Closed) return;
        if (screen.Columns != frame.GetProperty("cols").GetInt32()) { ClearSelection(); drawings.Clear(); }
        Frame = frame;
        if (screen.Replace(frame, dirty))
        {
            ClearSelection();
            if (accessible) reader.Text = screen.Text;
        }
        Revision = frame.GetProperty("revision").GetUInt64();
        PlaceInput();
        FrameChanged?.Invoke(frame.GetProperty("zmodem"));
        InvalidateVisual();
    }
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
            LastError = operation + " · " + Translate(ex.Message);
            failedOperation = operation;
        }
        StatusChanged?.Invoke();
    }
    private void Send(string text, bool key = false, bool paste = false) => Run(new { op = "input", id = Session, text, key, paste }, Translate("输入", "Input"));
    private void Resize()
    {
        if (ActualHeight <= 0 || ActualWidth <= 0) return;
        int r = Math.Clamp((int)(ActualHeight / cellHeight), 2, 120), c = Math.Clamp((int)(ActualWidth / cellWidth), 10, 300);
        if (r == rows && c == cols) return; ClearSelection(); rows = r; cols = c; Run(new { op = "resize", id = Session, rows, cols }, Translate("调整终端尺寸", "Resize terminal"));
    }
    private void KeyInput(object sender, KeyEventArgs e)
    {
        var modifiers = Keyboard.Modifiers;
        if (e.Key == Key.ImeProcessed || composing) return;
        if (modifiers == ModifierKeys.Control && e.Key is Key.OemPlus or Key.Add or Key.OemMinus or Key.Subtract or Key.D0 or Key.NumPad0)
        {
            int next = e.Key is Key.D0 or Key.NumPad0 ? DisplayOptions.DefaultTerminalSize : Math.Clamp(fontPoints + (e.Key is Key.OemPlus or Key.Add ? 1 : -1), 8, 36);
            Configure(fontName, next, confirmPaste, light);
            ZoomChanged?.Invoke(next);
            InvalidateVisual(); e.Handled = true; return;
        }
        if (modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.C)
        { CopySelection(); e.Handled = true; return; }
        if ((modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.V) || (modifiers == ModifierKeys.Shift && e.Key == Key.Insert))
        {
            e.Handled = true;
            PasteText(); return;
        }
        var named = TerminalKeys.Named(e.Key.ToString());
        if (named != null) { Send(named, key: true); e.Handled = true; return; }
        string? text = e.Key switch
        {
            Key.Return => "\r",
            Key.Back => "\x7f",
            Key.Tab => modifiers.HasFlag(ModifierKeys.Shift) ? "\x1b[Z" : "\t",
            Key.Escape => "\x1b",
            Key.Insert => "\x1b[2~",
            Key.F1 => "\x1bOP",
            Key.F2 => "\x1bOQ",
            Key.F3 => "\x1bOR",
            Key.F4 => "\x1bOS",
            Key.F5 => "\x1b[15~",
            Key.F6 => "\x1b[17~",
            Key.F7 => "\x1b[18~",
            Key.F8 => "\x1b[19~",
            Key.F9 => "\x1b[20~",
            Key.F10 => "\x1b[21~",
            Key.F11 => "\x1b[23~",
            Key.F12 => "\x1b[24~",
            _ => null
        };
        if (modifiers is ModifierKeys.Control or (ModifierKeys.Control | ModifierKeys.Shift))
            text = TerminalKeys.Control(e.Key.ToString(), modifiers.HasFlag(ModifierKeys.Shift)) ?? text;
        if (text is null) return; Send(text); e.Handled = true;
    }
    private string fontName = "";
    private bool confirmPaste = true;
    public event Action<int>? ZoomChanged;
    public void Configure(string font, int size, bool confirmPaste, bool light = false)
    {
        this.confirmPaste = confirmPaste;
        if (this.light != light)
        {
            this.light = light;
            colors.Clear();
            drawings.Clear();
            selection = new SolidColorBrush(light ? Color.FromArgb(80, 77, 125, 45) : Color.FromArgb(95, 120, 217, 184));
            InvalidateVisual();
        }
        input.Foreground = Accent;
        AutomationProperties.SetName(this, Translate("SSH 终端", "SSH terminal"));
        AutomationProperties.SetName(input, Translate("终端输入", "Terminal input"));
        AutomationProperties.SetName(reader, Translate("终端输出", "Terminal output"));
        if (ContextMenu is { } menu)
        {
            ((MenuItem)menu.Items[0]).Header = Translate("复制所选内容");
            ((MenuItem)menu.Items[1]).Header = Translate("粘贴", "Paste");
        }
        if (fontName == font && fontPoints == size) return;
        fontName = font; fontPoints = Math.Clamp(size, 8, 36);
        var family = Typography.TerminalFamily(font);
        typeface = new Typeface(family, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
        bold = new Typeface(family, FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
        input.FontFamily = family; input.FontSize = fontSize;
        MeasureCells();
    }
    protected override void OnDpiChanged(DpiScale oldDpi, DpiScale newDpi)
    {
        base.OnDpiChanged(oldDpi, newDpi);
        MeasureCells();
    }
    private void MeasureCells()
    {
        var measure = new FormattedText("M", CultureInfo.InvariantCulture, FlowDirection.LeftToRight, typeface, fontSize, Brush(0xe5e5e5), VisualTreeHelper.GetDpi(this).PixelsPerDip);
        double dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        cellWidth = Math.Round(measure.WidthIncludingTrailingWhitespace * dpi) / dpi;
        cellHeight = Math.Ceiling(measure.Height * dpi) / dpi;
        drawings.Clear(); Resize(); PlaceInput(); InvalidateVisual();
    }
    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc);
        dc.DrawRectangle(Brush(0x12151c), null, new Rect(RenderSize));
        if (Frame.ValueKind != JsonValueKind.Object) return;
        var dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        while (drawings.Count < screen.Rows) { dirty.Add(drawings.Count); drawings.Add(new()); }
        if (drawings.Count > screen.Rows) drawings.RemoveRange(screen.Rows, drawings.Count - screen.Rows);
        for (int row = 0; row < screen.Rows; row++)
        {
            if (dirty.Contains(row))
            {
                using var line = drawings[row].Open();
                foreach (var cell in screen[row])
                {
                    double x = cell.Column * cellWidth, y = row * cellHeight, width = cell.Width * cellWidth;
                    int index = row * screen.Columns + cell.Column;
                    var rect = new Rect(x, y, width, cellHeight);
                    if (cell.Background != 0x12151c) line.DrawRectangle(Brush(cell.Background), null, rect);
                    if (selectionAnchor is int a && selectionEnd is int b && index + cell.Width > Math.Min(a, b) && index <= Math.Max(a, b))
                        line.DrawRectangle(selection, null, rect);
                    if (cell.Text.Length > 0 && cell.Text != " ")
                        line.DrawText(new FormattedText(cell.Text, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, cell.Bold ? bold : typeface, fontSize, Brush(cell.Foreground), dpi), new Point(x, y));
                    if (cell.Underline) line.DrawLine(new Pen(Brush(cell.Foreground), 1), new Point(x, y + cellHeight - 2), new Point(x + width, y + cellHeight - 2));
                }
            }
            dc.DrawDrawing(drawings[row]);
        }
        dirty.Clear();
        if (!Frame.GetProperty("hideCursor").GetBoolean())
        {
            var cursor = Frame.GetProperty("cursor");
            dc.DrawRectangle(null, new Pen(Accent, 1.5), new Rect(cursor[1].GetInt32() * cellWidth, cursor[0].GetInt32() * cellHeight, cellWidth, cellHeight));
        }
        if (dragActive && ActualWidth > 6 && ActualHeight > 6)
        {
            dc.DrawRectangle(null, new Pen(Accent, 3), new Rect(2, 2, ActualWidth - 4, ActualHeight - 4));
            var hint = new FormattedText(Translate("松开以上传文件", "Drop to upload files"), CultureInfo.CurrentUICulture,
                FlowDirection.LeftToRight, new Typeface("Segoe UI"), 16, Accent, dpi);
            dc.DrawRectangle(Brush(0x12151c), null, new Rect(14, 14, hint.Width + 12, hint.Height + 12));
            dc.DrawText(hint, new Point(20, 20));
        }
    }
    private SolidColorBrush Brush(uint color)
    {
        color = TerminalPalette.Resolve(color, light);
        if (colors.TryGetValue(color, out var existing)) return existing;
        var brush = new SolidColorBrush(Color.FromRgb((byte)(color >> 16), (byte)(color >> 8), (byte)color));
        brush.Freeze();
        if (colors.Count > 1024) colors.Clear();
        return colors[color] = brush;
    }
}
