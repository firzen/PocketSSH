using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
namespace PocketSSH;

public partial class MainWindow
{
    private bool locked;
    private TaskCompletionSource? unlockSignal;
    private static double AppleTime() => (DateTime.UtcNow - new DateTime(2001, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
    private static string NewId() => Guid.NewGuid().ToString().ToUpperInvariant();
    private Window Sheet(string title, out StackPanel form)
    {
        title = Tr(title);
        form = new StackPanel { Margin = new Thickness(24) };
        var dialog = new Window { Owner = this, Title = title, ResizeMode = ResizeMode.NoResize, ShowInTaskbar = false, Width = 500, SizeToContent = SizeToContent.Height, MaxHeight = SystemParameters.WorkArea.Height * .88, WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = (Brush)FindResource("Panel"), Foreground = Foreground, Content = new ScrollViewer { Content = form, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } };
        form.Children.Add(new TextBlock { Text = title, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 16) }.WithSize("TitleSize"));
        dialog.KeyDown += (_, e) => { if (!e.Handled && e.Key == Key.Escape) dialog.Close(); };
        return dialog;
    }
    private T Field<T>(StackPanel form, string title, T input) where T : Control
    {
        title = Tr(title);
        form.Children.Add(new Label { Content = title, Target = input, Foreground = (Brush)Application.Current.FindResource("Secondary") });
        System.Windows.Automation.AutomationProperties.SetName(input, title);
        form.Children.Add(input); return input;
    }
    private Button ButtonFor(Panel panel, string title, Action action)
    {
        var b = new Button { Content = Tr(title), Margin = new Thickness(3) };
        b.Click += (_, _) => { try { action(); } catch (Exception ex) { MessageBox.Show(Window.GetWindow(b), Tr(ex.Message), "PocketSSH"); } };
        panel.Children.Add(b); return b;
    }
    private void LockClick(object sender, RoutedEventArgs e) => LockWorkspace();
    private async void LockWorkspace()
    {
        if (locked || !ready || syncExitPending || changingPassword) return;
        locked = true;
        unlockSignal = new(TaskCreationOptions.RunContinuationsAsynchronously);
        var root = (FrameworkElement)Content;
        var windows = Application.Current.Windows.Cast<Window>().Where(w => w != this && w.IsVisible).ToArray();
        var covers = windows.Select(w => w.Content).OfType<UIElement>().Where(c => c.Visibility == Visibility.Visible).ToArray();
        foreach (var cover in covers) cover.Visibility = Visibility.Hidden;
        root.Visibility = Visibility.Hidden;
        while (!UnlockWorkspace())
        {
            if (MessageBox.Show(this, Tr("退出并断开会话？", "Quit and disconnect sessions?"), "PocketSSH", MessageBoxButton.YesNo) == MessageBoxResult.Yes)
            {
                Close(); while (syncExitPending && !stopped) await Task.Delay(50); if (stopped || !IsVisible) return;
            }
        }
        root.Visibility = Visibility.Visible;
        foreach (var cover in covers) cover.Visibility = Visibility.Visible;
        locked = false; lastInput = DateTime.UtcNow;
        unlockSignal?.TrySetResult();
        unlockSignal = null;
        if (workspace.Notes.Count > 0) WarmEditor();
    }
    private DateTime lastInput = DateTime.UtcNow;
    private void StartLockTimer()
    {
        void Input(object sender, PreProcessInputEventArgs e)
        {
            if (e.StagingItem.Input is KeyEventArgs or MouseButtonEventArgs or MouseWheelEventArgs or TextCompositionEventArgs) lastInput = DateTime.UtcNow;
        }
        InputManager.Current.PreProcessInput += Input;
        var idle = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
        idle.Tick += (_, _) => { if (!locked && !syncExitPending && !changingPassword && workspace.LockMinutes > 0 && DateTime.UtcNow - lastInput >= TimeSpan.FromMinutes(workspace.LockMinutes)) LockWorkspace(); };
        idle.Start();
        Closed += (_, _) => { idle.Stop(); InputManager.Current.PreProcessInput -= Input; };
    }
    internal string Tr(string label) => Localization.Translate(label);
    internal string Tr(string label, string fallbackEnglish) => Localization.Translate(label, fallbackEnglish);
    private void ApplyPreferences()
    {
        if (workspace.Display.SystemLanguage)
        {
            var culture = System.Globalization.CultureInfo.CurrentUICulture;
            workspace.English = culture.TwoLetterISOLanguageName != "zh";
            workspace.Traditional = culture.Name is "zh-TW" or "zh-HK" or "zh-MO" or "zh-Hant";
        }
        Localization.UseEnglish = workspace.English;
        Localization.UseTraditional = workspace.Traditional;
#pragma warning disable WPF0001
        Application.Current.ThemeMode = workspace.Light ? ThemeMode.Light : ThemeMode.Dark;
#pragma warning restore WPF0001
        var palette = new (string, string, string)[] { ("SSH", "#80B6F2", "#316EB3"), ("Purple", "#B9A0FF", "#7450B0"), ("Tint", "#2078D9B8", "#204D7D2D"), ("Action", "#14FFFFFF", "#10000000"), ("WorkspaceBackground", "#121920", "#F3F3F7"), ("Sidebar", "#1C252E", "#F8F8FB"), ("Panel", "#222E36", "#FFFFFF"), ("ControlBorder", "#34454F", "#C6D1DA"), ("Divider", "#303A44", "#CCD5DE"), ("Primary", "#E6E6E6", "#202326"), ("Secondary", "#A5B1BF", "#575D6D"), ("Accent", "#78D9B8", "#4D7D2D"), ("Warning", "#FFB38A", "#972B16") };
        foreach (var (key, dark, light) in palette) Application.Current.Resources[key] = new SolidColorBrush((Color)ColorConverter.ConvertFromString(workspace.Light ? light : dark));
        void Localize(DependencyObject node)
        {
            if (node is Button { Content: not string }) return;
            if (node == StatusBarArea || node == SyncStamp || node == SyncBanner || node == Tabs || node == Hosts || node == Status || node == SessionCount || node == NoHosts) return;
            if (node is Button b && b.Content is string title)
            {
                b.Tag ??= title;
                if (b.Tag is string source) b.Content = Tr(source);
                if (title == "＋") b.ToolTip = Tr("新建项目");
            }
            if (node is TextBlock t)
            {
                t.Tag ??= t.Text;
                if (t.Tag is string source) t.Text = Tr(source);
            }
            foreach (var child in LogicalTreeHelper.GetChildren(node).OfType<DependencyObject>()) Localize(child);
        }
        Search.ToolTip = Tr("搜索项目或分组（Ctrl+Shift+F）");
        System.Windows.Automation.AutomationProperties.SetName(Search, Tr("搜索项目"));
        System.Windows.Automation.AutomationProperties.SetName(NewButton, Tr("新建项目"));
        Localize(this); LabelWorkspace(); RefreshDisplay(); RefreshSyncBanner();
    }
    private TabItem AddToolTab(string title, FrameworkElement content, Action? onClose = null, string icon = "database")
    {
        var heading = new StackPanel { Orientation = Orientation.Horizontal };
        heading.Children.Add(Ui.Icon(icon, 15));
        heading.Children.Add(new TextBlock { Margin = new Thickness(7, 0, 0, 0), Text = title, VerticalAlignment = VerticalAlignment.Center });
        var tab = new TabItem { Content = content, Header = heading, Tag = onClose ?? (() => { }) };
        ButtonFor(heading, "×", () => CloseTab(tab)).ToolTip = Tr("关闭当前标签");
        ConfigureTab(tab); Tabs.Items.Add(tab); Tabs.SelectedItem = tab; UpdateChrome(); return tab;
    }
    private string CreationGroup { get; set; } = "未分组";
    private (string Title, Action Open)[] CreationOptions() =>
    [
        (Tr("SSH 连接", "SSH connection"), () => Edit(null)),
        ("MySQL", () => NewDatabase(true)),
        ("PostgreSQL", () => NewDatabase(false)),
        (Tr("Markdown 便签", "Markdown note"), () => EditItem(null, false)),
        (Tr("验证器"), () => EditItem(null, true)),
        (Tr("新建分组"), () => EditGroup(null))
    ];
    private void CreateIn(string group, Action open)
    {
        if (locked || syncExitPending) return;
        var previous = CreationGroup;
        CreationGroup = group;
        try { open(); } finally { CreationGroup = previous; }
    }
    private void NewProject(object sender, RoutedEventArgs e)
    {
        var dialog = Sheet("新建项目", out var panel);
        dialog.WindowStyle = WindowStyle.None;
        var selected = (Hosts.SelectedItem as TreeViewItem)?.Tag;
        string group = selected switch
        {
            Host h => h.group,
            JsonObject item => item["group"]?.ToString() ?? "未分组",
            string name when !workspace.Display.Categories => name,
            _ => "未分组"
        };
        var groups = GroupNames.Append("未分组").Append(group).Distinct().Order().ToList();
        dialog.Width = 540;
        dialog.SetResourceReference(BackgroundProperty, "WorkspaceBackground");
        panel.Children.Clear();
        panel.Margin = new Thickness(22);
        var header = new DockPanel();
        panel.Children.Add(header);
        header.MouseLeftButtonDown += (_, args) => { if (args.LeftButton == MouseButtonState.Pressed && !args.Handled) dialog.DragMove(); };
        var close = ButtonFor(header, Tr("关闭", "Close"), dialog.Close);
        close.Content = Ui.Icon("close", 14);
        close.Background = Brushes.Transparent; close.Padding = new Thickness(6);
        System.Windows.Automation.AutomationProperties.SetName(close, Tr("关闭", "Close"));
        DockPanel.SetDock(close, Dock.Right);
        var picker = new ComboBox
        {
            ItemsSource = groups.Select(g => g == "未分组" ? Tr(g) : g).ToArray(),
            SelectedIndex = groups.IndexOf(group),
            MinWidth = 108,
            MaxWidth = 156,
            Margin = new Thickness(6, 0, 8, 0),
            VerticalAlignment = VerticalAlignment.Center
        };
        System.Windows.Automation.AutomationProperties.SetName(picker, Tr("添加到", "Add to"));
        DockPanel.SetDock(picker, Dock.Right); header.Children.Add(picker);
        var label = new Label { Content = Tr("添加到", "Add to"), Target = picker, VerticalAlignment = VerticalAlignment.Center };
        DockPanel.SetDock(label, Dock.Right); header.Children.Add(label);
        header.Children.Add(new TextBlock { Text = dialog.Title, FontWeight = FontWeights.Bold, VerticalAlignment = VerticalAlignment.Center }.WithSize("TitleSize"));
        var options = CreationOptions();
        var grid = new System.Windows.Controls.Primitives.UniformGrid { Columns = 3, Margin = new Thickness(-6, 12, -6, -6) };
        panel.Children.Add(grid);
        var index = -1;
        void Choose(int i) { index = i; dialog.DialogResult = true; }
        for (int i = 0; i < options.Length; i++)
        {
            int n = i;
            var button = ButtonFor(grid, options[n].Title, () => Choose(n));
            button.Style = (Style)FindResource("ProjectCard");
            button.Margin = new Thickness(6);
            button.Content = ProjectArtwork.Card(n, options[n].Title);
            System.Windows.Automation.AutomationProperties.SetName(button, options[n].Title);
            System.Windows.Automation.AutomationProperties.SetAcceleratorKey(button, (n + 1).ToString());
        }
        dialog.Loaded += (_, _) => grid.Children[0].Focus();
        picker.DropDownClosed += (_, _) => grid.Children[0].Focus();
        dialog.PreviewKeyDown += (_, key) =>
        {
            if (Keyboard.Modifiers != ModifierKeys.None || picker.IsDropDownOpen) return;
            int number = key.Key switch
            {
                >= Key.D1 and <= Key.D6 => key.Key - Key.D1,
                >= Key.NumPad1 and <= Key.NumPad6 => key.Key - Key.NumPad1,
                _ => -1
            };
            if (number >= 0) { key.Handled = true; Choose(number); return; }
            if (Keyboard.FocusedElement is not Button active) return;
            int current = grid.Children.IndexOf(active);
            if (current < 0) return;
            int step = key.Key switch { Key.Left => -1, Key.Right => 1, Key.Up => -3, Key.Down => 3, _ => 0 };
            if (step == 0) return;
            int next = current + step;
            if (next >= 0 && next < options.Length && (Math.Abs(step) == 3 || current / 3 == next / 3)) grid.Children[next].Focus();
            key.Handled = true;
        };
        if (dialog.ShowDialog() == true && index >= 0)
            CreateIn(groups[picker.SelectedIndex], options[index].Open);
    }
    private void PopulateNew(ItemCollection entries, string group)
    {
        foreach (var (title, action) in CreationOptions())
        {
            var entry = new MenuItem { Header = title };
            entry.Click += (_, _) => CreateIn(group, action);
            entries.Add(entry);
        }
    }
    private void SearchKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape) { if (Search.Text.Length == 0) Hosts.Focus(); else Search.Clear(); e.Handled = true; return; }
        if (e.Key is not (Key.Enter or Key.Down or Key.Up)) return;
        var rows = Hosts.Items.OfType<TreeViewItem>().Where(g => g.IsExpanded).SelectMany(g => g.Items.OfType<TreeViewItem>()).ToList();
        if (rows.Count == 0) return;
        int index = rows.FindIndex(r => r.IsSelected);
        if (index < 0) index = e.Key == Key.Up ? rows.Count - 1 : 0;
        else index = Math.Clamp(index + (e.Key == Key.Up ? -1 : e.Key == Key.Down ? 1 : 0), 0, rows.Count - 1);
        rows[index].IsSelected = true; rows[index].BringIntoView();
        if (e.Key == Key.Enter) ConnectHost(sender, e);
        e.Handled = true;
    }
    private bool MatchesProject(JsonObject item, string category, Dictionary<JsonObject, string> snippets)
    {
        var query = Search.Text;
        if (query.Length == 0) return true;
        bool Match(string? field) => field?.Contains(query, StringComparison.CurrentCultureIgnoreCase) == true;
        if (Match(category) || Match(Tr(category)) || Match(item["group"]?.ToString() ?? "未分组")) return true;
        if (category == "便签")
        {
            if (Match("Markdown") || Match(item["title"]?.ToString())) return true;
            var text = item["text"]?.GetValue<string>() ?? "";
            int start = text.IndexOf(query, StringComparison.CurrentCultureIgnoreCase);
            if (start < 0) return false;
            var elements = System.Globalization.StringInfo.GetTextElementEnumerator(text, start);
            int end = start;
            for (int i = 0; i < 72 && elements.MoveNext(); i++) end += elements.GetTextElement().Length;
            snippets[item] = text[start..end].ReplaceLineEndings(" ");
            return true;
        }
        if (Match(item["name"]?.ToString())) return true;
        if (category == "验证器") return Match("TOTP") || Match(item["account"]?.ToString()) || Match(item["issuer"]?.ToString());
        return Match(item["engine"]?.ToString() == "mysql" ? "MySQL" : "PostgreSQL") ||
            Match(item["host"]?.ToString()) || Match(item["database"]?.ToString()) ||
            Match(item["user"]?.ToString()) || Match(item["port"]?.ToString());
    }
    private static string NoteDetail(JsonObject item) =>
        double.TryParse(item["modified"]?.ToString(), System.Globalization.CultureInfo.InvariantCulture, out var stamp) && stamp is > 0 and < 250000000000
        ? "Markdown · " + new DateTime(2001, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(stamp).ToLocalTime().ToString("g") : "Markdown";

    private void RefreshSavedNote(JsonObject note)
    {
        if (locked || !ready || !workspace.Notes.Contains(note)) return;
        // A body edit can add or remove a search hit. Otherwise skip rebuilding
        // the tree when the note is already first and its displayed time is unchanged.
        if (Search.Text.Length == 0)
        {
            foreach (TreeViewItem group in Hosts.Items)
                if (group.Items.Count > 0 && group.Items[0] is TreeViewItem first && ReferenceEquals(first.Tag, note)
                    && Equals(first.ToolTip, note["title"] + " · " + NoteDetail(note))) return;
        }
        RefreshHosts();
    }

    private void AddProjects()
    {
        var snippets = new Dictionary<JsonObject, string>();
        foreach (var (list, kind, label) in new[] { (workspace.Postgres, "postgres", "数据库"), (workspace.Notes, "markdown", "便签"), (workspace.Authenticators, "authenticator", "验证器") })
            foreach (var group in list.Where(x => MatchesProject(x, label, snippets)).GroupBy(x => x["group"]?.ToString() ?? "未分组"))
            {
                var parent = GroupNode(group.Key, label);
                foreach (var item in group.OrderBy(x => (x["name"] ?? x["title"])?.ToString()))
                {
                    var name = (item["name"] ?? item["title"])!.ToString();
                    var row = new TreeViewItem { Header = Tr(label) + "   " + name, Tag = item, ContextMenu = new ContextMenu() };
                    void Entry(string text, Action run) { var m = new MenuItem { Header = Tr(text) }; m.Click += (_, _) => { try { run(); } catch (Exception ex) { Error(ex); } }; row.ContextMenu.Items.Add(m); }
                    Entry("打开", () => OpenProject(item));
                    if (kind == "postgres") Entry("复制连接", () => DuplicateDatabase(item));
                    Entry("编辑", () => { if (kind == "postgres") EditDatabase(item); else EditItem(item, kind == "authenticator"); });
                    Entry("删除", () =>
                    {
                        if (kind == "markdown" && toolTabs.ContainsKey(item["id"]!.ToString())) { DeleteOpenNote(item); return; }
                        if (MessageBox.Show(this, Tr("删除", "Delete") + " “" + name + "”?", "PocketSSH", MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
                        var sync = workspace.Sync.DeepClone().AsObject(); int index = list.IndexOf(item);
                        try { RecordDeletion(kind, item["id"]!.ToString()); list.Remove(item); Vault.Save(workspace); }
                        catch { workspace.Sync = sync; if (!list.Contains(item)) list.Insert(index, item); throw; }
                        if (kind == "authenticator" && toolTabs.TryGetValue(item["id"]!.ToString(), out var opened)) CloseTab(opened);
                        RefreshHosts();
                    });
                    if (kind == "markdown") NoteActions(item, Entry);
                    string detail = kind switch
                    {
                        "postgres" => $"{(item["engine"]?.ToString() == "mysql" ? "MySQL" : "PostgreSQL")} · {item["database"]} · {item["host"]}:{item["port"]}",
                        "authenticator" => "TOTP · " + item["account"],
                        _ => NoteDetail(item)
                    };
                    DecorateRow(row, item["id"]!.ToString(), group.Key, Tr(label), name, detail, snippets.GetValueOrDefault(item));
                    parent.Items.Add(row);
                }

            }
    }
    private readonly Dictionary<string, TabItem> toolTabs = new(StringComparer.OrdinalIgnoreCase);
    private void OpenProject(JsonObject item)
    {
        if (toolTabs.TryGetValue(item["id"]!.ToString(), out var tab)) { Tabs.SelectedItem = tab; return; }
        if (workspace.Postgres.Contains(item)) OpenDatabase(item);
        else if (workspace.Notes.Contains(item)) OpenNote(item);
        else OpenToken(item);
    }
}
