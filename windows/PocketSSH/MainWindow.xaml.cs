using System.ComponentModel;
using System.Text.Json.Nodes;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using System.Windows.Input;
using System.Windows.Media;
namespace PocketSSH;

public partial class MainWindow : Window
{
    private Workspace workspace = new();
    private readonly Dictionary<TerminalView, Host> sessions = [];
    private bool stopped;
    private bool polling;
    private bool ready;
    private int textScale;
    private void CheckTextScale()
    {
        if (ready && !locked && !stopped && textScale != Typography.Scale())
        {
            RefreshDisplay();
            RefreshHosts();
        }
    }
    private void SystemPreferenceChanged(object sender, Microsoft.Win32.UserPreferenceChangedEventArgs e)
        => Dispatcher.InvokeAsync(CheckTextScale);
    public MainWindow()
    {
        InitializeComponent();
        Loaded += (_, _) =>
        {
            // The UI automation smoke test uses fixed Simplified Chinese labels.
            workspace.Display.SystemLanguage = Vault.Folder == Vault.DataFolder(null);
            ApplyLanguage();
            var auto = Vault.TryAutoUnlock();
            if (auto != null) workspace = auto;
            else if (!UnlockWorkspace()) { Close(); return; }
            ready = true; InitSidebar(); RestoreLayout(); ApplyPreferences(); RefreshHosts(); InitSync();
            if (workspace.Notes.Count > 0) WarmEditor();
        };
        Activated += (_, _) => CheckTextScale();
        Microsoft.Win32.SystemEvents.UserPreferenceChanged += SystemPreferenceChanged;
        Closed += (_, _) => Microsoft.Win32.SystemEvents.UserPreferenceChanged -= SystemPreferenceChanged;
        Closing += OnClosing; Closed += (_, _) => { stopped = true; DropSpare(); };
    }
    private void OpenSettings(object sender, RoutedEventArgs e) => Preferences();
    private void RefreshHosts()
    {
        var selected = RowId((Hosts.SelectedItem as TreeViewItem)?.Tag);
        Hosts.Items.Clear(); onlineMarks.Clear(); tokenPreviews.Clear();
        foreach (var group in workspace.Hosts.Where(h => Search.Text.Length == 0 || new[] { "SSH", h.name, h.address, h.user, h.group, h.port.ToString() }.Any(field => field.Contains(Search.Text, StringComparison.CurrentCultureIgnoreCase))).GroupBy(h => h.group).OrderBy(g => g.Key))
        {
            var item = GroupNode(group.Key, "SSH");
            foreach (var host in group.OrderBy(h => h.name))
            {
                var row = new TreeViewItem { Header = "SSH   " + host.name, Tag = host, ToolTip = $"{host.user}@{host.address}:{host.port}" };
                var menu = new ContextMenu();
                void Action(string title, RoutedEventHandler action) { var entry = new MenuItem { Header = Tr(title) }; entry.Click += (_, e) => { row.IsSelected = true; action(row, e); }; menu.Items.Add(entry); }
                Action("连接", ConnectHost); Action("编辑连接…", EditHost); Action("复制连接", (_, _) => Edit(null, host with { name = host.name + " " + Tr("副本"), credential = null }));
                Action("复制主机地址", (_, _) => { try { Clipboard.SetText(host.address); } catch (Exception ex) { Error(ex); } });
                Action("删除", DeleteHost); row.ContextMenu = menu;
                DecorateRow(row, host.id, host.group, "SSH", host.name, $"{host.user}@{host.address}:{host.port}"); item.Items.Add(row);
            }

        }
        AddProjects();
        ArrangeGroups(); RestoreSelection(selected); RefreshOnline(); RefreshPreviews();
        NoHosts.Visibility = Hosts.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        NoHosts.Text = Tr(Search.Text.Length == 0 ? "暂无项目，点击 + 添加" : "没有匹配的项目");
        FirstHost.Visibility = workspace.Hosts.Count == 0 && !Projects.Any() ? Visibility.Visible : Visibility.Collapsed;
    }
    private Host? Selected => (Hosts.SelectedItem as TreeViewItem)?.Tag as Host;
    private void SearchChanged(object sender, TextChangedEventArgs e)
    {
        if (ready)
        {
            searchFolds.Clear();
            SearchHint.Visibility = SearchPlaceholder.Visibility = Search.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
            ClearQuery.Visibility = Search.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            RefreshHosts();
        }
    }
    private void AddHost(object sender, RoutedEventArgs e) => Edit(null);
    private void EditHost(object sender, RoutedEventArgs e) { if (Selected is { } host) Edit(host); }
    private void Edit(Host? host, Host? template = null)
    {
        var editor = new HostEditor(this, host, result =>
        {
            result = result with { group = string.IsNullOrWhiteSpace(result.group) ? "未分组" : result.group, modified = AppleTime() };
            var previous = workspace.Hosts;
            var next = previous.ToList();
            if (host == null) next.Add(result);
            else next[next.FindIndex(x => x.id == host.id)] = result with { id = host.id };
            workspace.Hosts = next;
            try { Vault.Save(workspace); } catch { workspace.Hosts = previous; throw; }
        }, CreationGroup, template);
        if (editor.ShowDialog() == true)
        {
            RefreshHosts();
            if (editor.RequestedConnection is Host target) Connect(target, null, target.credential);
        }
    }
    private void DeleteHost(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } host || HandleLinkedHostDeletion(host) || MessageBox.Show(this, Tr("删除主机", "Delete host") + " “" + host.name + "”?", "PocketSSH", MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;

        var previousSync = workspace.Sync.DeepClone().AsObject();
        try { RecordDeletion("ssh", host.id); } catch (Exception ex) { Error(ex); return; }
        var index = workspace.Hosts.IndexOf(host); workspace.Hosts.RemoveAt(index);
        try { Vault.Save(workspace); RefreshHosts(); } catch (Exception ex) { workspace.Sync = previousSync; workspace.Hosts.Insert(index, host); Error(ex); }
    }
    private static string TrustKey(Host host) => System.Text.Json.JsonSerializer.Serialize(new object[] { host.address, host.port });
    private void ConnectHost(object sender, RoutedEventArgs e)
    {
        if ((Hosts.SelectedItem as TreeViewItem)?.Tag is JsonObject project) { OpenProject(project); return; }
        if (Selected is not { } host) return;
        Connect(host);
    }
    private void Connect(Host host, TabItem? replacing = null, Credential? once = null)
    {
        try
        {
            host = workspace.Hosts.FirstOrDefault(x => x.id == host.id) ?? host;
            var credential = once ?? host.credential;
            if (credential == null || (credential.password.Length == 0 && credential.pem.Length == 0))
            {
                credential = RequestSessionCredential(host);
                if (credential == null) return;
            }
            var result = Core.Call(new { op = "connect", connection = new { host.address, host.user, host.port, credential.password, credential.pem, credential.passphrase, trusted = workspace.Trust.GetValueOrDefault(TrustKey(host), "") } });
            var terminal = new TerminalView(result.GetProperty("id").GetUInt64());
            sessions.Add(terminal, host with { credential = null });
            ConfigureTerminal(terminal); terminal.ZoomChanged += ZoomTerminals;
            terminal.StatusChanged += () => { UpdateStatus(terminal); RefreshOnline(); };
            var tab = new TabItem();
            var heading = new StackPanel { Orientation = Orientation.Horizontal };
            var mark = new TextBlock { Text = "○", FontSize = 9, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 7, 0) };
            mark.SetResourceReference(TextBlock.ForegroundProperty, "Accent"); heading.Children.Add(mark); heading.Children.Add(Ui.Icon("ssh", 15)); heading.Children.Add(new TextBlock { Text = host.name, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center });
            var close = new Button { Content = "×", Padding = new Thickness(8, 0, 0, 0), ToolTip = Tr("关闭会话（Ctrl+Shift+W）") }; close.Click += (_, _) => CloseTab(tab); heading.Children.Add(close);
            tab.Header = heading; tab.Tag = terminal; tab.Content = SessionPanel(terminal, host with { credential = null }); ConfigureTab(tab); EnableReorder(tab);
            if (replacing?.Tag is TerminalView previous && Tabs.Items.Contains(replacing))
            {
                var index = Tabs.Items.IndexOf(replacing);
                previous.Disconnect();
                sessions.Remove(previous);
                Tabs.Items.RemoveAt(index);
                Tabs.Items.Insert(index, tab);
            }
            else Tabs.Items.Add(tab);
            Tabs.SelectedItem = tab;
            UpdateChrome(); ObserveSessions();
            terminal.Dispatcher.BeginInvoke(() => terminal.Focus(), DispatcherPriority.Input);
        }
        catch (Exception ex) { Error(ex); }
    }
    private async void ObserveSessions()
    {
        if (polling) return;
        polling = true;
        ulong after = 0;
        try
        {
            while (!stopped && sessions.Keys.Any(t => !t.Closed))
            {
                if (locked) { await Task.Delay(150); after = 0; continue; }
                var notification = await Task.Run(() => Core.Call(new { op = "wait_changes", after, timeout_ms = 250 }));
                if (stopped) break;
                if (locked) continue;
                var generation = notification.GetProperty("generation").GetUInt64();
                if (generation == after && sessions.Keys.All(t => t.Closed || t.Revision != 0)) continue;
                after = generation;
                await Task.Delay(16);
                var visible = (Tabs.SelectedItem as TabItem)?.Tag;
                var pending = sessions.Where(p => !p.Key.Closed).OrderByDescending(p => ReferenceEquals(visible, p.Key)).Select(p => (terminal: p.Key, host: p.Value, revision: p.Key.Revision)).ToArray();
                var frames = await Task.Run(() => pending.AsParallel().AsOrdered().Select(p =>
                {
                    try { return Core.Call(new { op = "frame", id = p.terminal.Session, revision = p.revision }); }
                    catch (InvalidOperationException) { return default(JsonElement); }
                }).ToArray());
                for (int i = 0; i < frames.Length; i++)
                {
                    var (terminal, host, _) = pending[i]; var frame = frames[i];
                    if (locked || stopped || terminal.Closed || !sessions.ContainsKey(terminal) || frame.ValueKind != JsonValueKind.Object || frame.TryGetProperty("unchanged", out _)) continue;
                    ApplyFrame(terminal, host, frame);
                }
            }
        }
        catch (Exception ex) { Status.Text = Localization.Translate(ex.Message); await Task.Delay(500); }
        finally { polling = false; if (!stopped && sessions.Keys.Any(t => !t.Closed)) ObserveSessions(); }
    }
    private void ApplyFrame(TerminalView terminal, Host host, JsonElement frame)
    {
        terminal.Update(frame);
        var sessionTab = Tabs.Items.Cast<TabItem>().FirstOrDefault(t => ReferenceEquals(t.Tag, terminal));
        if (sessionTab?.Header is StackPanel heading && heading.Children[0] is TextBlock mark)
            mark.Text = frame.GetProperty("status").GetString() == "已连接" ? "●" : "○";
        UpdateStatus(terminal);
        RefreshOnline();
        if (frame.GetProperty("needsTrust").GetBoolean())
        {
            var fingerprint = frame.GetProperty("fingerprint").GetString()!;
            bool accept = MessageBox.Show(this, host.address + ":" + host.port + "\n" + fingerprint + "\n\n" + Tr("请通过可信渠道核对服务器指纹。信任并继续？", "Verify this fingerprint independently. Trust and connect?"), Tr("服务器指纹"), MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) == MessageBoxResult.Yes;
            if (accept)
            {
                var key = TrustKey(host); var previous = workspace.Trust.GetValueOrDefault(key); workspace.Trust[key] = fingerprint;
                try { Vault.Save(workspace); }
                catch { if (previous is null) workspace.Trust.Remove(key); else workspace.Trust[key] = previous; Core.Call(new { op = "trust", id = terminal.Session, accept = false }); throw; }
            }
            Core.Call(new { op = "trust", id = terminal.Session, accept });
        }
    }
    private void UpdateChrome()
    {
        RefreshOnline();
        EmptyState.Visibility = Tabs.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        UpdateContextStatus();
    }
    private void ScrollTabs(object sender, MouseWheelEventArgs e)
    {
        if (sender is ScrollViewer viewer) { viewer.ScrollToHorizontalOffset(viewer.HorizontalOffset - e.Delta); e.Handled = true; }
    }
    private void UpdateContextStatus()
    {
        if (SessionCount == null || Status == null) return;
        var note = CurrentNoteStatus();
        SessionCount.Visibility = note == null ? Visibility.Visible : Visibility.Collapsed;
        NoteSaveState.Visibility = NoteTime.Visibility = note == null ? Visibility.Collapsed : Visibility.Visible;
        if (note != null)
        {
            Status.Text = "Markdown    " + note.Count;
            NoteTime.Text = note.Time;
            NoteSaveState.Text = note.State;
            NoteSaveState.SetResourceReference(TextBlock.ForegroundProperty, note.Saved ? "Accent" : "Warning");
            return;
        }
        var tabs = Tabs.Items.Cast<TabItem>().ToArray();
        int count = tabs.Count(t => t.Tag is TerminalView || DatabaseEngine(t) != null);
        SessionCount.Text = string.Format(Tr("{0} 个会话", "{0} sessions"), count);
        if (Tabs.SelectedItem is TabItem selected && selected.Tag is not TerminalView)
            Status.Text = DatabaseEngine(selected) ?? Tr("验证器");
        else if (Tabs.SelectedItem == null) Status.Text = "";
    }
    private void UpdateStatus(TerminalView terminal)
    {
        if (!ReferenceEquals((Tabs.SelectedItem as TabItem)?.Tag, terminal) || !sessions.TryGetValue(terminal, out var host)) return;
        var state = terminal.Closed ? "已断开" : terminal.Frame.ValueKind == JsonValueKind.Object
            ? terminal.Frame.GetProperty("status").GetString() : "正在连接";
        Status.Text = host.name + " · " + (terminal.LastError ?? Tr(state ?? ""));
        Status.ToolTip = terminal.LastError;
        Status.SetResourceReference(ForegroundProperty, terminal.LastError is null ? "Secondary" : "Warning");
    }
    private void TabChanged(object sender, SelectionChangedEventArgs e)
    {
        if (e.OriginalSource != Tabs) return;
        UpdateContextStatus();
        DuplicateAction.Visibility = (Tabs.SelectedItem as TabItem)?.Tag is TerminalView ? Visibility.Visible : Visibility.Collapsed;
        if (Tabs.SelectedItem is TabItem selected) selected.Dispatcher.InvokeAsync(() => selected.BringIntoView(), DispatcherPriority.Loaded);
        if ((Tabs.SelectedItem as TabItem)?.Tag is TerminalView terminal)
        {
            UpdateStatus(terminal);
            terminal.Dispatcher.BeginInvoke(() => terminal.Focus(), DispatcherPriority.Input);
        }
        else if (Status is not null)
        {
            Status.ToolTip = null;
            Status.SetResourceReference(ForegroundProperty, "Secondary");
        }
    }
    private void HostKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            if (Search.Text.Length > 0) Search.Clear();
            else if ((Tabs.SelectedItem as TabItem)?.Tag is TerminalView terminal) terminal.Focus();
            e.Handled = true;
            return;
        }
        if (e.Key != Key.Enter || Keyboard.FocusedElement is Button || Hosts.SelectedItem is not TreeViewItem row) return;
        if (SidebarLayout.GetIsFolder(row)) row.IsExpanded = !row.IsExpanded;
        else ConnectHost(sender, e);
        e.Handled = true;
    }
    private void WindowKeyDown(object sender, KeyEventArgs e)
    {
        var modifiers = Keyboard.Modifiers;
        if (WorkspaceShortcut(e)) { e.Handled = true; return; }
        if (modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.P) ChooseProject();
        else if (modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.L) LockWorkspace();
        else if (modifiers == ModifierKeys.Control && e.Key is Key.P or Key.K && !sessions.Keys.Any(t => t.IsKeyboardFocusWithin)) { ShowSidebar(true); Search.Focus(); Search.SelectAll(); }
        else if (modifiers == ModifierKeys.Control && e.Key == Key.N && !sessions.Keys.Any(t => t.IsKeyboardFocusWithin)) NewProject(NewButton, e);
        else if (modifiers == ModifierKeys.Control && e.Key == Key.W && !sessions.Keys.Any(t => t.IsKeyboardFocusWithin)) CloseSession(sender, e);
        else if (modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.F) { ShowSidebar(true); Search.Focus(); Search.SelectAll(); }
        else if (modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.W) CloseSession(sender, e);
        else if (modifiers.HasFlag(ModifierKeys.Control) && e.Key == Key.Tab && Tabs.Items.Count > 0) { Tabs.SelectedIndex = (Tabs.SelectedIndex + (modifiers.HasFlag(ModifierKeys.Shift) ? -1 : 1) + Tabs.Items.Count) % Tabs.Items.Count; }
        else return;
        e.Handled = true;
    }
    private DockPanel SessionPanel(TerminalView terminal, Host host)
    {
        var panel = new DockPanel();
        var info = new DockPanel { Margin = new Thickness(14, 8, 14, 8) };
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        void Action(string title, Action run) { var button = new Button { Content = Tr(title), Tag = new ChromeText(title) }; button.Click += (_, _) => { try { run(); } catch (Exception ex) { Error(ex); } }; actions.Children.Add(button); }
        Action("断开", () =>
        {
            if (!ConfirmDisconnect(terminal, "断开")) return;
            terminal.Disconnect();
            Status.Text = host.name + " · " + Tr("已断开");
        });
        Action("重新连接", () =>
        {
            if (!ConfirmDisconnect(terminal, "重新连接")) return;
            var old = Tabs.Items.Cast<TabItem>().FirstOrDefault(t => ReferenceEquals(t.Tag, terminal));
            if (old is not null) Connect(host, old);
        });
        InitTransfer(terminal, actions);
        DockPanel.SetDock(actions, Dock.Right); info.Children.Add(actions);
        info.Children.Add(new TextBlock { Text = $"{host.user}@{host.address}:{host.port}", TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center });
        DockPanel.SetDock(info, Dock.Top); panel.Children.Add(info);
        var keys = new DockPanel { Margin = new Thickness(6) };
        var hint = new TextBlock { Text = Tr("Ctrl+Shift+C 复制所选内容 · Ctrl+Shift+V 粘贴"), Tag = new ChromeText("Ctrl+Shift+C 复制所选内容 · Ctrl+Shift+V 粘贴"), TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right };
        hint.SetResourceReference(TextBlock.FontSizeProperty, "CaptionSize"); hint.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
        foreach (var (label, text) in new[] { ("Esc", "\x1b"), ("Tab", "\t"), ("Ctrl-C", "\x03"), ("Ctrl-D", "\x04") })
        {
            var button = new Button { Content = label }; button.Click += (_, _) => { try { Core.Call(new { op = "input", id = terminal.Session, text, key = false }); terminal.Focus(); } catch (Exception ex) { Error(ex); } }; DockPanel.SetDock(button, Dock.Left); keys.Children.Add(button);
        }
        keys.Children.Add(hint);
        DockPanel.SetDock(keys, Dock.Bottom); panel.Children.Add(keys); panel.Children.Add(terminal); return panel;
    }
    private void CloseSession(object sender, RoutedEventArgs e)
    {
        if (Tabs.SelectedItem is TabItem tab) CloseTab(tab);
    }
    private bool ConfirmDisconnect(TerminalView terminal, string action) =>
        terminal.Closed || (terminal.Frame.ValueKind == JsonValueKind.Object && terminal.Frame.GetProperty("ended").GetBoolean()) ||
        MessageBox.Show(this, Tr(action) + " · " + Tr("连接将断开，远端任务可能中断。", "Disconnecting may interrupt remote tasks."), "PocketSSH",
            MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes;

    private async void CloseTab(TabItem tab)
    {
        if (tab.Tag is Action cleanup)
        {
            if (!ConfirmDatabaseClose([tab])) return;
            try { if (!await PrepareNoteClose(tab) || !Tabs.Items.Contains(tab)) return; cleanup(); Tabs.Items.Remove(tab); UpdateChrome(); } catch (Exception ex) { Error(ex); }
            return;
        }
        if (tab.Tag is not TerminalView terminal || !ConfirmDisconnect(terminal, "关闭")) return;
        try
        {
            var index = Tabs.SelectedItem == tab ? Tabs.Items.IndexOf(tab) : -1;
            terminal.Disconnect();
            sessions.Remove(terminal);
            Tabs.Items.Remove(tab);
            if (index >= 0) Tabs.SelectedIndex = Math.Min(index, Tabs.Items.Count - 1);
            UpdateChrome();
        }
        catch (Exception ex) { Error(ex); }
    }
    private void OnClosing(object? sender, CancelEventArgs e)
    {
        if (syncExitPending || changingPassword) { e.Cancel = true; return; }
        if (!syncExitApproved && ready)
        {
            if (sessions.Keys.Any(t => !t.Closed) && MessageBox.Show(this, Tr("退出将断开 SSH 会话，继续吗？", "Disconnect SSH sessions and quit?"), "PocketSSH", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) { e.Cancel = true; return; }
            if (!ConfirmDatabaseClose(Tabs.Items.Cast<TabItem>())) { e.Cancel = true; return; }
        }
        if (ready && DelayExitForSync(e)) return;
        try { foreach (var tab in Tabs.Items.Cast<TabItem>().ToArray()) if (tab.Tag is Action cleanup) { cleanup(); tab.Tag = null; Tabs.Items.Remove(tab); } }
        catch (Exception ex) { Error(ex); e.Cancel = true; return; }

        if (ready) SaveLayout(); stopped = true; foreach (var terminal in sessions.Keys) { try { Core.Call(new { op = "close", id = terminal.Session }); } catch { } }
        sessions.Clear();
    }
    private void Error(Exception ex) => MessageBox.Show(this, Tr(ex.Message), "PocketSSH", MessageBoxButton.OK, MessageBoxImage.Error);
}
