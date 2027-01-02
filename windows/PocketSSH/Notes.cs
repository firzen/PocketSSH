using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
namespace PocketSSH;

public partial class MainWindow
{
    private sealed class EmptyStatusVisibility : System.Windows.Data.IValueConverter
    {
        public object Convert(object value, Type type, object parameter, System.Globalization.CultureInfo culture) =>
            value is int length && length > 0 ? Visibility.Visible : Visibility.Collapsed;
        public object ConvertBack(object value, Type type, object parameter, System.Globalization.CultureInfo culture) => throw new NotSupportedException();
    }
    private readonly Dictionary<string, Func<bool, Task>> noteSnapshots = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<TabItem, TextBlock> noteTitles = new();
    private readonly Dictionary<string, double[]> notePositions = new();

    private const string ImageRoot = "https://attachments.pocketssh.invalid/";
    private static string AttachmentPath(string id)
    {
        if (!Regex.IsMatch(id, @"\A[a-f0-9]{64}\z")) throw new InvalidDataException();
        return Path.Combine(Vault.Folder, "attachments", id + ".enc");
    }
    private static byte[] ReadAttachment(string id)
    {
        var bytes = File.ReadAllBytes(AttachmentPath(id));
        if (Convert.ToHexStringLower(SHA256.HashData(bytes)) != id) throw new InvalidDataException("附件已损坏");
        return bytes;
    }
    private async Task<byte[]> ImageBytes(string id)
    {
        var secret = Convert.FromBase64String(workspace.AttachmentKeys[id]);
        var path = AttachmentPath(id);
        bool missing = !File.Exists(path);
        try
        {
            var downloaded = missing ? await DownloadAttachment(id) : null;
            var clear = await Task.Run(() =>
            {
                var bytes = downloaded ?? File.ReadAllBytes(path);
                if (bytes.Length > 16 * 1024 * 1024 + 28 || Convert.ToHexStringLower(SHA256.HashData(bytes)) != id)
                    throw new InvalidDataException("附件校验失败");
                return Vault.Crypt(bytes, secret, false);
            });
            if (downloaded != null && workspace.AttachmentKeys.ContainsKey(id))
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                File.WriteAllBytes(path, downloaded);
            }
            return clear;
        }
        finally { CryptographicOperations.ZeroMemory(secret); }
    }
    private static string ImageType(byte[] data)
    {
        if (data.Length > 16 * 1024 * 1024 || data.Length < 12) throw new InvalidDataException("请选择 16 MiB 以内的图片");
        if (data.AsSpan(1, 3).SequenceEqual("PNG"u8)) return "image/png";
        if (data[0] == 255 && data[1] == 216) return "image/jpeg";
        if (data.AsSpan(0, 3).SequenceEqual("GIF"u8)) return "image/gif";
        if (data.AsSpan(8, 4).SequenceEqual("WEBP"u8)) return "image/webp";
        throw new InvalidDataException("图片格式无效");
    }
    private string StoreImage(byte[] data)
    {
        ImageType(data);
        var secret = RandomNumberGenerator.GetBytes(32);
        var bytes = Vault.Crypt(data, secret, true);
        var id = Convert.ToHexStringLower(SHA256.HashData(bytes));
        var path = AttachmentPath(id);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!); File.WriteAllBytes(path, bytes);
        workspace.AttachmentKeys[id] = Convert.ToBase64String(secret);
        return id;
    }
    private void OpenNote(JsonObject note)
    {
        var id = note["id"]!.ToString();
        var references = References(note);
        Vault.ImagePins[id] = new HashSet<string>(references);
        var inserted = new HashSet<string>();
        var shell = new DockPanel();
        var bar = new DockPanel { Margin = new Thickness(18, 0, 18, 0), MinHeight = 46 };
        DockPanel.SetDock(bar, Dock.Top); shell.Children.Add(bar);
        var icon = Ui.Icon("note", 16); icon.Margin = new Thickness(0, 0, 10, 0);
        icon.SetResourceReference(TextBlock.ForegroundProperty, "Accent");
        bar.Children.Add(icon);
        var more = new Button { Content = Ui.Icon("more", 18), Padding = new Thickness(6), Margin = new Thickness(10, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        var actions = new ContextMenu { PlacementTarget = more, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        var saveAction = new MenuItem { Header = Tr("保存"), InputGestureText = "Ctrl+S" };
        var export = new MenuItem { Header = Tr("导出 Markdown…") };
        export.Click += (_, _) => RunNoteAction(note, "export");
        actions.Items.Add(saveAction); actions.Items.Add(export);
        more.Click += (_, _) => actions.IsOpen = true;
        DockPanel.SetDock(more, Dock.Right); bar.Children.Add(more);
        var switcher = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, MinHeight = 28 };
        DockPanel.SetDock(switcher, Dock.Right); bar.Children.Add(switcher);
        var title = new TextBlock { Text = note["title"]!.ToString(), FontWeight = FontWeights.SemiBold, FontSize = Typography.Body, TextTrimming = TextTrimming.CharacterEllipsis };
        var rename = new Button { Content = title, HorizontalAlignment = HorizontalAlignment.Left, Padding = new Thickness(0), Background = System.Windows.Media.Brushes.Transparent, BorderThickness = new Thickness(0) };
        rename.Click += (_, _) => EditOpenNote(note);
        bar.Children.Add(rename);
        var divider = new Border { Height = 1 };
        divider.SetResourceReference(Border.BackgroundProperty, "Divider");
        DockPanel.SetDock(divider, Dock.Top); shell.Children.Add(divider);
        var tools = new WrapPanel { Margin = new Thickness(8, 0, 8, 0) };
        DockPanel.SetDock(tools, Dock.Top); shell.Children.Add(tools);
        var status = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(10, 0, 10, 0) };
        status.SetResourceReference(TextBlock.ForegroundProperty, "Warning");
        // Even an empty TextBlock can reserve a line above WebView2.
        status.SetBinding(VisibilityProperty, new System.Windows.Data.Binding("Text.Length")
        {
            Source = status,
            Converter = new EmptyStatusVisibility()
        });
        DockPanel.SetDock(status, Dock.Top); shell.Children.Add(status);
        var warning = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(10, 4, 10, 4), Visibility = Visibility.Collapsed };
        warning.SetResourceReference(TextBlock.ForegroundProperty, "Warning");
        DockPanel.SetDock(warning, Dock.Top); shell.Children.Add(warning);
        // Paint the same paper behind the native WebView2 window while it loads.
        var host = new Border();
        shell.Children.Add(host);
        WebView2? web = null;
        bool dirty = false, disposed = false, started = false, unconfirmed = false;
        int count = new System.Globalization.StringInfo(note["text"]!.ToString()).LengthInTextElements;
        string state = "已保存";
        var watchdog = new DispatcherTimer { Interval = TimeSpan.FromSeconds(15) };
        var retry = new Button { Content = Tr("重试"), Margin = new Thickness(3) };
        tools.Children.Add(retry);
        retry.Tag = "重试"; retry.Visibility = Visibility.Collapsed;
        var rescue = ButtonFor(tools, Tr("另存恢复正文…", "Save recovered text…"), () => RunNoteAction(note, "rescue"));
        rescue.Visibility = Visibility.Collapsed;
        var accept = new Button { Content = Tr("使用恢复的正文", "Use recovered text"), Margin = new Thickness(3) };
        tools.Children.Add(accept);
        accept.Click += (_, _) =>
        {
            unconfirmed = false;
            warning.Visibility = accept.Visibility = rescue.Visibility = Visibility.Collapsed;
            UpdateChrome();
        };
        accept.Visibility = Visibility.Collapsed;
        var modes = new List<Button>();
        void Recover(WebView2 failed)
        {
            if (disposed || failed != web) return;
            watchdog.Stop();
            unconfirmed |= started;
            started = false; web = null;
            host.Child = null;
            Dispatcher.InvokeAsync(() => failed.Dispose());
            foreach (var button in modes) button.IsEnabled = false;
            var fallback = new TextBox { Text = note["text"]!.ToString(), AcceptsReturn = true, AcceptsTab = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            System.Windows.Automation.AutomationProperties.SetName(fallback, Tr("源码"));
            fallback.TextChanged += (_, _) => Changed(fallback.Text);
            host.Child = fallback;
            warning.Text = unconfirmed
                ? Tr("编辑器中断。下方是最后收到的正文，末尾输入可能缺失。请先核对或导出副本，确认后再同步或关闭。", "Editor stopped. The latest input may be missing. Review or export the recovered text before confirming it for sync or close.")
                : Tr("WebView2 不可用，使用 Markdown 源码", "WebView2 unavailable. Editing Markdown source.");
            warning.Visibility = retry.Visibility = Visibility.Visible;
            rescue.Visibility = accept.Visibility = unconfirmed ? Visibility.Visible : Visibility.Collapsed;
            UpdateChrome();
        }
        var save = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(450) };
        void Flush()
        {
            save.Stop(); if (!dirty) return;
            var text = note["text"]!.GetValue<string>();
            if (text.Length >= 65536) count = new System.Globalization.StringInfo(text).LengthInTextElements;
            state = "保存失败";
            if (Encoding.UTF8.GetByteCount(text) > 2097152) throw new InvalidOperationException("便签超过 2 MiB，请缩短后保存");
            Vault.Save(workspace); dirty = false; state = "已保存"; status.Text = ""; UpdateChrome();
            Dispatcher.InvokeAsync(() => RefreshSavedNote(note), DispatcherPriority.Background);
        }
        void Changed(string value)
        {
            if (disposed || value == note["text"]!.GetValue<string>()) return;
            note["text"] = value;
            references = value.Contains("attachment://", StringComparison.Ordinal) ? References(note) : [];
            Vault.ImagePins[id].UnionWith(references);
            note["revision"] = NewId(); note["modified"] = AppleTime();
            if (value.Length < 65536) count = new System.Globalization.StringInfo(value).LengthInTextElements;
            dirty = true; state = "正在保存"; status.Text = ""; UpdateContextStatus(); save.Stop(); save.Start();
        }
        save.Tick += (_, _) => { try { Flush(); } catch (Exception ex) { status.Text = Localization.Translate(ex.Message); UpdateChrome(); } };
        async Task Snapshot(bool saveToDisk = true)
        {
            if (disposed) return;
            if (unconfirmed && saveToDisk) throw new InvalidOperationException(warning.Text);
            if (started && web is { } current)
            {
                var revision = note["revision"]!.ToString();
                string value;
                try
                {
                    var raw = await current.ExecuteScriptAsync("window.notes.snapshot()").WaitAsync(TimeSpan.FromSeconds(5));
                    if (disposed) return;
                    if (current != web) throw new InvalidOperationException();
                    using var result = JsonDocument.Parse(raw);
                    value = result.RootElement.GetProperty("text").GetString() ?? throw new InvalidDataException();
                    notePositions[id] = result.RootElement.GetProperty("position").Deserialize<double[]>()!;
                }
                catch
                {
                    if (disposed) return;
                    Recover(current);
                    throw new InvalidOperationException(Tr("无法读取编辑器，请先核对恢复的正文。", "Cannot read the editor. Review the recovered text first."));
                }
                if (note["revision"]!.ToString() == revision) Changed(value);
                else if (value != note["text"]!.ToString()) throw new InvalidOperationException(Tr("便签正在编辑，请重试", "Note changed during save. Try again."));
            }
            if (saveToDisk) Flush();
        }
        noteSnapshots[id] = Snapshot;
        async void ConfigureEditor()
        {
            if (disposed) return;
            var paper = EditorPaper;
            host.Background = new System.Windows.Media.SolidColorBrush(
                System.Windows.Media.Color.FromRgb(paper.R, paper.G, paper.B));
            if (web != null) web.DefaultBackgroundColor = paper;
            retry.Content = Tr("重试");
            rename.ToolTip = Tr("重命名");
            more.ToolTip = Tr("更多操作", "More actions");
            System.Windows.Automation.AutomationProperties.SetName(more, (string)more.ToolTip);
            saveAction.Header = Tr("保存"); export.Header = Tr("导出 Markdown…");
            foreach (var button in modes)
            {
                bool active = (string)button.Tag == workspace.EditorMode;
                button.Content = Tr((string)button.Tag == "live" ? "实时预览" : "源码");
                button.SetResourceReference(Button.BackgroundProperty, active ? "ControlBorder" : "Sidebar");
                button.SetResourceReference(Button.ForegroundProperty, active ? "Accent" : "Secondary");
                button.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
            }
            rescue.Content = Tr("另存恢复正文…", "Save recovered text…");
            accept.Content = Tr("使用恢复的正文", "Use recovered text");
            if (!started || web == null) return;
            try { await web.ExecuteScriptAsync("notes.configure(" + JsonSerializer.Serialize(Options()) + ")"); }
            catch (Exception ex) { if (!disposed) status.Text = Localization.Translate(ex.Message); }
        }
        PreferencesChanged += ConfigureEditor;
        toolTabs[id] = AddToolTab(note["title"]!.ToString(), shell, () =>
        {
            Flush(); disposed = true; save.Stop(); PreferencesChanged -= ConfigureEditor;
            watchdog.Stop(); web?.Dispose(); noteTitles.Remove(toolTabs[id]); noteSummaries.Remove(toolTabs[id]); toolTabs.Remove(id); noteSnapshots.Remove(id);
            if (Vault.ImagePins.Remove(id, out var pins) && pins.Except(References(note)).Any())
            {
                try { Vault.Save(workspace); } catch (Exception ex) { Status.Text = Localization.Translate(ex.Message); }
            }
        }, "note");
        noteTitles[toolTabs[id]] = title;
        noteSummaries[toolTabs[id]] = () => NoteSummary(note, count, unconfirmed ? Tr("待核对", "Review needed") : state);
        UpdateChrome();
        object Options(bool initial = false) => new
        {
            attachmentRoot = ImageRoot,
            text = initial ? note["text"]!.GetValue<string>() : null,
            position = notePositions.GetValueOrDefault(id, new double[3]),
            mode = workspace.EditorMode,
            light = workspace.Light,
            size = Typography.Body - 15,
            font = workspace.Display.TerminalFont,
            labels = EditorLabels.ToDictionary(x => x.Key, x => x.Key == "retryImage" ? Tr(x.Value, "Image unavailable. Click to retry") : Tr(x.Value)),
            phrases = workspace.English ? new Dictionary<string, string>() : EditorPhrases.ToDictionary(x => x.Key, x => Tr(x.Value))
        };
        async Task<bool> WaitForAccess(WebView2 current)
        {
            while (locked && unlockSignal is { } signal)
            {
                watchdog.Stop();
                await signal.Task;
                if (disposed || current != web || stopped) return false;
                if (!started) watchdog.Start();
            }
            return !locked && !disposed && current == web && !stopped;
        }
        async void StartEditor()
        {
            if (disposed || web != null) return;
            retry.Visibility = Visibility.Collapsed;
            if (!unconfirmed) warning.Visibility = Visibility.Collapsed;
            var pending = spareReady;
            var current = web = spareEditor ?? NewEditor();
            spareEditor = null;
            spareReady = null;
            EditorStandby.Child = null;
            var previousFocus = System.Windows.Input.Keyboard.FocusedElement;
            current.DefaultBackgroundColor = EditorPaper;
            current.IsEnabled = false;
            host.Child = current;
            watchdog.Start();
            try
            {
                await (pending ?? PrepareEditor(current));
                if (disposed || web != current) return;
                var browser = current.CoreWebView2;
                browser.ProcessFailed += (_, e) =>
                {
                    if (e.ProcessFailedKind is CoreWebView2ProcessFailedKind.BrowserProcessExited or CoreWebView2ProcessFailedKind.RenderProcessExited)
                        Recover(current);
                };

                // Mapped editor assets are served by WebView2 itself. Use a separate,
                // unmapped origin for encrypted attachments and never fall through to DNS.
                browser.AddWebResourceRequestedFilter(ImageRoot + "*", CoreWebView2WebResourceContext.All);
                var environment = browser.Environment;
                browser.WebResourceRequested += async (_, e) =>
                {
                    e.Response = environment.CreateWebResourceResponse(new MemoryStream(), 404, "Not Found", "Cache-Control: no-store");
                    if (disposed || current != web || locked) return;
                    using var deferral = e.GetDeferral();
                    try
                    {
                        var url = e.Request.Uri;
                        if (!url.StartsWith(ImageRoot, StringComparison.Ordinal) || e.Request.Method != "GET" ||
                            e.ResourceContext != CoreWebView2WebResourceContext.Image) throw new InvalidDataException();
                        string key = url[ImageRoot.Length..];
                        if (!Regex.IsMatch(key, @"\A[a-f0-9]{64}\z") ||
                            (!references.Contains(key) && !inserted.Contains(key))) throw new InvalidDataException();
                        var data = await ImageBytes(key);
                        if (disposed || current != web || locked) return;
                        e.Response = environment.CreateWebResourceResponse(new MemoryStream(data, false), 200, "OK",
                            "Content-Type: " + ImageType(data) + "\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff");
                    }
                    catch
                    {
                        // Keep the default local failure response. The editor offers an inline retry.
                    }
                };
                browser.WebMessageReceived += async (_, e) =>
                {
                    if (disposed || web != current || e.Source != EditorPage) return;
                    try
                    {
                        using var doc = JsonDocument.Parse(e.WebMessageAsJson);
                        var value = doc.RootElement.GetProperty("value");
                        switch (doc.RootElement.GetProperty("type").GetString())
                        {
                            case "failed": Recover(current); return;
                            case "started":
                                if (!await WaitForAccess(current)) return;
                                watchdog.Stop(); started = true;
                                current.Visibility = Visibility.Visible;
                                current.IsEnabled = true;
                                // Do not steal focus from a search field or another tab during a slow open.
                                bool focus = shell.IsVisible && IsActive &&
                                    System.Windows.Input.Keyboard.FocusedElement == previousFocus;
                                previousFocus = null;
                                if (focus) current.Focus();
                                browser.PostWebMessageAsJson(focus ? "true" : "false");
                                WarmEditor();
                                foreach (var button in modes) button.IsEnabled = true;
                                break;
                            case "position": if (value.GetArrayLength() == 3) notePositions[id] = value.Deserialize<double[]>()!; break;
                            case "edit": Changed(value.GetString()!); break;
                            case "copy": Clipboard.SetText(value.GetString()!); break;
                            case "save": Flush(); break;
                            case "pickImage":
                            case "image":
                                byte[] bytes;
                                if (value.ValueKind == JsonValueKind.String) bytes = value.GetBytesFromBase64();
                                else
                                {
                                    var picker = new Microsoft.Win32.OpenFileDialog { Filter = Tr("图片") + "|*.png;*.jpg;*.jpeg;*.gif;*.webp" };
                                    if (picker.ShowDialog(this) != true) return;
                                    if (new FileInfo(picker.FileName).Length > 16777216) throw new InvalidDataException("图片超过 16 MiB");
                                    bytes = File.ReadAllBytes(picker.FileName);
                                }
                                var imageId = StoreImage(bytes); inserted.Add(imageId); Vault.ImagePins[id].Add(imageId);
                                await browser.ExecuteScriptAsync($"notes.image('{imageId}')"); break;
                            case "link":
                                if (Uri.TryCreate(value.GetString(), UriKind.Absolute, out var uri) && uri.Scheme is "https" or "http" && MessageBox.Show(this, uri.AbsoluteUri, Tr("打开网页？"), MessageBoxButton.YesNo) == MessageBoxResult.Yes)
                                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
                                break;
                            case "imageError": case "tableError": status.Text = Tr("插入失败，请检查内容", "Cannot insert this content"); break;
                        }
                    }
                    catch (Exception ex)
                    {
                        if (disposed || web != current) return;
                        if (!started) Recover(current);
                        else status.Text = Localization.Translate(ex.Message);
                    }
                };
                // Pass data directly; do not compile a script containing the entire document.
                var options = Options(initial: true);
                var json = note["text"]!.GetValue<string>().Length >= 32768
                    ? await Task.Run(() => JsonSerializer.Serialize(options))
                    : JsonSerializer.Serialize(options);
                if (await WaitForAccess(current)) browser.PostWebMessageAsJson(json);
            }
            catch { Recover(current); }
        }
        foreach (string mode in new[] { "live", "source" })
        {
            string label = mode == "live" ? "实时预览" : "源码";
            var button = ButtonFor(switcher, label, () => { workspace.EditorMode = mode; ConfigureEditor(); });
            button.Padding = new Thickness(12, 4, 12, 4); button.Margin = new Thickness(0);
            button.Tag = mode; button.IsEnabled = false; modes.Add(button);
        }
        async void SaveNow()
        {
            try { await Snapshot(); } catch (Exception ex) { status.Text = Localization.Translate(ex.Message); }
        }
        saveAction.Click += (_, _) => SaveNow();
        shell.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == System.Windows.Input.Key.S && System.Windows.Input.Keyboard.Modifiers == System.Windows.Input.ModifierKeys.Control)
            { e.Handled = true; SaveNow(); }
        };
        ConfigureEditor();
        watchdog.Tick += (_, _) => { if (!locked && !started && web != null) Recover(web); };
        retry.Click += (_, _) => { if (!locked) StartEditor(); };
        StartEditor();
    }
    private static readonly Dictionary<string, string> EditorLabels = new() { ["retryImage"] = "图片读取失败，点击重试", ["image"] = "图片", ["load"] = "加载网络图片", ["copy"] = "复制", ["copied"] = "已复制", ["placeholder"] = "开始编写 Markdown…", ["undo"] = "撤销", ["redo"] = "重做", ["clear"] = "清除格式", ["more"] = "更多操作", ["outline"] = "文档大纲", ["closeOutline"] = "关闭大纲", ["noHeadings"] = "本文档没有标题", ["heading"] = "标题", ["paragraph"] = "正文", ["bold"] = "粗体", ["italic"] = "斜体", ["strike"] = "删除线", ["inline"] = "行内代码", ["list"] = "无序列表", ["ordered"] = "有序列表", ["task"] = "任务列表", ["pickImage"] = "插入图片", ["table"] = "插入表格", ["align"] = "对齐表格", ["quote"] = "引用", ["code"] = "代码块", ["rule"] = "分隔线", ["find"] = "查找和替换", ["save"] = "保存", ["select"] = "选择整张表格", ["row"] = "选择整行", ["col"] = "选择整列", ["addRow"] = "下方插入行", ["addCol"] = "右侧插入列", ["delRow"] = "删除当前行", ["delCol"] = "删除当前列", ["fit"] = "适应页面宽度", ["remove"] = "删除表格", ["link"] = "链接" };
    private static readonly Dictionary<string, string> EditorPhrases = new() { ["Find"] = "查找", ["Replace"] = "替换", ["next"] = "下一个", ["previous"] = "上一个", ["all"] = "全部", ["match case"] = "区分大小写", ["regexp"] = "正则表达式", ["by word"] = "全字匹配", ["replace"] = "替换", ["replace all"] = "全部替换", ["close"] = "关闭", ["Go to line"] = "转到行" };
}
