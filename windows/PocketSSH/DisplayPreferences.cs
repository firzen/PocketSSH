using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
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
    public int TerminalSize { get; set; } = 15;
    public bool ConfirmPaste { get; set; } = true;
    public HashSet<string> Folds { get; set; } = [];
}
public partial class MainWindow
{
    private event Action? PreferencesChanged;
    private double sidebarWidth = 280;
    private sealed record Layout(double Width, double Height, double Sidebar, bool Hidden, bool Maximized);
    private static string LayoutFile => Path.Combine(Vault.Folder, "layout.json");
    private void RestoreLayout()
    {
        try
        {
            if (!File.Exists(LayoutFile) || JsonSerializer.Deserialize<Layout>(File.ReadAllText(LayoutFile)) is not { } layout) return;
            Width = Math.Clamp(layout.Width, MinWidth, Math.Max(MinWidth, SystemParameters.VirtualScreenWidth));
            Height = Math.Clamp(layout.Height, MinHeight, Math.Max(MinHeight, SystemParameters.VirtualScreenHeight));
            sidebarWidth = Math.Clamp(layout.Sidebar, 220, 380);
            SidebarColumn.Width = new GridLength(sidebarWidth);
            ShowSidebar(!layout.Hidden);
            if (layout.Maximized) WindowState = WindowState.Maximized;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or ArgumentException) { /* use default bounds */ }
    }
    private void SaveLayout()
    {
        var bounds = RestoreBounds;
        if (bounds.IsEmpty) return;
        var layout = new Layout(bounds.Width, bounds.Height, Sidebar.IsVisible ? SidebarColumn.ActualWidth : sidebarWidth, Sidebar.Visibility == Visibility.Collapsed, WindowState == WindowState.Maximized);
        try { File.WriteAllText(LayoutFile, JsonSerializer.Serialize(layout)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { /* optional layout */ }
    }
    private void ShowSidebar(bool show)
    {
        if (!show && SidebarColumn.ActualWidth >= 220) sidebarWidth = SidebarColumn.ActualWidth;
        Sidebar.Visibility = SidebarDivider.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        SidebarColumn.MinWidth = show ? 220 : 0;
        SidebarColumn.Width = new GridLength(show ? sidebarWidth : 0);
    }
    private void ToggleSidebar(object sender, RoutedEventArgs args) => ShowSidebar(!Sidebar.IsVisible);
    private void ConfigureTerminal(TerminalView terminal) => terminal.Configure(workspace.Display.TerminalFont, workspace.Display.TerminalSize, workspace.Display.ConfirmPaste, workspace.Light);
    private void ZoomTerminals(int size)
    {
        var old = workspace.Display.TerminalSize; workspace.Display.TerminalSize = size;
        try { Vault.Save(workspace); } catch (Exception ex) { workspace.Display.TerminalSize = old; Error(ex); }
        foreach (var t in sessions.Keys) ConfigureTerminal(t);
    }
    private void Preferences(int section = 0)
    {
        if (syncDialogOpen || locked) return;
        if (syncing) { MessageBox.Show(this, Tr("正在同步，请稍后再试", "Sync in progress. Try again shortly.")); return; }
        using var cancel = new CancellationTokenSource();
        SettingsWindow dialog = null!;
        dialog = new SettingsWindow(this, index => index == 2 ? SyncPage(dialog, cancel) : DisplayPage(dialog, index));
        dialog.Closing += (_, args) => { if (syncing) args.Cancel = true; else cancel.Cancel(); };
        syncDialogOpen = true;
        try { dialog.SelectPage(section); dialog.ShowDialog(); }
        finally { cancel.Cancel(); syncDialogOpen = false; }
    }

    private FrameworkElement DisplayPage(SettingsWindow dialog, int page)
    {
        var root = new StackPanel();
        var form = new StackPanel();
        var before = workspace.Display;
        bool appearance = page == 0;
        void Apply(Action change, bool reset = false)
        {
            if (locked) return;
            var old = (workspace.Display, workspace.Light, workspace.English, workspace.Traditional);
            try { change(); Vault.Save(workspace); }
            catch (Exception ex)
            {
                (workspace.Display, workspace.Light, workspace.English, workspace.Traditional) = old;
                MessageBox.Show(dialog, Tr(ex.Message), "PocketSSH", MessageBoxButton.OK, MessageBoxImage.Error);
                dialog.SelectPage(page, true); return;
            }
            ApplyPreferences(); RefreshHosts();
            if (old.Display.SystemLanguage != workspace.Display.SystemLanguage || old.English != workspace.English || old.Traditional != workspace.Traditional || old.Light != workspace.Light) dialog.Relabel();
            else if (reset) dialog.SelectPage(page, true);
        }
        void Pick(string label, string[] options, int index, Action<int> change)
        {
            var row = new DockPanel { Margin = new Thickness(0, 4, 0, 4) };
            if (label is "界面字号" or "工作区视图")
            {
                var bar = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, HorizontalAlignment = HorizontalAlignment.Right };
                row.Children.Add(new Label { Content = Tr(label), VerticalAlignment = VerticalAlignment.Center });
                row.Children.Add(bar); form.Children.Add(row);
                for (int n = 0; n < options.Length; n++)
                {
                    int i = n;
                    var button = new Button { Content = options[i], Padding = new Thickness(10, 5, 10, 5), Margin = new Thickness(1) };
                    button.SetResourceReference(BackgroundProperty, i == index ? "Tint" : "Action");
                    button.SetResourceReference(ForegroundProperty, i == index ? "Accent" : "Primary");
                    button.Click += (_, _) => { change(i); dialog.SelectPage(page, true); };
                    bar.Children.Add(button);
                }
                return;
            }
            var box = new ComboBox { ItemsSource = options, SelectedIndex = Math.Max(0, index), MinWidth = 162, HorizontalAlignment = HorizontalAlignment.Right };
            var title = Tr(label);
            System.Windows.Automation.AutomationProperties.SetName(box, title);
            row.Children.Add(new Label { Content = title, Target = box, VerticalAlignment = VerticalAlignment.Center });
            row.Children.Add(box); form.Children.Add(row);
            box.SelectionChanged += (_, _) => { if (box.SelectedIndex >= 0) change(box.SelectedIndex); };
        }
        void Check(string label, bool value, Action<bool> change)
        {
            var box = new CheckBox { Content = Tr(label), IsChecked = value, Margin = new Thickness(0, 8, 0, 10) };
            box.SetResourceReference(ForegroundProperty, "Primary");
            box.Checked += (_, _) => change(true);
            box.Unchecked += (_, _) => change(false);
            form.Children.Add(box);
        }
        if (appearance)
        {
            var themes = new StackPanel();
            themes.Children.Add(new TextBlock { Text = Tr("配色", "Color scheme"), FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 10) });
            var choices = new System.Windows.Controls.Primitives.UniformGrid { Columns = 2 };
            foreach (bool light in new[] { true, false })
            {
                var choice = ThemeChoice(light, light == workspace.Light);
                choice.Click += (_, _) => { if (light != workspace.Light) Apply(() => workspace.Light = light, true); };
                choices.Children.Add(choice);
            }
            themes.Children.Add(choices); root.Children.Add(SettingsWindow.PanelFor(themes));
            Pick("语言", [Tr("跟随系统", "System"), "English", "简体中文", "繁體中文"], before.SystemLanguage ? 0 : workspace.English ? 1 : workspace.Traditional ? 3 : 2,
                i => Apply(() => { workspace.Display = workspace.Display with { SystemLanguage = i == 0 }; workspace.English = i == 1; workspace.Traditional = i == 3; }, true));
            Check("工作区显示详情", before.Details, v => Apply(() => workspace.Display = workspace.Display with { Details = v }));
            Pick("工作区视图", [Tr("分组视图", "Groups"), Tr("分类视图", "Categories")], before.Categories ? 1 : 0, i => Apply(() => workspace.Display = workspace.Display with { Categories = i == 1 }));
            Check("紧凑工具栏和数据库视图", before.Compact, v => Apply(() => workspace.Display = workspace.Display with { Compact = v }));
            int[] sizes = [12, 13, 15];
            Pick("界面字号", [Tr("小", "Small"), Tr("标准", "Standard"), Tr("大", "Large")], Array.IndexOf(sizes, before.FontSize), i => Apply(() => workspace.Display = workspace.Display with { FontSize = sizes[i] }));
        }
        else
        {
            Check("粘贴含换行的文本前确认", before.ConfirmPaste, v => Apply(() => workspace.Display = workspace.Display with { ConfirmPaste = v }));
            string[] fonts = ["Source Code Pro", "Cascadia Mono", "Consolas"];
            Pick("等宽字体", fonts, Array.IndexOf(fonts, before.TerminalFont), i => Apply(() => workspace.Display = workspace.Display with { TerminalFont = fonts[i] }, true));
            Pick("终端字号", Enumerable.Range(8, 29).Select(x => x + " pt").ToArray(), before.TerminalSize - 8,
                i => Apply(() => workspace.Display = workspace.Display with { TerminalSize = i + 8 }, true));
            var preview = new TextBlock
            {
                Text = "user@server ~ % ls -la\nDocuments  Downloads  README.md\n" + Tr("连接成功") + " · UTF-8",
                FontFamily = Typography.TerminalFamily(before.TerminalFont),
                FontSize = Typography.TerminalDip(before.TerminalSize),
                TextWrapping = TextWrapping.Wrap
            };
            var sample = new Border { Child = preview, Padding = new Thickness(14), CornerRadius = new CornerRadius(8), Margin = new Thickness(0, 10, 0, 4) };
            sample.SetResourceReference(Border.BackgroundProperty, "WorkspaceBackground");
            form.Children.Add(sample);
        }
        root.Children.Add(SettingsWindow.PanelFor(form));
        var reset = ButtonFor(root, Tr("恢复默认", "Restore defaults"), () => Apply(() => workspace.Display = appearance
            ? workspace.Display with { FontSize = 13, Compact = false, Categories = false, Details = false }
            : workspace.Display with { TerminalSize = 15, TerminalFont = "Source Code Pro" }, true));
        reset.HorizontalAlignment = HorizontalAlignment.Left;
        root.Children.Add(SettingsWindow.Caption(Tr("更改即时生效，仅保存在本机。", "Changes take effect immediately and stay on this device.")));
        return root;
    }

    private Button ThemeChoice(bool light, bool selected)
    {
        SolidColorBrush ColorOf(string hex) => new((Color)ColorConverter.ConvertFromString(hex));
        var row = new DockPanel();
        row.Children.Add(new Border { Background = ColorOf(light ? "#FFFFFF" : "#222E36"), Width = 32, CornerRadius = new CornerRadius(4), Margin = new Thickness(0, 0, 10, 0) });
        var lines = new StackPanel();
        foreach (int width in new[] { 65, 92, 45 })
            lines.Children.Add(new Border { Background = ColorOf(light ? "#4D7D2D" : "#78D9B8"), Height = 4, Width = width, Opacity = width == 65 ? 1 : .35, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 9, 0, 0), CornerRadius = new CornerRadius(2) });
        row.Children.Add(lines);
        var content = new StackPanel();
        content.Children.Add(new Border { Background = ColorOf(light ? "#F3F3F7" : "#121920"), Padding = new Thickness(10), CornerRadius = new CornerRadius(8), Width = 164, Height = 80, Child = row });
        var label = Tr(light ? "浅色" : "深色");
        content.Children.Add(new TextBlock { Text = label + (selected ? "  ✓" : ""), HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 8, 0, 0), FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal });
        var button = new Button { Content = content, Padding = new Thickness(8), BorderThickness = new Thickness(selected ? 2 : 1), Background = Brushes.Transparent };
        button.SetResourceReference(BorderBrushProperty, selected ? "Accent" : "ControlBorder");
        System.Windows.Automation.AutomationProperties.SetName(button, label);
        System.Windows.Automation.AutomationProperties.SetItemStatus(button, selected ? Tr("已选择", "Selected") : "");
        return button;
    }
    private void RefreshDisplay()
    {
        textScale = Typography.Scale();
        Typography.Apply(workspace.Display.FontSize, textScale);
        FontSize = Typography.Body;
        WorkspaceTitle.FontSize = Typography.Title;
        Search.FontSize = SearchPlaceholder.FontSize = FontSize;
        System.Windows.Documents.TextElement.SetFontSize(StatusBarArea, Typography.Caption);
        foreach (var title in noteTitles.Values) title.FontSize = FontSize;

        Resources["ProjectRowHeight"] = Typography.ProjectRow(workspace.Display.Details);
        Resources["TabStripSize"] = new GridLength(Math.Max(workspace.Display.Compact ? 42 : 54, Math.Ceiling(FontSize * 1.6 + 16)));
        Resources["StatusSize"] = workspace.Display.Compact ? 24d : 34d;
        double top = workspace.Display.Compact ? 5 : 11;
        SidebarAction.Margin = new Thickness(8, top, 0, 0);
        DuplicateAction.Margin = new Thickness(0, top, 8, 0);
        Resources["RowPadding"] = new Thickness(5, workspace.Display.Compact ? 2 : 6, 5, workspace.Display.Compact ? 2 : 6);
        Resources["ActionPadding"] = new Thickness(workspace.Display.Compact ? 5 : 10, workspace.Display.Compact ? 3 : 6, workspace.Display.Compact ? 5 : 10, workspace.Display.Compact ? 3 : 6);
        Resources["GridRowHeight"] = Math.Max(workspace.Display.Compact ? 24d : 32d, Math.Ceiling(FontSize * 1.5 + 3));
        foreach (var terminal in sessions.Keys) ConfigureTerminal(terminal);
        foreach (TabItem tab in Tabs.Items)
        {
            ConfigureTab(tab);
            if (tab.Tag is TerminalView && tab.Content is DockPanel panel)
                foreach (var control in Descendants(panel).OfType<FrameworkElement>())
                    if (control.Tag is ChromeText key)
                    {
                        if (control is Button b) b.Content = Tr(key.Text);
                        if (control is TextBlock text) text.Text = Tr(key.Text);
                    }
        }
        PreferencesChanged?.Invoke(); UpdateChrome();
    }
    private sealed record ChromeText(string Text);
    private static IEnumerable<DependencyObject> Descendants(DependencyObject node)
    {
        foreach (var child in LogicalTreeHelper.GetChildren(node).OfType<DependencyObject>())
        {
            yield return child;
            foreach (var descendant in Descendants(child)) yield return descendant;
        }
    }
}
