using System.ComponentModel;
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
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(50) };
    private bool polling;
    private bool ready;
    public MainWindow()
    {
        InitializeComponent();
        try { workspace = Vault.Load(); ready = true; RefreshHosts(); }
        catch (Exception ex) { MessageBox.Show(this, "无法读取本机加密资料，已停止加载以保护原文件。\n" + ex.Message); Loaded += (_, _) => Close(); }
        timer.Tick += Poll; timer.Start(); Closing += OnClosing;
    }
    private void OpenSettings(object sender, RoutedEventArgs e) => new SettingsWindow(this).ShowDialog();
    private void RefreshHosts()
    {
        Hosts.Items.Clear();
        foreach (var group in workspace.Hosts.Where(h => string.Join(" ", h.name, h.address, h.user, h.group).Contains(Search.Text, StringComparison.OrdinalIgnoreCase)).GroupBy(h => h.group).OrderBy(g => g.Key))
        {
            var item = new TreeViewItem { Header = "▱  " + group.Key, IsExpanded = true };
            foreach (var host in group.OrderBy(h => h.name))
            {
                var row = new TreeViewItem { Header = "⌨  " + host.name, Tag = host, ToolTip = $"{host.user}@{host.address}:{host.port} · 双击连接" };
                var menu = new ContextMenu();
                void Action(string title, RoutedEventHandler action) { var entry = new MenuItem { Header = title }; entry.Click += (_, e) => { row.IsSelected = true; action(row, e); }; menu.Items.Add(entry); }
                Action("连接", ConnectHost); Action("编辑连接…", EditHost); Action("删除", DeleteHost); row.ContextMenu = menu; item.Items.Add(row);
            }
            Hosts.Items.Add(item);
        }
        NoHosts.Visibility = Hosts.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        NoHosts.Text = Search.Text.Length == 0 ? "暂无主机，点击 + 添加" : "没有匹配的主机";
        FirstHost.Visibility = workspace.Hosts.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }
    private Host? Selected => (Hosts.SelectedItem as TreeViewItem)?.Tag as Host;
    private void SearchChanged(object sender, TextChangedEventArgs e) { if (ready) RefreshHosts(); }
    private void AddHost(object sender, RoutedEventArgs e) => Edit(null);
    private void EditHost(object sender, RoutedEventArgs e) { if (Selected is { } host) Edit(host); }
    private void Edit(Host? host)
    {
        var editor = new HostEditor(this, host, result =>
        {
            var next = new Workspace { Hosts = workspace.Hosts.ToList(), Trust = workspace.Trust };
            if (host is null) next.Hosts.Add(result);
            else next.Hosts[next.Hosts.FindIndex(item => ReferenceEquals(item, host))] = result;
            Vault.Save(next);
            workspace = next;
        });
        if (editor.ShowDialog() == true) RefreshHosts();
    }
    private void DeleteHost(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } host || MessageBox.Show(this, "删除主机「" + host.name + "」？", "PocketSSH", MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
        var index = workspace.Hosts.IndexOf(host); workspace.Hosts.RemoveAt(index);
        try { Vault.Save(workspace); RefreshHosts(); } catch (Exception ex) { workspace.Hosts.Insert(index, host); Error(ex); }
    }
    private static string TrustKey(Host host) => System.Text.Json.JsonSerializer.Serialize(new object[] { host.address, host.port });
    private void ConnectHost(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } host) return;
        Connect(host);
    }
    private void Connect(Host host, TabItem? replacing = null)
    {
        try
        {
            var credential = host.credential ?? new();
            var result = Core.Call(new { op = "connect", connection = new { host.address, host.user, host.port, credential.password, credential.pem, credential.passphrase, trusted = workspace.Trust.GetValueOrDefault(TrustKey(host), "") } });
            var terminal = new TerminalView(result.GetProperty("id").GetUInt64());
            sessions.Add(terminal, host);
            terminal.StatusChanged += () => UpdateStatus(terminal);
            var tab = new TabItem();
            var heading = new StackPanel { Orientation = Orientation.Horizontal };
            var mark = new TextBlock { Text = "○", Foreground = (Brush)FindResource("Accent"), FontSize = 9, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0,0,7,0) };
            heading.Children.Add(mark); heading.Children.Add(new TextBlock { Text = host.name, FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
            var close = new Button { Content = "×", Padding = new Thickness(8,0,0,0), ToolTip = "关闭会话（Ctrl+Shift+W）" }; close.Click += (_, _) => CloseTab(tab); heading.Children.Add(close);
            tab.Header = heading; tab.Tag = terminal; tab.Content = SessionPanel(terminal, host);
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
            UpdateChrome();
            terminal.Dispatcher.BeginInvoke(() => terminal.Focus(), DispatcherPriority.Input);
        }
        catch (Exception ex) { Error(ex); }
    }
    private async void Poll(object? sender, EventArgs e)
    {
        if (polling) return; polling = true;
        try
        {
            foreach (var (terminal, host) in sessions.Where(pair => !pair.Key.Closed).ToArray())
            {
                var frame = await Task.Run(() => Core.Call(new { op = "frame", id = terminal.Session, revision = terminal.Revision }));
                if (!sessions.ContainsKey(terminal) || frame.TryGetProperty("unchanged", out _)) continue;
                terminal.Update(frame);
                var sessionTab = Tabs.Items.Cast<TabItem>().FirstOrDefault(t => ReferenceEquals(t.Tag, terminal));
                if (sessionTab?.Header is StackPanel heading && heading.Children[0] is TextBlock mark)
                    mark.Text = frame.GetProperty("status").GetString() == "已连接" ? "●" : "○";
                UpdateStatus(terminal);
                if (frame.GetProperty("needsTrust").GetBoolean())
                {
                    var fingerprint = frame.GetProperty("fingerprint").GetString()!;
                    bool accept = MessageBox.Show(this, host.address + ":" + host.port + "\n" + fingerprint + "\n\n请通过可信渠道核对服务器指纹。信任并继续？", "服务器指纹", MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes;
                    if (accept)
                    {
                        var key = TrustKey(host); var previous = workspace.Trust.GetValueOrDefault(key); workspace.Trust[key] = fingerprint;
                        try { Vault.Save(workspace); }
                        catch { if (previous is null) workspace.Trust.Remove(key); else workspace.Trust[key] = previous; Core.Call(new { op = "trust", id = terminal.Session, accept = false }); throw; }
                    }
                    Core.Call(new { op = "trust", id = terminal.Session, accept });
                }
            }
        }
        catch (Exception ex) { Status.Text = ex.Message; }
        finally { polling = false; }
    }
    private void UpdateChrome()
    {
        EmptyState.Visibility = Tabs.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        SessionCount.Text = $"{Tabs.Items.Count} 个会话";
    }
    private void UpdateStatus(TerminalView terminal)
    {
        if (!ReferenceEquals((Tabs.SelectedItem as TabItem)?.Tag, terminal) || !sessions.TryGetValue(terminal, out var host)) return;
        var state = terminal.Closed ? "已断开" : terminal.Frame.ValueKind == JsonValueKind.Object
            ? terminal.Frame.GetProperty("status").GetString() : "正在连接";
        Status.Text = host.name + " · " + (terminal.LastError ?? state);
        Status.ToolTip = terminal.LastError;
        Status.SetResourceReference(ForegroundProperty, terminal.LastError is null ? "Secondary" : "Warning");
    }
    private void TabChanged(object sender, SelectionChangedEventArgs e)
    {
        if ((Tabs.SelectedItem as TabItem)?.Tag is TerminalView terminal)
        {
            UpdateStatus(terminal);
            terminal.Dispatcher.BeginInvoke(() => terminal.Focus(), DispatcherPriority.Input);
        }
        else if (Status is not null)
        {
            Status.Text = "SSH · UTF-8";
            Status.ToolTip = null;
            Status.SetResourceReference(ForegroundProperty, "Secondary");
        }
    }
    private void HostKeyDown(object sender, KeyEventArgs e) { if (e.Key == Key.Enter) { ConnectHost(sender, e); e.Handled = true; } }
    private void WindowKeyDown(object sender, KeyEventArgs e)
    {
        var modifiers = Keyboard.Modifiers;
        if (modifiers == ModifierKeys.Control && e.Key == Key.N) AddHost(sender, e);
        else if (modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.F) { Search.Focus(); Search.SelectAll(); }
        else if (modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.W) CloseSession(sender, e);
        else if (modifiers.HasFlag(ModifierKeys.Control) && e.Key == Key.Tab && Tabs.Items.Count > 0) { Tabs.SelectedIndex = (Tabs.SelectedIndex + (modifiers.HasFlag(ModifierKeys.Shift) ? -1 : 1) + Tabs.Items.Count) % Tabs.Items.Count; }
        else return;
        e.Handled = true;
    }
    private DockPanel SessionPanel(TerminalView terminal, Host host)
    {
        var panel = new DockPanel();
        var info = new DockPanel { Margin = new Thickness(14,8,14,8) };
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        void Action(string title, Action run) { var button = new Button { Content = title, FontSize = 11 }; button.Click += (_, _) => { try { run(); } catch (Exception ex) { Error(ex); } }; actions.Children.Add(button); }
        Action("断开", () => {
            if (!ConfirmDisconnect(terminal, "断开")) return;
            terminal.Disconnect();
            Status.Text = host.name + " · 已断开";
        });
        Action("重新连接", () => {
            if (!ConfirmDisconnect(terminal, "重新连接")) return;
            var old = Tabs.Items.Cast<TabItem>().FirstOrDefault(t => ReferenceEquals(t.Tag, terminal));
            if (old is not null) Connect(host, old);
        });
        DockPanel.SetDock(actions, Dock.Right); info.Children.Add(actions);
        info.Children.Add(new TextBlock { Text = $"{host.user}@{host.address}:{host.port}", FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
        DockPanel.SetDock(info, Dock.Top); panel.Children.Add(info);
        var keys = new DockPanel { Margin = new Thickness(6) };
        var hint = new TextBlock { Text = "Ctrl+Shift+C 复制屏幕 · Ctrl+Shift+V 粘贴", FontSize = 11, Foreground = (Brush)FindResource("Secondary"), VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right };
        DockPanel.SetDock(hint, Dock.Right); keys.Children.Add(hint);
        foreach (var (label, text) in new[] { ("Esc", "\x1b"), ("Tab", "\t"), ("Ctrl-C", "\x03"), ("Ctrl-D", "\x04") })
        {
            var button = new Button { Content = label, FontSize = 11 }; button.Click += (_, _) => { try { Core.Call(new { op = "input", id = terminal.Session, text, key = true }); terminal.Focus(); } catch (Exception ex) { Error(ex); } }; DockPanel.SetDock(button, Dock.Left); keys.Children.Add(button);
        }
        DockPanel.SetDock(keys, Dock.Bottom); panel.Children.Add(keys); panel.Children.Add(terminal); return panel;
    }
    private void CloseSession(object sender, RoutedEventArgs e)
    {
        if (Tabs.SelectedItem is TabItem tab) CloseTab(tab);
    }
    private bool ConfirmDisconnect(TerminalView terminal, string action) =>
        terminal.Closed || (terminal.Frame.ValueKind == JsonValueKind.Object && terminal.Frame.GetProperty("ended").GetBoolean()) ||
        MessageBox.Show(this, $"{action}会话？连接将断开，远端任务可能中断。", "PocketSSH",
            MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes;

    private void CloseTab(TabItem tab)
    {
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
        if (sessions.Count > 0 && MessageBox.Show(this, "退出将断开所有 SSH 会话，继续？", "PocketSSH", MessageBoxButton.YesNo) != MessageBoxResult.Yes) { e.Cancel = true; return; }
        timer.Stop(); foreach (var terminal in sessions.Keys) { try { Core.Call(new { op = "close", id = terminal.Session }); } catch { } } sessions.Clear();
    }
    private void Error(Exception ex) => MessageBox.Show(this, ex.Message, "PocketSSH", MessageBoxButton.OK, MessageBoxImage.Error);
}
