using System.Text;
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
        var securityTitle = new StackPanel { Orientation = Orientation.Horizontal };
        var lockIcon = Ui.Icon("lock", 14);
        lockIcon.Margin = new Thickness(0, 0, 8, 0);
        securityTitle.Children.Add(lockIcon);
        securityTitle.Children.Add(new TextBlock { Text = Label("加密与自动解锁", "Encryption and automatic unlock"), FontWeight = FontWeights.SemiBold });
        var lockPanel = new Expander { Header = securityTitle, Content = security, IsExpanded = true };
        lockPanel.SetResourceReference(StyleProperty, "SyncDisclosure");
        AutomationProperties.SetName(lockPanel, Label("加密与自动解锁", "Encryption and automatic unlock"));
        body.Children.Add(SettingsWindow.PanelFor(lockPanel));
        PasswordBox PasswordRow(string caption)
        {
            var row = new DockPanel { Margin = new Thickness(0, 6, 0, 0) };
            var box = new PasswordBox { Padding = new Thickness(8, 2, 8, 2) };
            AutomationProperties.SetName(box, caption);
            row.Children.Add(new Label
            {
                Content = new TextBlock { Text = caption, TextWrapping = TextWrapping.Wrap },
                Target = box, Width = 126, VerticalAlignment = VerticalAlignment.Center, Padding = new Thickness(0, 0, 8, 0)
            });
            row.Children.Add(box);
            security.Children.Add(row);
            return box;
        }
        var newPassword = PasswordRow(Label("全局加密密码", "Workspace encryption password"));
        var confirmation = PasswordRow(Label("确认密码", "Confirm password"));
        dialog.Closed += (_, _) => { newPassword.Clear(); confirmation.Clear(); };
        var rememberLabel = Tr("在本机保存密码，自动解锁");
        var remember = new CheckBox
        {
            Content = new TextBlock { Text = rememberLabel, TextWrapping = TextWrapping.Wrap },
            IsChecked = Vault.Remembered, Margin = new Thickness(0, 8, 0, 6)
        };
        AutomationProperties.SetName(remember, rememberLabel);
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
        var change = new Button { Content = Tr("更改解锁密码"), HorizontalAlignment = HorizontalAlignment.Left, Visibility = Visibility.Collapsed };
        security.Children.Add(change);
        void UpdatePasswordAction(object sender, RoutedEventArgs e)
        {
            using var newValue = newPassword.SecurePassword;
            using var confirmedValue = confirmation.SecurePassword;
            change.Visibility = newValue.Length > 0 || confirmedValue.Length > 0
                ? Visibility.Visible : Visibility.Collapsed;
        }
        newPassword.PasswordChanged += UpdatePasswordAction;
        confirmation.PasswordChanged += UpdatePasswordAction;
        security.Children.Add(SettingsWindow.Caption(Label("留空使用当前加密密码。更换密码需要验证，并可能需要先同步。", "Leave blank to use the current password. Changing it requires verification and may require syncing first.")));
        var storage = new StackPanel();
        body.Children.Add(SettingsWindow.Caption(Label("工作区自动同步所有分组、SSH、数据库连接和便签。", "Sync groups, SSH hosts, databases, notes and authenticators.")));
        var draft = dialog.ReadSyncDraft?.Invoke() ?? workspace.Sync.DeepClone().AsObject();
        bool s3Selected = draft["provider"]?.ToString() != "drive";
        var providers = new System.Windows.Controls.Primitives.UniformGrid { Columns = 2 };
        var providerBar = new Border { Child = providers, CornerRadius = new CornerRadius(7), Padding = new Thickness(2), Margin = new Thickness(0, 0, 0, 10) };
        providerBar.SetResourceReference(BackgroundProperty, "Action");
        body.Children.Add(providerBar);
        body.Children.Add(SettingsWindow.PanelFor(storage));
        var s3Button = new Button { Content = "S3 / R2", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(0) };
        var driveButton = new Button { Content = "OneDrive", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(0) };
        providers.Children.Add(s3Button); providers.Children.Add(driveButton);
        var form = new StackPanel();
        storage.Children.Add(form);
        var config = draft["s3"] as JsonObject ?? new JsonObject();
        var title = new DockPanel();
        var preset = new Button { Content = Tr("使用 Cloudflare R2", "Use Cloudflare R2"), Padding = new Thickness(8, 3, 8, 3), Margin = new Thickness(0) };
        DockPanel.SetDock(preset, Dock.Right); title.Children.Add(preset);
        var syncHeading = new DockPanel();
        var syncIcon = Ui.Icon("sync", 18);
        syncIcon.Margin = new Thickness(0, 0, 8, 0);
        syncHeading.Children.Add(syncIcon);
        syncHeading.Children.Add(new TextBlock { Text = Label("加密同步", "Encrypted sync"), FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center }.WithSize("TitleSize"));
        title.Children.Add(syncHeading);
        form.Children.Add(title);
        var help = SettingsWindow.Caption(Label("R2 / 七牛 / S3 · 使用包含 Bucket 的 HTTPS API 地址", "R2 / Qiniu / S3 · Enter an HTTPS endpoint including the bucket."));
        form.Children.Add(help);
        void AddField(Panel panel, string caption, FrameworkElement control, double labelWidth = 122)
        {
            var row = new DockPanel { Margin = new Thickness(0, 0, 0, 7) };
            var label = new Label
            {
                Content = new TextBlock { Text = caption, TextWrapping = TextWrapping.Wrap },
                Target = control as Control,
                Width = labelWidth,
                Padding = new Thickness(0, 0, 8, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            row.Children.Add(label);
            row.Children.Add(control);
            AutomationProperties.SetName(control, caption);
            panel.Children.Add(row);
        }
        TextBox Input(Panel panel, string caption, string key, string fallback = "", double labelWidth = 122)
        {
            var input = new TextBox
            {
                Text = config[key]?.ToString() ?? fallback,
                Padding = new Thickness(7, 2, 7, 2),
                VerticalContentAlignment = VerticalAlignment.Center
            };
            AddField(panel, caption, input, labelWidth);
            return input;
        }
        var endpoint = Input(form, Label("S3 服务地址", "S3 endpoint"), "endpoint");
        var pair = new System.Windows.Controls.Primitives.UniformGrid { Columns = 2 };
        form.Children.Add(pair);
        var left = new StackPanel { Margin = new Thickness(0, 0, 6, 0) };
        var right = new StackPanel { Margin = new Thickness(6, 0, 0, 0) };
        pair.Children.Add(left); pair.Children.Add(right);
        pair.SizeChanged += (_, e) =>
        {
            pair.Columns = e.NewSize.Width >= Math.Max(388, Typography.Body * 24) ? 2 : 1;
            left.Margin = pair.Columns == 2 ? new Thickness(0, 0, 6, 0) : new Thickness(0);
            right.Margin = pair.Columns == 2 ? new Thickness(6, 0, 0, 0) : new Thickness(0);
        };
        var region = Input(left, "Region", "region", "auto");
        var prefix = Input(right, Label("目录前缀", "Prefix"), "prefix", "PocketSSH", 82);
        TerminalCredential Protected(string caption, string key)
        {
            var value = new TerminalCredential(dialog, caption, config[key]?.ToString() ?? "");
            AddField(form, caption, value);
            return value;
        }
        var access = Protected("Access Key", "accessKey");
        var secret = Protected("Secret Key", "secretKey");
        var advanced = new StackPanel();
        var bucket = Input(advanced, "Bucket", "bucket");
        advanced.Children.Add(SettingsWindow.Caption(Label("无法识别服务地址里的 Bucket 时填写，使用路径式访问。", "Set a bucket for path-style access if the endpoint does not identify it.")));
        var advancedPanel = new Expander { Header = Label("高级设置", "Advanced settings"), Content = advanced, IsExpanded = bucket.Text.Length > 0 };
        advancedPanel.SetResourceReference(StyleProperty, "SyncDisclosure");
        AutomationProperties.SetName(advancedPanel, (string)advancedPanel.Header);
        form.Children.Add(advancedPanel);
        preset.Click += (_, _) =>
        {
            region.Text = "auto";
            help.Text = Label("R2 地址：https://<账户 ID>.r2.cloudflarestorage.com/<桶名>。使用仅限该私有桶的对象读写密钥。", "Use https://<account ID>.r2.cloudflarestorage.com/<bucket> and a key restricted to object read/write on this private bucket.");
            endpoint.Focus(); endpoint.SelectAll();
        };
        var drive = new StackPanel();
        storage.Children.Add(drive);
        var accountHeader = new DockPanel { Margin = new Thickness(0, 4, 0, 10) };
        var connectionState = new TextBlock { VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap, MaxWidth = 160, Margin = new Thickness(10, 0, 0, 0) }.WithSize("CaptionSize");
        DockPanel.SetDock(connectionState, Dock.Right);
        accountHeader.Children.Add(connectionState);
        var cloud = new Border
        {
            Width = 42, Height = 42, CornerRadius = new CornerRadius(10), Margin = new Thickness(0, 0, 12, 0),
            VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock { Text = "\uE753", FontFamily = new System.Windows.Media.FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 22,
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
        };
        cloud.SetResourceReference(BackgroundProperty, "Tint");
        ((TextBlock)cloud.Child).SetResourceReference(ForegroundProperty, "Accent");
        accountHeader.Children.Add(cloud);
        var account = new StackPanel();
        account.Children.Add(new TextBlock { Text = "OneDrive", FontWeight = FontWeights.SemiBold }.WithSize("TitleSize"));
        var accountType = new TextBlock { Text = Label("Microsoft 个人账户", "Personal Microsoft account"), TextWrapping = TextWrapping.Wrap }.WithSize("CaptionSize");
        accountType.SetResourceReference(ForegroundProperty, "Secondary");
        account.Children.Add(accountType);
        accountHeader.Children.Add(account);
        drive.Children.Add(accountHeader);
        var signIn = new Button { Padding = new Thickness(10, 4, 10, 4) };
        var disconnect = new Button { Content = Label("断开", "Disconnect"), Padding = new Thickness(10, 4, 10, 4) };
        var driveHelp = SettingsWindow.Caption(Label("登录后，加密资料将同步到 PocketSSH 应用目录。", "Sign in to sync encrypted data to the PocketSSH app folder."));
        drive.Children.Add(driveHelp);
        var accountActions = new WrapPanel();
        accountActions.Children.Add(signIn);
        accountActions.Children.Add(disconnect);
        var actions = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        var rebuildOffer = new Button { Content = Label("用本机资料重建", "Rebuild from local data"), Visibility = Visibility.Collapsed, HorizontalAlignment = HorizontalAlignment.Left };
        (string Provider, string? First, string? Second, string? Third, string? Fourth)? rebuildTarget = null;
        (string Provider, string? First, string? Second, string? Third, string? Fourth) CurrentTarget() =>
            s3Selected
                ? ("s3", endpoint.Text.Trim(), region.Text.Trim(), prefix.Text.Trim(), bucket.Text.Trim())
                : ("drive", draft["target"]?.GetValue<string>(), null, null, null);
        void ClearRebuildOffer()
        {
            rebuildTarget = null;
            rebuildOffer.Visibility = Visibility.Collapsed;
        }
        foreach (var input in new[] { endpoint, region, prefix, bucket })
            input.TextChanged += (_, _) => ClearRebuildOffer();
        void UpdateConnection()
        {
            bool authorized = draft["tokens"] != null;
            var savedTarget = workspace.Sync["target"]?.GetValue<string>();
            bool active = workspace.Sync["provider"]?.GetValue<string>() == "drive"
                && workspace.Sync["automatic"]?.GetValue<bool>() == true
                && !string.IsNullOrEmpty(savedTarget)
                && savedTarget == draft["target"]?.GetValue<string>();
            bool pending = authorized && !active;
            connectionState.Text = !authorized ? Label("未登录", "Signed out") :
                pending ? Label("已登录，待同步", "Signed in · Sync pending") : "✓  " + Label("已连接", "Connected");
            connectionState.SetResourceReference(ForegroundProperty, authorized ? "Accent" : "Secondary");
            driveHelp.Visibility = authorized ? Visibility.Collapsed : Visibility.Visible;
            disconnect.Visibility = authorized ? Visibility.Visible : Visibility.Collapsed;
            actions.Visibility = s3Selected || authorized ? Visibility.Visible : Visibility.Collapsed;
            signIn.Content = authorized ? Label("切换账号", "Switch account") : Label("登录 OneDrive", "Sign in to OneDrive");
        }
        void ChangeProvider(bool s3)
        {
            s3Selected = s3;
            form.Visibility = s3 ? Visibility.Visible : Visibility.Collapsed;
            drive.Visibility = s3 ? Visibility.Collapsed : Visibility.Visible;
            accountActions.Visibility = s3 ? Visibility.Collapsed : Visibility.Visible;
            ClearRebuildOffer();
            UpdateConnection();
            foreach (var button in new[] { s3Button, driveButton })
            {
                bool active = button == s3Button ? s3 : !s3;
                button.SetResourceReference(BackgroundProperty, active ? "Panel" : "Action");
                button.SetResourceReference(ForegroundProperty, active ? "Accent" : "Primary");
                AutomationProperties.SetItemStatus(button, active ? Tr("已选择", "Selected") : "");
            }
        }
        UpdateConnection();
        ChangeProvider(s3Selected);
        s3Button.Click += (_, _) => ChangeProvider(true);
        driveButton.Click += (_, _) => ChangeProvider(false);
        var result = new TextBlock { Text = draft["last"] == null ? Label("尚未同步", "Never synced") : Label("上次同步 · ", "Last sync · ") + draft["last"], TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 8, 0, 12) };
        AutomationProperties.SetLiveSetting(result, AutomationLiveSetting.Polite);
        void SetStatus(string text)
        {
            result.Text = text;
            if (System.Windows.Automation.Peers.UIElementAutomationPeer.FromElement(result) is { } peer)
                peer.RaiseAutomationEvent(System.Windows.Automation.Peers.AutomationEvents.LiveRegionChanged);
        }
        var progress = new ProgressBar { Height = 4, IsIndeterminate = true, Visibility = Visibility.Collapsed, Margin = new Thickness(0, 4, 0, 4) };
        storage.Children.Add(progress);
        var loginCancel = new Button { Content = Label("取消登录", "Cancel sign-in"), Visibility = Visibility.Collapsed, HorizontalAlignment = HorizontalAlignment.Left };
        storage.Children.Add(loginCancel);
        var footer = new Grid();
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition());
        footer.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        footer.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        footer.Children.Add(accountActions);
        footer.Children.Add(actions);
        footer.SizeChanged += (_, e) =>
        {
            bool stacked = e.NewSize.Width < Typography.Body * 30;
            Grid.SetRow(actions, stacked ? 1 : 0);
            Grid.SetColumn(actions, stacked ? 0 : 1);
            Grid.SetColumnSpan(actions, stacked ? 2 : 1);
        };
        Grid.SetColumn(actions, 1);
        var divider = new Border { Height = 1, Margin = new Thickness(0, 5, 0, 7) };
        divider.SetResourceReference(BackgroundProperty, "Divider");
        storage.Children.Add(divider);
        storage.Children.Add(footer);
        result.Margin = new Thickness(0, 0, 0, 6);
        result.SetResourceReference(ForegroundProperty, "Secondary");
        body.Children.Add(result);
        body.Children.Add(rebuildOffer);
        bool busy = false;
        async Task Run(Func<Task> action, string? pending = null, bool offerRebuild = false)
        {
            if (busy) return;
            busy = true;
            ClearRebuildOffer();
            dialog.Busy = true;
            lockPanel.IsEnabled = providers.IsEnabled = form.IsEnabled = drive.IsEnabled = accountActions.IsEnabled = actions.IsEnabled = false;
            progress.Visibility = Visibility.Visible;
            SetStatus(pending ?? Label("正在处理…", "Working…"));
            try { await action(); }
            catch (OperationCanceledException) { SetStatus(pending == null ? Tr("已取消") : Label("登录已取消或超时", "Sign-in cancelled or timed out")); }
            catch (Exception ex)
            {
                SetStatus(Localization.Translate(ex.Message));
                if (offerRebuild && ex is CoreFailure { RebuildSuggested: true })
                {
                    rebuildTarget = CurrentTarget();
                    rebuildOffer.Visibility = Visibility.Visible;
                }
            }
            finally
            {
                progress.Visibility = Visibility.Collapsed;
                dialog.Busy = false; busy = false;
                lockPanel.IsEnabled = providers.IsEnabled = form.IsEnabled = drive.IsEnabled = accountActions.IsEnabled = actions.IsEnabled = true;
            }
        }
        change.Click += async (_, _) => await Run(async () =>
        {
            string password = newPassword.Password;
            if (password != confirmation.Password) throw new InvalidOperationException(Tr("两次密码不一致"));
            if (password.EnumerateRunes().Count() < 6)
                throw new InvalidOperationException(Label("密码至少需要 6 个字符", "Use at least six characters"));
            if (!UnlockWorkspace()) throw new OperationCanceledException();
            await ChangePassword(password, dialog);
            newPassword.Clear();
            confirmation.Clear();
            SetStatus(Label("解锁密码已更新", "Workspace password updated"));
        });
        signIn.Click += async (_, _) => await Run(async () =>
        {
            using var login = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
            RoutedEventHandler abort = (_, _) => login.Cancel();
            loginCancel.Click += abort;
            loginCancel.Visibility = Visibility.Visible;
            try
            {
                var tokens = await SyncLogin.Authorize(login.Token, workspace.English, workspace.Traditional,
                    () => SetStatus(Label("已收到登录回调，正在验证授权…", "Verifying the Microsoft authorization…")));
                login.Token.ThrowIfCancellationRequested();
                if (string.IsNullOrWhiteSpace(tokens["refresh_token"]?.GetValue<string>()))
                    throw new InvalidOperationException(Label("OneDrive 未返回续期授权，请重新登录", "OneDrive did not grant offline access. Sign in again."));
                SetStatus(Label("正在连接 OneDrive 应用目录…", "Connecting to the OneDrive app folder…"));
                var check = await SendCloud(new JsonObject
                {
                    ["op"] = "onedrive_test",
                    ["workspaceVersion"] = 4,
                    ["access_token"] = tokens["access_token"]!.GetValue<string>()
                }).WaitAsync(login.Token);
                login.Token.ThrowIfCancellationRequested();
                draft["tokens"] = tokens;
                draft["target"] = check["target"]!.GetValue<string>();
                UpdateConnection();
                SetStatus(Label("OneDrive 已连接。选择「立即同步」以启用此账号。", "OneDrive connected. Select Sync now to activate this account."));
            }
            finally
            {
                loginCancel.Click -= abort;
                loginCancel.Visibility = Visibility.Collapsed;
            }
        }, Label("请在浏览器中完成 Microsoft 登录…", "Complete Microsoft sign-in in your browser…"));
        void UpdateDraft(bool s3, bool preserveInputs = false)
        {
            draft["provider"] = s3 ? "s3" : "drive";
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
            newPassword.Clear(); confirmation.Clear();
            return fields;
        };
        async Task Sync(bool test, bool rebuild)
        {
            if (!test && change.Visibility == Visibility.Visible)
                throw new InvalidOperationException(Label("请先确认更改解锁密码，或清空密码输入框再同步。", "Confirm the password change or clear both password fields before syncing."));
            bool s3 = s3Selected;
            UpdateDraft(s3);
            var transport = await Transport(draft);
            transport["op"] = s3 ? "s3_test" : "onedrive_test";
            var check = await SendCloud(transport);
            cancellation.ThrowIfCancellationRequested();
            if (!s3)
            {
                draft["target"] = check["target"]!.ToString();
                UpdateConnection();
            }
            if (test)
            {
                SetStatus(check["count"]!.ToString() == "0" ? Label("连接成功，未发现 V4 工作区", "Connected. No V4 workspace found.") : Label("连接成功，已找到 V4 工作区", "Connected. V4 workspace found."));
                return;
            }
            var previous = workspace.Sync;
            // Keep deletion receipts and baselines from the latest successful merge.
            var settings = previous.DeepClone().AsObject();
            settings["provider"] = draft["provider"]?.DeepClone();
            settings["automatic"] = true;
            if (!s3)
            {
                settings["tokens"] = draft["tokens"]?.DeepClone();
                settings["target"] = draft["target"]?.DeepClone();
            }
            if (s3) settings["s3"] = draft["s3"]!.DeepClone();
            SetStatus(await Synchronize(rebuild, settings));
            var pendingTokens = s3 ? draft["tokens"]?.DeepClone() : null;
            var pendingTarget = s3 ? draft["target"]?.DeepClone() : null;
            draft = workspace.Sync.DeepClone().AsObject();
            if (pendingTokens != null)
            {
                draft["tokens"] = pendingTokens;
                draft["target"] = pendingTarget;
            }
            UpdateConnection();
        }
        void Add(Panel row, string title, Func<Task> action, bool primary = false)
        {
            var button = new Button { Content = title, Padding = new Thickness(12, 4, 12, 4), FontWeight = primary ? FontWeights.SemiBold : FontWeights.Normal };
            if (primary) { button.SetResourceReference(BackgroundProperty, "Accent"); button.SetResourceReference(ForegroundProperty, "WorkspaceBackground"); }
            button.Click += async (_, _) => await Run(action, offerRebuild: primary);
            row.Children.Add(button);
        }
        Add(actions, Label("测试连接", "Test connection"), () => Sync(true, false));
        Add(actions, Label("立即同步", "Sync now"), () => Sync(false, false), true);
        rebuildOffer.Click += async (_, _) =>
        {
            var offeredTarget = rebuildTarget;
            await Run(async () =>
            {
                if (offeredTarget == null || offeredTarget.Value != CurrentTarget())
                    throw new InvalidOperationException(Label("同步目标已变更，请重新同步。", "The sync destination changed. Sync again."));

                if (MessageBox.Show(dialog, Label("将用本机全部项目替换云端工作区，云端独有资料将丢失。确认已备份并继续？", "Replace the cloud workspace with local projects? Cloud-only data will be lost. Continue after backing up?"), Label("重建云端", "Rebuild cloud workspace"), MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes)
                    await Sync(false, true);
                else SetStatus(Label("已取消重建", "Rebuild cancelled"));
            });
        };
        disconnect.Click += async (_, _) => await Run(() =>
        {
            var saved = workspace.Sync;
            if (saved["tokens"] == null || saved["target"]?.GetValue<string>() != draft["target"]?.GetValue<string>())
            {
                draft["tokens"] = saved["tokens"]?.DeepClone();
                draft["target"] = saved["target"]?.DeepClone();
                UpdateConnection();
                SetStatus(Label("已放弃本次 OneDrive 登录。", "Discarded this OneDrive sign-in."));
                return Task.CompletedTask;
            }
            if (MessageBox.Show(dialog, Label("断开 OneDrive 并从本机移除同步凭据？云端资料将保留。", "Disconnect OneDrive and remove its credentials from this device? Cloud data will remain."), Label("断开 OneDrive", "Disconnect OneDrive"), MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes)
            {
                SetStatus(Label("已取消断开", "Disconnect cancelled"));
                return Task.CompletedTask;
            }
            var previous = workspace.Sync;
            var cleared = previous.DeepClone().AsObject();
            cleared.Remove("tokens");
            cleared.Remove("target");
            if (cleared["provider"]?.GetValue<string>() == "drive")
                foreach (var key in new[] { "provider", "automatic", "last" }) cleared.Remove(key);
            workspace.Sync = cleared;
            try { Vault.Save(workspace); } catch { workspace.Sync = previous; throw; }
            draft.Remove("tokens");
            draft.Remove("target");
            UpdateConnection();
            if (previous["provider"]?.GetValue<string>() == "drive") HideSyncBanner(dialog, new RoutedEventArgs());
            SetStatus(Label("已断开，本机与云端资料保留。", "Disconnected. Local and cloud data were kept."));
            return Task.CompletedTask;
        });
        var s3Menu = new ContextMenu();
        var disconnectS3 = new MenuItem { Header = Label("断开 S3 / R2", "Disconnect S3 / R2") };
        s3Menu.Items.Add(disconnectS3);
        s3Button.ContextMenu = s3Menu;
        s3Menu.Opened += (_, _) => disconnectS3.IsEnabled = workspace.Sync["s3"] != null;
        disconnectS3.Click += async (_, _) => await Run(() =>
        {
            if (MessageBox.Show(dialog, Label("移除本机的 S3 / R2 凭据？云端资料将保留。", "Remove local S3 / R2 credentials? Cloud data will remain."),
                Label("断开 S3 / R2", "Disconnect S3 / R2"), MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes)
            {
                SetStatus(Tr("已取消"));
                return Task.CompletedTask;
            }
            var previous = workspace.Sync;
            var cleared = previous.DeepClone().AsObject();
            cleared.Remove("s3");
            if (previous["provider"]?.GetValue<string>() == "s3")
                foreach (var key in new[] { "provider", "automatic", "last" }) cleared.Remove(key);
            workspace.Sync = cleared;
            try { Vault.Save(workspace); } catch { workspace.Sync = previous; throw; }
            draft.Remove("s3");
            endpoint.Clear(); bucket.Clear(); access.Value = secret.Value = "";
            region.Text = "auto"; prefix.Text = "PocketSSH";
            if (previous["provider"]?.GetValue<string>() == "s3") HideSyncBanner(dialog, new RoutedEventArgs());
            SetStatus(Label("已断开，本机与云端资料保留。", "Disconnected. Local and cloud data were kept."));
            return Task.CompletedTask;
        });
        return body;
    }
}
