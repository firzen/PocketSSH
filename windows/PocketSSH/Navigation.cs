using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
namespace PocketSSH;

public partial class MainWindow
{
    private readonly HashSet<string> searchFolds = [];
    private readonly Dictionary<string, TextBlock> onlineMarks = [];
    private const string DragFormat = "PocketSSH.Project";
    private string? dragId;
    private static string? RowId(object? tag) => tag switch { Host h => h.id, JsonObject p => p["id"]?.ToString(), _ => null };
    private void RestoreSelection(string? id)
    {
        if (id == null) return;
        foreach (TreeViewItem group in Hosts.Items)
            foreach (TreeViewItem row in group.Items)
                if (RowId(row.Tag) == id && group.IsExpanded) { row.IsSelected = true; return; }
    }
    private void RefreshOnline()
    {
        var connected = sessions.Where(s => !s.Key.Closed && s.Key.Frame.ValueKind == JsonValueKind.Object && s.Key.Frame.GetProperty("status").GetString() == "已连接").Select(s => s.Value.id).ToHashSet();
        foreach (var (id, mark) in onlineMarks)
        {
            mark.Visibility = connected.Contains(id) ? Visibility.Visible : Visibility.Collapsed;
        }
    }
    private static string FitDetail(TextBlock label, string caption, double width)
    {
        if (width <= 0 || caption.Length == 0) return "";
        var face = new Typeface(label.FontFamily, label.FontStyle, label.FontWeight, label.FontStretch);
        var dpi = VisualTreeHelper.GetDpi(label).PixelsPerDip;
        bool Fits(string value) => new FormattedText(value, System.Globalization.CultureInfo.CurrentUICulture,
            label.FlowDirection, face, label.FontSize, Brushes.Black, null, TextOptions.GetTextFormattingMode(label), dpi).WidthIncludingTrailingWhitespace <= width;
        if (Fits(caption)) return caption;

        // Keep both ends of a host address or timestamp, without splitting grapheme clusters.
        var starts = System.Globalization.StringInfo.ParseCombiningCharacters(caption);
        int low = 0, high = starts.Length - 1;
        string best = "";
        while (low <= high)
        {
            int count = (low + high) / 2;
            string candidate = caption[..starts[(count + 1) / 2]] + "…" +
                (count < 2 ? "" : caption[starts[^(count / 2)]..]);
            if (Fits(candidate)) { best = candidate; low = count + 1; }
            else high = count - 1;
        }
        return best;
    }

    private void DecorateRow(TreeViewItem row, string id, string group, string type, string title, string detail, string? snippet = null)
    {
        row.Style = (Style)FindResource("WorkspaceRow");
        var panel = new DockPanel();
        var item = row.Tag as JsonObject;
        string icon = row.Tag is Host ? "ssh" : item?["engine"] != null || item?["database"] != null ? "database" : item?["account"] != null || item?["secret"] != null ? "auth" : "note";
        var glyph = Ui.Icon(icon, 14);
        if (icon == "note") glyph.SetResourceReference(TextBlock.ForegroundProperty, "Accent");
        panel.Children.Add(new Viewbox { Width = 16, Height = 16, Child = glyph, StretchDirection = System.Windows.Controls.StretchDirection.DownOnly });
        if (row.Tag is Host)
        {
            var mark = new TextBlock { Text = "●", FontSize = 10, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(7, 0, 0, 0) };
            mark.SetResourceReference(TextBlock.ForegroundProperty, "Accent");
            AutomationProperties.SetName(mark, Tr("已连接")); onlineMarks[id] = mark;
            DockPanel.SetDock(mark, Dock.Right); panel.Children.Add(mark);
        }
        if (icon == "auth")
        {
            var preview = new TextBlock { Text = "••••••", FontFamily = new FontFamily("Consolas"), FontSize = workspace.Display.Details ? Typography.Body : Typography.Caption, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(7, 0, 0, 0) };
            tokenPreviews.Add(preview, item!); DockPanel.SetDock(preview, Dock.Right); panel.Children.Add(preview);
        }
        var lines = new StackPanel { Margin = new Thickness(7, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center, ClipToBounds = true };
        var name = new TextBlock { Text = title, TextTrimming = TextTrimming.CharacterEllipsis };
        row.Selected += (_, _) => name.FontWeight = FontWeights.SemiBold;
        row.Unselected += (_, _) => name.FontWeight = FontWeights.Normal;
        lines.Children.Add(name);
        if (workspace.Display.Details)
        {
            var caption = snippet ?? detail;
            if (workspace.Display.Categories && group.Length > 0) caption += " · " + (group == "未分组" ? Tr(group) : group);
            var sub = new TextBlock { Text = caption, FontSize = Typography.Caption, Margin = new Thickness(0, 2, 0, 0), TextTrimming = TextTrimming.CharacterEllipsis };
            sub.SetResourceReference(TextBlock.ForegroundProperty, "Secondary"); lines.Children.Add(sub);
            AutomationProperties.SetName(sub, caption);
            lines.SizeChanged += (_, e) =>
            {
                if (snippet == null && e.WidthChanged) sub.Text = FitDetail(sub, caption, e.NewSize.Width);
            };
        }
        panel.Children.Add(lines);
        row.ToolTip = title + " · " + detail;
        row.Header = panel;
        AutomationProperties.SetName(row, type + " " + title);
        var move = new MenuItem { Header = Tr("移动到", "Move to") };
        move.SubmenuOpened += (_, _) =>
        {
            move.Items.Clear();
            foreach (var destination in GroupNames.Append("未分组").Distinct().Order())
            {
                var option = new MenuItem { Header = destination == "未分组" ? Tr(destination) : destination, IsEnabled = destination != group };
                option.Click += (_, _) => MoveTo(id, destination); move.Items.Add(option);
            }
        };
        move.Items.Add(new MenuItem()); row.ContextMenu.Items.Add(move);
        row.PreviewMouseRightButtonDown += (_, _) => row.IsSelected = true;
        if (workspace.Display.Categories) return;
        Point? start = null;
        row.PreviewMouseLeftButtonDown += (_, e) => start = e.GetPosition(Hosts);
        row.MouseMove += (_, e) =>
        {
            if (e.LeftButton != MouseButtonState.Pressed || start is not Point origin) return;
            var delta = e.GetPosition(Hosts) - origin;
            if (Math.Abs(delta.X) < SystemParameters.MinimumHorizontalDragDistance && Math.Abs(delta.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            start = null; dragId = id;
            try { DragDrop.DoDragDrop(row, new DataObject(DragFormat, id), DragDropEffects.Move); }
            finally { dragId = null; }
        };
    }
    private void MoveTo(string id, string group)
    {
        if (locked) return;
        int index = workspace.Hosts.FindIndex(h => h.id == id);
        var item = Projects.FirstOrDefault(x => RowId(x) == id);
        var host = index >= 0 ? workspace.Hosts[index] : null;
        if (host == null && item == null) return;
        var old = item?["group"]?.ToString();
        if ((host?.group ?? old) == group) return;
        var previousModified = item?["modified"];
        bool hadModified = item?.ContainsKey("modified") == true;
        if (host != null) workspace.Hosts[index] = host with { group = group, modified = AppleTime() };
        else { item!["group"] = group; item["modified"] = AppleTime(); }
        try { Vault.Save(workspace); }
        catch (Exception ex)
        {
            if (host != null) workspace.Hosts[index] = host;
            else
            {
                item!["group"] = old;
                if (hadModified) item["modified"] = previousModified;
                else item.Remove("modified");
            }
            Error(ex); return;
        }
        foldsDirty |= workspace.Display.Folds.Remove("group/" + group);
        RefreshHosts(); RestoreSelection(id);
    }
    private void EnableReorder(TabItem tab)
    {
        const string format = "PocketSSH.SSH.Tab";
        var header = (StackPanel)tab.Header;
        Point? start = null;
        header.PreviewMouseLeftButtonDown += (_, e) => start = e.GetPosition(header);
        header.MouseMove += (_, e) =>
        {
            if (e.LeftButton != MouseButtonState.Pressed || start is not Point origin || header.Children.OfType<Button>().Any(b => b.IsMouseOver)) return;
            if ((e.GetPosition(header) - origin).Length < SystemParameters.MinimumHorizontalDragDistance) return;
            start = null;
            DragDrop.DoDragDrop(header, new DataObject(format, tab), DragDropEffects.Move);
        };
        header.AllowDrop = true;
        header.DragOver += (_, e) => { e.Effects = e.Data.GetDataPresent(format) ? DragDropEffects.Move : DragDropEffects.None; e.Handled = true; };
        header.Drop += (_, e) =>
        {
            if (e.Data.GetData(format) is not TabItem dragged || dragged == tab || !Tabs.Items.Contains(dragged)) return;
            int destination = Tabs.Items.IndexOf(tab);
            Tabs.Items.Remove(dragged);
            Tabs.Items.Insert(destination, dragged); Tabs.SelectedItem = dragged; e.Handled = true;
        };
    }
    private void ConfigureTab(TabItem tab)
    {
        var heading = (StackPanel)tab.Header;
        var title = heading.Children.OfType<TextBlock>().Last();
        var close = heading.Children.OfType<Button>().Last();
        close.Content = Ui.Icon("close", 11);
        close.Width = 24; close.Height = 24; close.Margin = new Thickness(6, 0, 0, 0); close.Padding = new Thickness(0);
        title.VerticalAlignment = VerticalAlignment.Center;
        title.MaxWidth = 200; title.TextTrimming = TextTrimming.CharacterEllipsis;
        void Label()
        {
            AutomationProperties.SetName(tab, title.Text);
            AutomationProperties.SetName(close, Tr("关闭", "Close") + " " + title.Text);
            close.ToolTip = Tr("关闭当前标签") + " (Ctrl+Shift+W)";
        }
        Label();
        var menu = new ContextMenu(); tab.ContextMenu = menu;
        void Entry(string text, Action action)
        {
            var m = new MenuItem { Header = Tr(text) }; m.Click += (_, _) => action(); menu.Items.Add(m);
        }
        if (tab.Tag is TerminalView t && sessions.TryGetValue(t, out var h))
        {
            Entry("新建同主机会话", () => Connect(h));
            Entry("重新连接", () => { if (ConfirmDisconnect(t, Tr("重新连接"))) Connect(h, tab); });
        }
        Entry("重命名标签", () =>
        {
            var d = Sheet("重命名标签", out var f); var b = Field(f, "名称", new TextBox { Text = title.Text });
            ButtonFor(f, "保存", () => { if (b.Text.Trim().Length > 0) { title.Text = b.Text.Trim(); Label(); d.Close(); } }).IsDefault = true;
            d.Loaded += (_, _) => { b.Focus(); b.SelectAll(); }; d.ShowDialog();
        });
        Entry("关闭其他标签", () => CloseMany(Tabs.Items.Cast<TabItem>().Where(x => x != tab).ToArray()));
        Entry("关闭右侧标签", () => CloseMany(Tabs.Items.Cast<TabItem>().Skip(Tabs.Items.IndexOf(tab) + 1).ToArray()));
        Entry("关闭当前标签", () => CloseTab(tab));
    }
    private async void CloseMany(TabItem[] items)
    {
        if (items.Length == 0 || !ConfirmDatabaseClose(items)) return;
        if (items.Any(tab => tab.Tag is TerminalView { Closed: false }) && MessageBox.Show(this, Tr("关闭所选标签并断开 SSH 连接？", "Close these tabs and disconnect SSH sessions?"), "PocketSSH", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        try
        {
            foreach (var tab in items) if (tab.Tag is Action && !await PrepareNoteClose(tab)) return;
            foreach (var tab in items.Where(t => Tabs.Items.Contains(t)))
            {
                if (tab.Tag is Action cleanup) cleanup();
                else if (tab.Tag is TerminalView t) { t.Disconnect(); sessions.Remove(t); }
                Tabs.Items.Remove(tab);
            }
        }
        catch (Exception ex) { Error(ex); }
        finally { UpdateChrome(); }
    }
    private bool WorkspaceShortcut(KeyEventArgs e)
    {
        if (Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift))
        {
            if (e.Key == Key.B) { ShowSidebar(!Sidebar.IsVisible); return true; }
            if (e.Key == Key.T && (Tabs.SelectedItem as TabItem)?.Tag is TerminalView t) { Connect(sessions[t]); return true; }
        }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key >= Key.D1 && e.Key <= Key.D9)
        {
            var index = e.Key - Key.D1; if (index < Tabs.Items.Count) Tabs.SelectedIndex = index; return true;
        }
        return false;
    }
}
