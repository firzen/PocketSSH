using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace PocketSSH;

public partial class MainWindow
{
    private void OpenSync(object sender, RoutedEventArgs e) => Preferences(2);

    private FrameworkElement SyncPage(SettingsWindow dialog, CancellationTokenSource cancel)
    {
        var cancellation = cancel.Token;
        string Label(string zh, string en) => Tr(zh, en);
        var body = new StackPanel();
        var security = new StackPanel();
        var lockPanel = new Expander { Header = Label("加密与自动解锁", "Encryption and automatic unlock"), Content = security, IsExpanded = true };
        body.Children.Add(SettingsWindow.PanelFor(lockPanel));
        var remember = new CheckBox { Content = Tr("在本机保存密码，自动解锁"), IsChecked = Vault.Remembered, Margin = new Thickness(0, 8, 0, 6) };
        remember.SetResourceReference(ForegroundProperty, "Primary");
        security.Children.Add(remember);
        remember.Click += (_, _) =>
        {
            bool old = Vault.Remembered;
            try
            {
                if (locked || (remember.IsChecked == true && !UnlockWorkspace())) return;
                Vault.Remembered = remember.IsChecked == true;
                Vault.Save(workspace);
            }
            catch (Exception ex) { Vault.Remembered = old; MessageBox.Show(dialog, Tr(ex.Message)); }
            finally { remember.IsChecked = Vault.Remembered; }
        };
        var line = new DockPanel();
        var minutes = new TextBox { Text = workspace.LockMinutes.ToString(), Width = 74 };
        var caption = Tr("自动锁定（分钟，0 表示关闭）");
        AutomationProperties.SetName(minutes, caption);
        line.Children.Add(new System.Windows.Controls.Label { Content = caption, Target = minutes, VerticalAlignment = VerticalAlignment.Center });
        var apply = ButtonFor(line, Tr("应用", "Apply"), () =>
        {
            if (!int.TryParse(minutes.Text, out int n) || n < 0 || n > 525600) { minutes.Focus(); throw new InvalidOperationException(Tr("请输入有效分钟数")); }
            var old = workspace.LockMinutes; workspace.LockMinutes = n;
            try { Vault.Save(workspace); } catch { workspace.LockMinutes = old; throw; }
        });
        DockPanel.SetDock(apply, Dock.Right);
        minutes.HorizontalAlignment = HorizontalAlignment.Right;
        line.Children.Add(minutes); security.Children.Add(line);
        var change = ButtonFor(security, "更改解锁密码", () => { dialog.Close(); UnlockWorkspace(true); });
        change.HorizontalAlignment = HorizontalAlignment.Left;
        security.Children.Add(SettingsWindow.Caption(Label("本机与云端共用；更换密码需成功同步或确认重建云端。", "Local and cloud data share one password. Sync or confirm a cloud rebuild to change it.")));
        var storage = new StackPanel();
        body.Children.Add(SettingsWindow.Caption(Label("工作区自动同步所有分组、SSH、数据库连接和便签。", "Sync groups, SSH hosts, databases, notes and authenticators.")));
        body.Children.Add(SettingsWindow.PanelFor(storage));
        var draft = dialog.ReadSyncDraft?.Invoke() ?? workspace.Sync.DeepClone().AsObject();
        bool s3Selected = draft["provider"]?.ToString() != "drive";
        var providers = new System.Windows.Controls.Primitives.UniformGrid { Columns = 2, Margin = new Thickness(0, 0, 0, 8) };
        storage.Children.Add(providers);
        var s3Button = new Button { Content = "S3 / R2" };
        var driveButton = new Button { Content = "OneDrive" };
        providers.Children.Add(s3Button); providers.Children.Add(driveButton);
        var form = new StackPanel();
        storage.Children.Add(form);
        var config = draft["s3"] as JsonObject ?? new JsonObject();
        var title = new DockPanel();
        var preset = new Button { Content = Tr("使用 Cloudflare R2", "Use Cloudflare R2") };
        DockPanel.SetDock(preset, Dock.Right); title.Children.Add(preset);
        title.Children.Add(new TextBlock { Text = Label("加密同步", "Encrypted sync"), FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center }.WithSize("TitleSize"));
        form.Children.Add(title);
        var help = SettingsWindow.Caption(Label("R2 / 七牛 / S3 · 使用包含 Bucket 的 HTTPS API 地址", "R2 / Qiniu / S3 · Enter an HTTPS endpoint including the bucket."));
        form.Children.Add(help);
        TextBox Input(StackPanel panel, string title, string key, string fallback = "") => Field(panel, title, new TextBox { Text = config[key]?.ToString() ?? fallback });
        var endpoint = Input(form, Label("S3 服务地址", "S3 endpoint"), "endpoint");
        var pair = new System.Windows.Controls.Primitives.UniformGrid { Columns = 2 };
        form.Children.Add(pair);
        var left = new StackPanel { Margin = new Thickness(0, 0, 6, 0) };
        var right = new StackPanel { Margin = new Thickness(6, 0, 0, 0) };
        pair.Children.Add(left); pair.Children.Add(right);
        var region = Input(left, "Region", "region", "auto");
        var prefix = Input(right, Label("目录前缀", "Prefix"), "prefix", "PocketSSH");
        TerminalCredential Protected(string title, string key)
        {
            form.Children.Add(new System.Windows.Controls.Label { Content = title });
            var value = new TerminalCredential(dialog, title, config[key]?.ToString() ?? "");
            form.Children.Add(value); return value;
        }
        var access = Protected("Access Key ID", "accessKey");
        var secret = Protected("Secret Access Key", "secretKey");
        var advanced = new StackPanel();
        var bucket = Input(advanced, Label("Bucket（无法识别地址时填写，路径式访问）", "Bucket for path-style access if not detected"), "bucket");
        form.Children.Add(new Expander { Header = Label("高级设置", "Advanced settings"), Content = advanced, IsExpanded = bucket.Text.Length > 0 });
        preset.Click += (_, _) =>
        {
            region.Text = "auto";
            help.Text = Label("R2 地址：https://<账户 ID>.r2.cloudflarestorage.com/<桶名>。使用仅限该私有桶的对象读写密钥。", "Use https://<account ID>.r2.cloudflarestorage.com/<bucket> and a key restricted to object read/write on this private bucket.");
            endpoint.Focus(); endpoint.SelectAll();
        };
        var signIn = new Button { Content = draft["tokens"] == null ? Label("登录 OneDrive", "Sign in to OneDrive") : Label("切换 OneDrive 账号", "Switch OneDrive account") };
        storage.Children.Add(signIn);
        void ChangeProvider(bool s3)
        {
            s3Selected = s3;
            form.Visibility = s3 ? Visibility.Visible : Visibility.Collapsed;
            signIn.Visibility = s3 ? Visibility.Collapsed : Visibility.Visible;
            foreach (var button in new[] { s3Button, driveButton })
            {
                bool active = button == s3Button ? s3 : !s3;
                button.SetResourceReference(BackgroundProperty, active ? "Tint" : "Action");
                button.SetResourceReference(ForegroundProperty, active ? "Accent" : "Primary");
                AutomationProperties.SetItemStatus(button, active ? Tr("已选择", "Selected") : "");
            }
        }
        ChangeProvider(s3Selected);
        s3Button.Click += (_, _) => ChangeProvider(true);
        driveButton.Click += (_, _) => ChangeProvider(false);
        var automatic = new CheckBox
        {
            Content = Label("启动、修改、退出时及每 5 分钟自动同步", "Sync on startup, changes, exit and every 5 minutes"),
            IsChecked = draft["automatic"]?.GetValue<bool>() == true,
            Margin = new Thickness(0, 10, 0, 8)
        };
        automatic.SetResourceReference(ForegroundProperty, "Primary");
        body.Children.Add(automatic);
        body.Children.Add(new TextBlock { Text = Label("同步使用本机解锁密码。请确保各设备使用相同密码。", "Sync uses your local unlock password. Use the same password on all devices."), TextWrapping = TextWrapping.Wrap });
        var result = new TextBlock { Text = draft["last"] == null ? Label("尚未同步", "Never synced") : Label("上次同步 · ", "Last sync · ") + draft["last"], TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 8, 0, 12) };
        body.Children.Add(result);
        var actions = new WrapPanel();
        body.Children.Add(actions);
        bool busy = false;
        async Task Run(Func<Task> action)
        {
            if (busy) return;
            busy = true;
            dialog.Busy = true; body.IsEnabled = false;
            result.Text = Label("正在处理…", "Working…");
            try { await action(); }
            catch (OperationCanceledException) { result.Text = Label("登录已取消或超时", "Sign-in cancelled or timed out"); }
            catch (Exception ex) { result.Text = Localization.Translate(ex.Message); }
            finally { dialog.Busy = false; busy = false; body.IsEnabled = true; if (dialog.IsVisible) result.BringIntoView(); }
        }
        signIn.Click += async (_, _) => await Run(async () =>
        {
            var tokens = await SyncLogin.Authorize(cancellation);
            cancellation.ThrowIfCancellationRequested();
            draft["tokens"] = tokens;
            draft.Remove("target");
            signIn.Content = Label("切换 OneDrive 账号", "Switch OneDrive account");
            result.Text = Label("登录成功，请同步以保存账号", "Signed in. Sync to save this account.");
        });
        void UpdateDraft(bool s3, bool preserveInputs = false)
        {
            draft["provider"] = s3 ? "s3" : "drive";
            draft["automatic"] = automatic.IsChecked == true;
            if (s3 || preserveInputs) draft["s3"] = new JsonObject
            {
                ["endpoint"] = endpoint.Text.Trim(),
                ["region"] = region.Text.Trim(),
                ["prefix"] = prefix.Text.Trim(),
                ["bucket"] = bucket.Text.Trim(),
                ["accessKey"] = access.Value.Trim(),
                ["secretKey"] = secret.Value
            };
        }
        dialog.ReadSyncDraft = () =>
        {
            UpdateDraft(s3Selected, true);
            var fields = draft.DeepClone().AsObject();
            access.Value = secret.Value = "";
            return fields;
        };
        async Task Sync(bool test, bool rebuild)
        {
            bool s3 = s3Selected;
            UpdateDraft(s3);
            var transport = await Transport(draft);
            transport["op"] = s3 ? "s3_test" : "onedrive_test";
            var check = await SendCloud(transport);
            cancellation.ThrowIfCancellationRequested();
            if (!s3) draft["target"] = check["target"]!.ToString();
            if (test) { result.Text = check["count"]!.ToString() == "0" ? Label("连接成功，未发现 V4 工作区", "Connected. No V4 workspace found.") : Label("连接成功，已找到 V4 工作区", "Connected. V4 workspace found."); return; }
            var previous = workspace.Sync;
            // Keep deletion receipts and baselines from the latest successful merge.
            var settings = previous.DeepClone().AsObject();
            foreach (var key in new[] { "provider", "automatic", "tokens", "target" }) settings[key] = draft[key]?.DeepClone();
            if (s3) settings["s3"] = draft["s3"]!.DeepClone();
            result.Text = await Synchronize(rebuild, settings);
            draft = workspace.Sync.DeepClone().AsObject();
        }
        void Add(string title, Func<Task> action, bool primary = false)
        {
            var button = new Button { Content = title, FontWeight = primary ? FontWeights.SemiBold : FontWeights.Normal };
            if (primary) { button.SetResourceReference(BackgroundProperty, "Accent"); button.SetResourceReference(ForegroundProperty, "WorkspaceBackground"); }
            button.Click += async (_, _) => await Run(action);
            actions.Children.Add(button);
        }
        Add(Label("测试连接", "Test connection"), () => Sync(true, false));
        Add(Label("保存并同步", "Save and sync"), () => Sync(false, false), true);
        Add(Label("用本机重建云端", "Rebuild from local data"), async () =>
        {
            if (MessageBox.Show(dialog, Label("将用本机全部项目替换云端工作区，云端独有资料将丢失。确认已备份并继续？", "Replace the cloud workspace with local projects? Cloud-only data will be lost. Continue after backing up?"), Label("重建云端", "Rebuild cloud workspace"), MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes)
                await Sync(false, true);
            else result.Text = Label("已取消重建", "Rebuild cancelled");
        });
        Add(Label("断开同步", "Disconnect"), () =>
        {
            if (MessageBox.Show(dialog, Label("断开同步并从本机移除同步凭据？云端资料将保留。", "Disconnect and remove sync credentials from this device? Cloud data will remain."), Tr("断开同步", "Disconnect"), MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return Task.CompletedTask;
            var previous = workspace.Sync;
            var cleared = previous.DeepClone().AsObject();
            foreach (var key in new[] { "provider", "tokens", "target", "s3", "automatic", "last" }) cleared.Remove(key);
            workspace.Sync = cleared;
            try { Vault.Save(workspace); } catch { workspace.Sync = previous; throw; }
            HideSyncBanner(dialog, new RoutedEventArgs());
            dialog.Close();
            return Task.CompletedTask;
        });
        return body;
    }
}
