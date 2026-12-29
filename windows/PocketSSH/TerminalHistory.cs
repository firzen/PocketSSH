using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;

namespace PocketSSH;

public partial class MainWindow
{
    private void ShowTerminalHistory(TerminalView terminal)
    {
        if (locked) return;
        var id = terminal.Session;
        var panel = new DockPanel { Margin = new Thickness(16) };
        var dialog = new Window
        {
            Owner = this,
            Title = Tr("终端历史", "Terminal history"),
            Content = panel,
            Width = 736,
            Height = 500,
            MinWidth = 480,
            MinHeight = 260,
            WindowStartupLocation = WindowStartupLocation.CenterOwner
        };
        dialog.SetResourceReference(BackgroundProperty, "Panel");
        var heading = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
        var close = new Button { Content = Tr("关闭", "Close"), IsCancel = true };
        DockPanel.SetDock(close, Dock.Right); heading.Children.Add(close);
        var title = sessions.TryGetValue(terminal, out var host) ? host.name : dialog.Title;
        var subtitle = new TextBlock { Text = Tr("终端历史快照", "Terminal history snapshot"), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(10, 0, 0, 0) };
        subtitle.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
        heading.Children.Add(new TextBlock { Text = title, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 240 }.WithSize("TitleSize"));
        heading.Children.Add(subtitle);
        DockPanel.SetDock(heading, Dock.Top); panel.Children.Add(heading);
        var search = new HistorySearch();
        var body = new TextBox
        {
            FontSize = Typography.TerminalDip(workspace.Display.TerminalSize),
            Padding = new Thickness(12, 8, 12, 8),
            IsReadOnly = true,
            IsUndoEnabled = false,
            IsInactiveSelectionHighlightEnabled = true,
            FontFamily = Typography.TerminalFamily(workspace.Display.TerminalFont),
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        AutomationProperties.SetName(body, dialog.Title);
        var query = new TextBox { ToolTip = Tr("查找内容，按 Enter 查找下一处", "Enter search text and press Enter to find next") };
        AutomationProperties.SetName(query, Tr("搜索终端历史记录", "Search terminal history"));
        var count = new TextBlock { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(10, 0, 10, 0) };
        AutomationProperties.SetLiveSetting(count, AutomationLiveSetting.Polite);
        var previous = new Button { Content = Tr("上一个匹配项", "Previous match"), ToolTip = "Shift+Enter / Ctrl+Shift+G", IsEnabled = false };
        var next = new Button { Content = Tr("下一个匹配项", "Next match"), ToolTip = "Enter / Ctrl+G", IsEnabled = false };
        foreach (var b in new[] { previous, next })
        {
            AutomationProperties.SetName(b, (string)b.Content);
            b.ToolTip = b.Content + " · " + b.ToolTip;
            b.Content = new TextBlock { FontFamily = new("Segoe Fluent Icons, Segoe MDL2 Assets"), Text = b == previous ? "\uE70E" : "\uE70D" };
        }
        var bar = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
        foreach (var item in new FrameworkElement[] { next, previous, count })
        {
            DockPanel.SetDock(item, Dock.Right);
            bar.Children.Add(item);
        }
        bar.Children.Add(query);
        var notice = new DockPanel();
        var message = new TextBlock { VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetLiveSetting(message, AutomationLiveSetting.Polite);
        var retry = new Button { Content = Tr("重试", "Retry") };
        DockPanel.SetDock(retry, Dock.Right);
        notice.Children.Add(retry); notice.Children.Add(message);
        DockPanel.SetDock(bar, Dock.Top); panel.Children.Add(bar);
        DockPanel.SetDock(notice, Dock.Top); panel.Children.Add(notice);
        panel.Children.Add(body);

        void Reveal()
        {
            previous.IsEnabled = next.IsEnabled = search.Count > 0;
            count.Text = $"{search.Position} / {search.Count}";
            if (search.Offset < 0) { body.Select(body.SelectionStart, 0); return; }
            body.Select(search.Offset, query.Text.Length);
            var line = body.GetLineIndexFromCharacterIndex(search.Offset);
            if (line >= 0) body.ScrollToLine(line);
            var rect = body.GetRectFromCharacterIndex(search.Offset);
            if (!rect.IsEmpty && (rect.Left < 0 || rect.Right >= body.ViewportWidth))
                body.ScrollToHorizontalOffset(Math.Max(0, body.HorizontalOffset + rect.Left - 15));
        }
        void Find() { search.Find(body.Text, query.Text); Reveal(); }
        void Move(bool backwards) { search.Move(backwards); Reveal(); }
        async Task Load()
        {
            notice.Visibility = Visibility.Visible;
            message.Text = Tr("正在读取终端历史…", "Loading terminal history…");
            retry.Visibility = Visibility.Collapsed;
            string text;
            try
            {
                text = await Task.Run(() => string.Join(Environment.NewLine, Core.Call(new { op = "history", id })
                    .GetProperty("lines").EnumerateArray().Select(line => line.GetString())));
                notice.Visibility = Visibility.Collapsed;
            }
            catch (Exception)
            {
                text = terminal.VisibleText;
                message.Text = Tr("历史记录读取失败，当前仅显示屏幕内容", "History unavailable. Showing only the current screen.");
                retry.Visibility = Visibility.Visible;
            }
            if (!dialog.IsVisible) return;
            body.Text = text;
            if (query.Text.Length == 0) body.ScrollToEnd();
            Find();
        }
        query.TextChanged += (_, _) => Find();
        previous.Click += (_, _) => Move(true);
        next.Click += (_, _) => Move(false);
        retry.Click += async (_, _) => { query.Focus(); await Load(); };
        dialog.PreviewKeyDown += (_, e) =>
        {
            var modifiers = Keyboard.Modifiers;
            var shift = modifiers.HasFlag(ModifierKeys.Shift);
            var basic = modifiers & ~ModifierKeys.Shift;
            if (e.Key == Key.Escape) dialog.Close();
            else if (e.Key == Key.F && modifiers == ModifierKeys.Control) { query.Focus(); query.SelectAll(); }
            else if ((e.Key == Key.Enter && query.IsKeyboardFocused && basic == ModifierKeys.None)
                || (e.Key == Key.G && basic == ModifierKeys.Control) || (e.Key == Key.F3 && basic == ModifierKeys.None))
                Move(shift);
            else return;
            e.Handled = true;
        };
        dialog.Loaded += async (_, _) => { query.Focus(); await Load(); };
        dialog.ShowDialog();
    }
}
