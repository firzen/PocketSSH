using Microsoft.Win32;
using static PocketSSH.Localization;
using System.Windows.Automation;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;

namespace PocketSSH;

public partial class MainWindow
{
    private void InitTransfer(TerminalView terminal, StackPanel actions)
    {
        var id = terminal.Session;
        var sftp = new Button { Content = Translate("文件"), ToolTip = "浏览、上传和下载 SFTP 文件" };
        var history = new Button { Content = Translate("历史"), ToolTip = "搜索终端历史记录" };
        var zmodem = new Button { Visibility = Visibility.Collapsed, MaxWidth = 210 };
        actions.Children.Add(zmodem);
        actions.Children.Add(sftp);
        actions.Children.Add(history);
        TransferWindow? browser = null;
        void LocalizeTransfer()
        {
            sftp.Content = Translate("文件"); history.Content = Translate("历史");
            sftp.ToolTip = Translate("浏览、上传和下载 SFTP 文件", "Browse, upload and download SFTP files");
            history.ToolTip = Translate("搜索终端历史记录", "Search terminal history");
            browser?.Localize();
        }
        LocalizeTransfer();
        PreferencesChanged += LocalizeTransfer;
        void Browse(string[]? files = null)
        {
            if (terminal.Closed) return;
            if (browser != null) { browser.Activate(); if (files != null) browser.ReceiveDrop(files, true); return; }
            browser = new TransferWindow(this, id, files, sessions.TryGetValue(terminal, out var host) ? $"{host.user}@{host.address}" : "SSH");
            var root = (FrameworkElement)Content;
            void VisibilityChanged(object sender, DependencyPropertyChangedEventArgs args)
            {
                if (browser == null) return;
                if (root.IsVisible) browser.Show(); else browser.Hide();
            }
            root.IsVisibleChanged += VisibilityChanged;
            browser.Closed += (_, _) => { root.IsVisibleChanged -= VisibilityChanged; browser = null; };
            browser.Show();
        }
        sftp.Click += (_, _) => Browse();
        terminal.AllowDrop = true;
        terminal.DragOver += (_, e) =>
        {
            var enabled = !terminal.Closed && !locked && e.Data.GetDataPresent(DataFormats.FileDrop)
                && e.AllowedEffects.HasFlag(DragDropEffects.Copy);
            terminal.HighlightDrop(enabled);
            e.Effects = enabled ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        };
        terminal.DragLeave += (_, _) => terminal.HighlightDrop(false);
        terminal.Drop += (_, e) =>
        {
            terminal.HighlightDrop(false);
            if (!locked && !terminal.Closed && e.Data.GetData(DataFormats.FileDrop) is string[] files)
            {
                e.Effects = DragDropEffects.Copy;
                Browse(files);
            }
            else e.Effects = DragDropEffects.None;
            e.Handled = true;
        };
        history.Click += (_, _) => ShowTerminalHistory(terminal);
        ulong prompted = 0, dismissed = 0;
        zmodem.Click += (_, _) =>
        {
            var state = terminal.Frame.GetProperty("zmodem");
            var serial = state.GetProperty("serial").GetUInt64();
            try
            {
                if (state.GetProperty("phase").GetString() is "active" or "choose" or "cancelling")
                    Core.Call(new { op = "zmodem", id, serial, action = "cancel" });
                else { dismissed = serial; zmodem.Visibility = Visibility.Collapsed; }
            }
            catch (Exception ex) { Error(ex); }
        };
        terminal.StatusChanged += () => { if (terminal.Closed) { PreferencesChanged -= LocalizeTransfer; browser?.Close(); } };
        terminal.FrameChanged += state =>
        {
            var phase = state.GetProperty("phase").GetString();
            if (phase == "idle") { zmodem.Visibility = Visibility.Collapsed; return; }
            var serial = state.GetProperty("serial").GetUInt64();
            if (serial == dismissed) return;
            zmodem.Visibility = Visibility.Visible;
            zmodem.Content = phase is "active" or "choose" or "cancelling"
                ? $"{Translate("取消", "Cancel")} · {state.GetProperty("bytes")} / {state.GetProperty("total")} B"
                : Translate(state.GetProperty("message").GetString() ?? "") + " ×";
            zmodem.ToolTip = state.GetProperty("name").GetString() + "  " + Translate(state.GetProperty("message").GetString() ?? "");
            if (phase != "choose" || prompted == serial) return;
            prompted = serial;
            Dispatcher.InvokeAsync(() =>
            {
                if (terminal.Closed || !IsVisible || locked) return;
                var send = state.GetProperty("direction").GetString() == "send";
                var picker = new OpenFileDialog { Title = Translate("ZMODEM 上传", "ZMODEM upload"), Multiselect = true };
                var folder = new OpenFolderDialog { Title = Translate("ZMODEM 下载目录", "ZMODEM download folder") };
                try
                {
                    bool ok = (send ? picker.ShowDialog(this) : folder.ShowDialog(this)) == true;
                    if (!terminal.Closed) Core.Call(new { op = "zmodem", id, serial, action = ok ? "start" : "cancel", files = picker.FileNames, directory = folder.FolderName });
                }
                catch (Exception ex) { Error(ex); }
                terminal.Focus();
            });
        };
    }
}

internal sealed class TransferWindow : Window
{
    private sealed record Entry(string Name, bool Folder, bool Link, long? Size)
    {
        public override string ToString() => Folder ? $"{Translate("目录", "Folder")}    {Name}/" : Link ? $"{Translate("链接", "Link")}    {Name}" : $"{Name}    {Size:N0} B";
    }
    private readonly ulong id;
    private readonly TextBox path = new() { ToolTip = "远端目录" };
    private readonly ListBox listing = new() { Background = System.Windows.Media.Brushes.Transparent, Foreground = (System.Windows.Media.Brush)Application.Current.FindResource("Primary") };
    private readonly TextBlock status = new() { VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly ProgressBar meter = new() { Height = 4, Maximum = 1, Visibility = Visibility.Collapsed };
    private readonly Button cancel = new() { Content = "取消传输", IsEnabled = false };
    private readonly DockPanel commands = new();
    private readonly Button download = new() { Content = "打开或下载" };
    private bool busy, cancelled, closing;
    private string current = ".";
    private readonly Button up = new();
    private readonly Button go = new() { IsDefault = true };
    private readonly Button upload = new();
    internal void Localize()
    {
        Title = Translate("SFTP 文件", "SFTP files");
        path.ToolTip = Translate("远端目录", "Remote directory");
        AutomationProperties.SetName(path, (string)path.ToolTip);
        AutomationProperties.SetName(listing, Translate("远端文件", "Remote files"));
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        listing.SetResourceReference(ForegroundProperty, "Primary");
        up.Content = Translate("上级", "Up");
        go.Content = Translate("前往", "Go");
        upload.Content = Translate("上传…", "Upload…");
        cancel.Content = Translate("取消传输", "Cancel transfer");
        download.Content = Translate("打开或下载", "Open or download");
        listing.Items.Refresh();
    }
    private readonly string server;
    public TransferWindow(Window owner, ulong session, string[]? files, string server)
    {
        this.server = server;
        Owner = owner; id = session; Title = "SFTP 文件"; Width = 670; Height = 480;
        MinWidth = 490; MinHeight = 290; WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var panel = new DockPanel { Margin = new Thickness(14) };
        var bottom = new DockPanel();
        DockPanel.SetDock(cancel, Dock.Right); bottom.Children.Add(cancel); bottom.Children.Add(status);
        DockPanel.SetDock(bottom, Dock.Bottom); panel.Children.Add(bottom);
        DockPanel.SetDock(meter, Dock.Bottom); panel.Children.Add(meter);
        meter.SetResourceReference(ForegroundProperty, "Accent");
        AutomationProperties.SetName(meter, Translate("传输进度", "Transfer progress"));
        DockPanel.SetDock(commands, Dock.Top); panel.Children.Add(commands);
        Localize();
        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) { if (busy) Cancel(); else Close(); e.Handled = true; } };
        commands.Children.Add(up);
        foreach (var button in new[] { download, upload, go })
        { DockPanel.SetDock(button, Dock.Right); commands.Children.Add(button); }
        commands.Children.Add(path);
        panel.Children.Add(listing); Content = panel;
        go.Click += async (_, _) => await LoadPath(path.Text);
        up.Click += async (_, _) => await LoadPath(current.TrimEnd('/') + "/..");
        listing.MouseDoubleClick += async (_, _) => await OpenEntry();
        listing.PreviewKeyDown += async (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; await OpenEntry(); } };
        download.Click += async (_, _) => await OpenEntry();
        upload.Click += async (_, _) =>
        {
            var picker = new OpenFileDialog { Multiselect = true };
            if (picker.ShowDialog(this) == true) await PromptUpload(picker.FileNames, current);
        };
        AllowDrop = true;
        Drop += (_, e) => { if (!busy && e.Data.GetData(DataFormats.FileDrop) is string[] names) ReceiveDrop(names); };
        cancel.Click += (_, _) => Cancel();
        Closing += (_, _) => { closing = true; Cancel(); };
        Loaded += async (_, _) =>
        {
            string initial = ".";
            try { initial = Core.Call(new { op = "current_directory", id }).GetProperty("directory").GetString() ?? "."; } catch { }
            if (files != null && IsVisible) await PromptUpload(files, initial);
            if (listing.ItemsSource == null && !closing)
            {
                var outcome = status.Text;
                if (await LoadPath(initial) && !string.IsNullOrEmpty(outcome)) status.Text = outcome;
            }
        };
    }
    private void Cancel()
    {
        cancelled = true;
        if (!busy) return;
        try { Core.Call(new { op = "transfer_status", id, cancel = true }); }
        catch { /* Session already closed. */ }
    }
    private async Task<bool> Run(Func<Task> action, bool transfer = false)
    {
        if (busy || closing) return false;
        busy = true; cancelled = false; commands.IsEnabled = listing.IsEnabled = false;
        cancel.IsEnabled = transfer;
        meter.Visibility = transfer ? Visibility.Visible : Visibility.Collapsed;
        meter.IsIndeterminate = true;
        status.ToolTip = null;
        var progress = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(160) };
        progress.Tick += (_, _) =>
        {
            try
            {
                var info = Core.Call(new { op = "transfer_status", id, cancel = cancelled });
                if (info.GetProperty("busy").GetBoolean())
                {
                    var sent = info.GetProperty("sent").GetDouble();
                    var total = info.GetProperty("total").GetDouble();
                    meter.IsIndeterminate = total <= 0;
                    meter.Value = total > 0 ? Math.Clamp(sent / total, 0, 1) : 0;
                    status.Text = $"{sent:N0} / {total:N0} B";
                }
            }
            catch { progress.Stop(); }
        };
        if (transfer) progress.Start();
        try { await action(); return !closing && !cancelled; }
        catch (Exception ex) { status.Text = Translate(ex.Message); status.ToolTip = status.Text; return false; }
        finally { progress.Stop(); meter.Visibility = Visibility.Collapsed; busy = false; commands.IsEnabled = listing.IsEnabled = true; cancel.IsEnabled = false; }
    }
    private Task<bool> LoadPath(string directory) => Run(async () =>
    {
        status.Text = Translate("正在读取目录…", "Reading folder…");
        var data = await Task.Run(() => Core.Call(new { op = "sftp_list", id, directory }));
        current = path.Text = data.GetProperty("directory").GetString()!;
        listing.ItemsSource = data.GetProperty("entries").EnumerateArray().Select(item => new Entry(
            item.GetProperty("name").GetString()!, item.GetProperty("directory").GetBoolean(),
            item.GetProperty("link").GetBoolean(), item.GetProperty("size").ValueKind == JsonValueKind.Number ? item.GetProperty("size").GetInt64() : null))
            .OrderByDescending(item => item.Folder).ThenBy(item => item.Name).ToList();
        status.Text = string.Format(Translate("{0} 项", "{0} items"), listing.Items.Count);
    });
    private async Task OpenEntry()
    {
        if (busy || listing.SelectedItem is not Entry entry) return;
        string remote = current.TrimEnd('/') + "/" + entry.Name;
        if (entry.Folder) { await LoadPath(remote); return; }
        var picker = new SaveFileDialog { FileName = entry.Name.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 ? entry.Name : "", OverwritePrompt = false };
        if (picker.ShowDialog(this) != true) return;
        string local = picker.FileName;
        bool overwrite = File.Exists(local);
        if (overwrite && MessageBox.Show(this, string.Format(Translate("覆盖 {0}？", "Overwrite {0}?"), local), Title, MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        await Run(async () =>
        {
            status.Text = Translate("正在下载…", "Downloading…");
            await Task.Run(() => Core.Call(new { op = "download_file", id, remote, local, overwrite }));
            status.Text = Translate("下载完成 · ", "Downloaded · ") + local;
        }, true);
    }
    public async void ReceiveDrop(string[] files, bool fromTerminal = false)
    {
        if (busy) { status.Text = Translate("请等待当前操作完成", "Wait for the current action to finish"); return; }
        string directory = current;
        if (fromTerminal)
        {
            try { directory = Core.Call(new { op = "current_directory", id }).GetProperty("directory").GetString() ?? "."; }
            catch { directory = "."; }
        }
        await PromptUpload(files, directory);
    }

    private async Task PromptUpload(string[] files, string directory)
    {
        if (busy || closing || !IsVisible || files.Length == 0) return;
        try
        {
            if (files.Any(f => !File.Exists(f) || File.GetAttributes(f).HasFlag(FileAttributes.ReparsePoint)))
            {
                MessageBox.Show(this, Translate("仅支持普通文件，请勿拖入文件夹或符号链接。", "Choose regular files only, not folders or symbolic links."));
                return;
            }
        }
        catch (Exception ex) { status.Text = Translate(ex.Message); return; }
        var dialog = new Window
        {
            Title = Translate("上传文件", "Upload files"),
            Owner = this,
            Width = 496,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            SizeToContent = SizeToContent.Height,
            MaxHeight = SystemParameters.WorkArea.Height * .9
        };
        var panel = new StackPanel { Margin = new Thickness(24) };
        dialog.Content = new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        panel.Children.Add(Ui.Heading(dialog.Title, server, "ssh"));
        var names = new ListBox { ItemsSource = files.Select(f => Path.GetFileName(f)).ToList(), Padding = new Thickness(8), MaxHeight = 160, Margin = new Thickness(0, 0, 0, 16) };
        AutomationProperties.SetName(names, dialog.Title);
        names.SetResourceReference(BackgroundProperty, "Panel"); names.SetResourceReference(ForegroundProperty, "Primary");
        panel.Children.Add(names);
        var target = new TextBox { Text = directory };
        var caption = Translate("远端目录", "Remote directory");
        AutomationProperties.SetName(target, caption);
        panel.Children.Add(new TextBlock { Text = caption });
        panel.Children.Add(target);
        var hint = new TextBlock
        {
            Text = Translate("同名文件会询问覆盖或跳过。支持普通文件，不支持文件夹。", "You can overwrite or skip existing files. Only regular files are supported."),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 4, 0, 16)
        };
        hint.SetResourceReference(TextBlock.FontSizeProperty, "CaptionSize");
        hint.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
        panel.Children.Add(hint);
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        actions.Children.Add(new Button { IsCancel = true, Content = Translate("取消", "Cancel") });
        var accept = new Button { IsDefault = true, Content = Translate("上传", "Upload"), IsEnabled = target.Text.Length > 0 };
        target.TextChanged += (_, _) => accept.IsEnabled = target.Text.Length > 0;
        accept.Click += (_, _) => dialog.DialogResult = true;
        actions.Children.Add(accept); panel.Children.Add(actions);
        dialog.Loaded += (_, _) => target.Focus();
        if (dialog.ShowDialog() != true || !IsVisible || closing) return;
        await Upload(files, target.Text);
    }

    private async Task Upload(string[] files, string directory)
    {
        int count = 0, skipped = 0;
        bool success = await Run(async () =>
        {
            foreach (var local in files)
            {
                if (cancelled) return;
                if (!File.Exists(local)) throw new IOException(Translate("请选择普通文件", "Choose a regular file"));
                status.Text = Translate("正在检查 · ", "Checking · ") + Path.GetFileName(local);
                var check = await Task.Run(() => Core.Call(new { op = "upload_check", id, directory, name = Path.GetFileName(local) }));
                if (cancelled) return;
                directory = check.GetProperty("directory").GetString()!;
                bool overwrite = check.GetProperty("exists").GetBoolean();
                if (overwrite)
                {
                    if (!IsVisible) { cancelled = true; return; }
                    var choice = MessageBox.Show(this, string.Format(Translate("覆盖远端同名文件 {0}？", "Overwrite remote file {0}?"), Path.GetFileName(local)), Title, MessageBoxButton.YesNoCancel, MessageBoxImage.Warning, MessageBoxResult.No);
                    if (choice == MessageBoxResult.Cancel) { cancelled = true; return; }
                    if (choice != MessageBoxResult.Yes) { skipped++; continue; }
                }
                await Task.Run(() => Core.Call(new { op = "upload_file", id, local, directory, overwrite }));
                count++;
            }
        }, true);
        if (closing) return;
        var summary = string.Format(Translate("成功 {0}，跳过 {1}，未上传 {2}。", "Uploaded {0}, skipped {1}, not uploaded {2}."), count, skipped, files.Length - count - skipped);
        var result = success ? Translate("上传完成", "Upload complete") : cancelled ? Translate("上传已停止", "Upload stopped") : status.Text;
        if (success && !await LoadPath(directory)) result += " · " + status.Text;
        status.Text = result + " · " + summary;
        status.ToolTip = status.Text;
    }
}
