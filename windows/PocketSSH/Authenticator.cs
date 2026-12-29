using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using ZXing;
namespace PocketSSH;

public partial class MainWindow
{
    private void EditItem(JsonObject? original, bool token)
    {
        if (!token && original != null && toolTabs.ContainsKey(original["id"]!.ToString())) { EditOpenNote(original); return; }
        var list = token ? workspace.Authenticators : workspace.Notes;
        var item = original?.DeepClone().AsObject() ?? new JsonObject { ["id"] = NewId() };
        var dialog = Sheet(token ? "验证器" : original == null ? "新建便签" : "编辑便签", out var form);
        dialog.Width = token ? 540 : 460;
        form.Children.Clear();
        form.Children.Add(Ui.Heading(dialog.Title, token ? Tr("导入后请确认服务名称和账号", "Check the service and account after importing") : Tr("工作区"), token ? "auth" : "note"));
        var error = new TextBlock { TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed, Margin = new Thickness(0, 6, 0, 0) };
        error.SetResourceReference(TextBlock.ForegroundProperty, "Warning");
        void Attempt(Action action)
        {
            if (locked) return;
            error.Visibility = Visibility.Collapsed;
            try { action(); }
            catch (Exception ex) { error.Text = Tr(ex.Message); error.Visibility = Visibility.Visible; error.BringIntoView(); }
        }
        StackPanel[] Columns(int count)
        {
            var grid = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, Columns = count, Margin = new Thickness(-6, 0, -6, 0) };
            form.Children.Add(grid);
            return Enumerable.Range(0, count).Select(_ => { var cell = new StackPanel { Margin = new Thickness(6, 0, 6, 0) }; grid.Children.Add(cell); return cell; }).ToArray();
        }
        var imports = new WrapPanel { Margin = new Thickness(-3, 0, 0, 5) };
        var link = new PasswordBox { ToolTip = "otpauth://totp/…" };
        var linkRow = new DockPanel();
        if (token)
        {
            form.Children.Add(imports);
            form.Children.Add(new Label { Target = link, Content = Tr("验证器链接", "Authenticator link") + "   ·   otpauth://totp/…" });
            System.Windows.Automation.AutomationProperties.SetName(link, Tr("验证器链接", "Authenticator link"));
            form.Children.Add(linkRow);
            var divider = new Border { Height = 1, Margin = new Thickness(0, 4, 0, 8) };
            divider.SetResourceReference(Border.BackgroundProperty, "Divider"); form.Children.Add(divider);
        }
        string key = token ? "name" : "title";
        var name = Field(form, "名称", new TextBox { Text = item[key]?.ToString() ?? "" });
        var group = NoteGroupPicker(form, item["group"]?.ToString() ?? CreationGroup);
        Action validate = () => { };
        if (token)
        {
            var issuer = Field(form, "服务名称", new TextBox { Text = item["issuer"]?.ToString() ?? "" });
            var account = Field(form, "账号", new TextBox { Text = item["account"]?.ToString() ?? "" });
            var secret = new PasswordBox { Password = item["secret"]?.ToString() ?? "" };
            var keyTitle = Tr("密钥（Base32）", "Key (Base32)");
            System.Windows.Automation.AutomationProperties.SetName(secret, keyTitle);
            form.Children.Add(new Label { Content = keyTitle, Target = secret });
            var keyActions = new DockPanel();
            form.Children.Add(keyActions);
            var reveal = new Button { Content = Tr("显示密钥", "Reveal key"), Margin = new Thickness(6, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            var clear = new TextBlock { Visibility = Visibility.Collapsed, TextWrapping = TextWrapping.Wrap, FontFamily = new FontFamily("Consolas") };
            form.Children.Add(clear);
            var privacy = new DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
            void Conceal() { privacy.Stop(); clear.Text = ""; clear.Visibility = Visibility.Collapsed; reveal.Content = Tr("显示密钥", "Reveal key"); }
            privacy.Tick += (_, _) => Conceal();
            dialog.Deactivated += (_, _) => Conceal();
            dialog.IsVisibleChanged += (_, _) => { if (!dialog.IsVisible) Conceal(); };
            dialog.Closed += (_, _) => { Conceal(); secret.Clear(); link.Clear(); };
            secret.PasswordChanged += (_, _) => Conceal();
            bool Authorized()
            {
                if (clear.Visibility == Visibility.Visible) return true;
                var verify = Sheet(Tr("验证解锁密码", "Verify unlock password"), out var fields);
                verify.Owner = dialog;
                var password = Field(fields, "解锁密码", new PasswordBox());
                var error = new TextBlock { TextWrapping = TextWrapping.Wrap };
                fields.Children.Add(error);
                ButtonFor(fields, Tr("确认", "Confirm"), () =>
                {
                    if (password.Password == Vault.Password && !locked) verify.DialogResult = true;
                    else { error.Text = Tr("密码错误"); password.Clear(); password.Focus(); }
                }).IsDefault = true;
                verify.Loaded += (_, _) => password.Focus();
                return verify.ShowDialog() == true && dialog.IsActive && !locked;
            }
            var copyKey = ButtonFor(keyActions, Tr("复制密钥", "Copy key"), () => { if (Authorized()) AuthenticatorPrivacy.Copy(secret.Password); });
            copyKey.Margin = reveal.Margin = new Thickness(6, 2, 0, 8);
            copyKey.Padding = reveal.Padding = new Thickness(10, 5, 10, 5);
            DockPanel.SetDock(copyKey, Dock.Right);
            DockPanel.SetDock(reveal, Dock.Right);
            keyActions.Children.Add(reveal); keyActions.Children.Add(secret);
            reveal.Click += (_, _) => Attempt(() =>
            {
                if (clear.IsVisible) { Conceal(); return; }
                if (!Authorized()) return;
                clear.Text = secret.Password; clear.Visibility = Visibility.Visible;
                reveal.Content = Tr("隐藏", "Hide"); privacy.Stop(); privacy.Start();
            });
            var options = Columns(3);
            var algorithm = Field(options[0], "算法", new ComboBox { ItemsSource = new[] { "SHA1", "SHA256", "SHA512" }, SelectedItem = item["algorithm"]?.ToString() ?? "SHA1" });
            var digits = Field(options[1], "位数", new ComboBox { ItemsSource = new[] { "6", "7", "8" }, SelectedItem = item["digits"]?.ToString() ?? "6" });
            var period = Field(options[2], Tr("更新间隔（秒）", "Interval (seconds)"), new TextBox { Text = item["period"]?.ToString() ?? "30" });
            void Import(string uri)
            {
                var data = Core.Call(new { op = "authenticator_import", uri }).GetProperty("item");
                issuer.Text = data.GetProperty("issuer").GetString() ?? "";
                account.Text = data.GetProperty("account").GetString() ?? "";
                name.Text = issuer.Text.Length > 0 ? issuer.Text : account.Text;
                secret.Password = data.GetProperty("secret").GetString()!;
                algorithm.SelectedItem = data.GetProperty("algorithm").GetString();
                digits.SelectedItem = data.GetProperty("digits").ToString(); period.Text = data.GetProperty("period").ToString();
                link.Clear(); name.Focus(); name.SelectAll();
            }
            var parse = ButtonFor(linkRow, Tr("解析", "Parse"), () => Attempt(() => Import(link.Password.Trim())));
            parse.Margin = new Thickness(6, 2, 0, 8);
            parse.Padding = new Thickness(14, 5, 14, 5);
            DockPanel.SetDock(parse, Dock.Right); linkRow.Children.Add(link);
            parse.IsEnabled = false;
            link.PasswordChanged += (_, _) => parse.IsEnabled = link.Password.Length > 0;
            link.PreviewKeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Enter) { e.Handled = true; if (parse.IsEnabled) Attempt(() => Import(link.Password.Trim())); } };
            ButtonFor(imports, Tr("识别屏幕选区", "Scan screen region"), () => Attempt(() =>
            {
                if (AuthenticatorPrivacy.SelectRegion(dialog) is string uri && !locked) Import(uri);
            }));
            ButtonFor(imports, Tr("导入二维码图片", "Import QR image"), () => Attempt(() =>
            {
                var picker = new Microsoft.Win32.OpenFileDialog { Filter = Tr("图片", "Images") + "|*.png;*.jpg;*.jpeg;*.bmp;*.tiff;*.tif;*.heic" };
                if (picker.ShowDialog(dialog) != true || locked) return;
                using var stream = System.IO.File.OpenRead(picker.FileName);
                if (stream.Length > 32 * 1024 * 1024) throw new InvalidOperationException(Tr("二维码图片超过 32 MiB"));
                var dimensions = BitmapFrame.Create(stream, BitmapCreateOptions.DelayCreation, BitmapCacheOption.None);
                int width = dimensions.PixelWidth, height = dimensions.PixelHeight;
                stream.Position = 0;
                var bitmap = new BitmapImage();
                bitmap.BeginInit(); bitmap.CacheOption = BitmapCacheOption.OnLoad; bitmap.StreamSource = stream;
                if (Math.Max(width, height) > 4096)
                {
                    if (width >= height) bitmap.DecodePixelWidth = 4096;
                    else bitmap.DecodePixelHeight = 4096;
                }
                bitmap.EndInit();
                Import(AuthenticatorPrivacy.Decode(bitmap));
            }));
            var tip = new TextBlock { Text = Tr("密钥随现有加密工作区同步。请保持设备时间准确。", "The key syncs with your encrypted workspace. Keep your device clock accurate."), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 6, 0, 0) }.WithSize("CaptionSize");
            tip.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
            form.Children.Add(tip);
            validate = () =>
            {
                item["issuer"] = issuer.Text.Trim(); item["account"] = account.Text.Trim(); item["secret"] = secret.Password.Trim();
                item["algorithm"] = algorithm.SelectedItem?.ToString(); item["digits"] = int.TryParse(digits.SelectedItem?.ToString(), out var count) ? count : 0; item["period"] = int.TryParse(period.Text, out var seconds) ? seconds : 0;
                Core.Call(new { op = "authenticator_validate", item });
            };
        }
        form.Children.Add(error);
        var footer = NoteButtons(form, dialog);
        // Keep the actions visible even on short displays and at large text sizes.
        if (token && dialog.Content is ScrollViewer scroll)
        {
            form.Children.Remove(footer);
            form.Margin = new Thickness(24, 24, 24, 0);
            footer.Margin = new Thickness(21, 10, 21, 18);
            var layout = new DockPanel();
            dialog.Content = layout;
            DockPanel.SetDock(footer, Dock.Bottom);
            layout.Children.Add(footer); layout.Children.Add(scroll);
            System.Windows.Input.KeyboardNavigation.SetTabIndex(footer, 1);
            System.Windows.Input.KeyboardNavigation.SetTabIndex(scroll, 0);
        }
        var save = ButtonFor(footer, "保存", () => Attempt(() =>
        {
            if (string.IsNullOrWhiteSpace(name.Text)) throw new InvalidOperationException(Tr("请输入名称"));
            item[key] = name.Text.Trim(); item["group"] = string.IsNullOrWhiteSpace(group.Text) ? "未分组" : group.Text.Trim(); item["modified"] = AppleTime();
            if (!token) { item["revision"] = NewId(); item["text"] ??= ""; }
            validate();
            int i = original == null ? list.Count : list.IndexOf(original);
            if (original != null && i < 0) throw new InvalidOperationException(Tr("项目已变化，请重试"));
            if (original == null) list.Add(item); else list[i] = item;
            try { Vault.Save(workspace); } catch { if (original == null) list.Remove(item); else list[i] = original; throw; }
            dialog.DialogResult = true;
            RefreshHosts();
            if (original == null) OpenProject(item);
            else if (token && toolTabs.TryGetValue(item["id"]!.ToString(), out var tab))
            {
                ((StackPanel)tab.Header).Children.OfType<TextBlock>().Last().Text = item["name"]!.ToString();
                ConfigureTab(tab);
                TokensChanged?.Invoke();
            }
        }));
        save.IsDefault = true; save.HorizontalAlignment = HorizontalAlignment.Right;
        save.MinWidth = 82;
        save.IsEnabled = !string.IsNullOrWhiteSpace(name.Text);
        name.TextChanged += (_, _) => save.IsEnabled = !string.IsNullOrWhiteSpace(name.Text);
        dialog.Loaded += (_, _) => { name.Focus(); name.SelectAll(); };
        dialog.ShowDialog();
    }
    private event Action? TokensChanged;
    private void OpenToken(JsonObject item)
    {
        var id = item["id"]!.ToString();
        var body = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, MaxWidth = 440, Margin = new Thickness(18) };
        var symbol = Ui.Icon("auth", 42);
        symbol.HorizontalAlignment = HorizontalAlignment.Center;
        body.Children.Add(symbol);
        TextBlock Center(string text, double size, string color)
        {
            var value = new TextBlock { Text = text, FontSize = size, HorizontalAlignment = HorizontalAlignment.Center, TextAlignment = TextAlignment.Center, Margin = new Thickness(0, 14, 0, 0), TextWrapping = TextWrapping.Wrap };
            value.SetResourceReference(TextBlock.ForegroundProperty, color);
            body.Children.Add(value); return value;
        }
        var nameLabel = Center(item["name"]!.ToString(), 22, "Primary");
        nameLabel.FontWeight = FontWeights.SemiBold;
        var accountLabel = Center(item["account"]?.ToString() ?? "", 14, "Secondary");
        var code = Center("••••••", 48, "Primary");
        code.FontFamily = new FontFamily("Consolas");
        var remaining = new ProgressBar { Height = 4, Width = 230, Margin = new Thickness(0, 14, 0, 0), BorderThickness = new Thickness(0) };
        remaining.SetResourceReference(Control.ForegroundProperty, "Accent");
        remaining.SetResourceReference(Control.BackgroundProperty, "ControlBorder");
        body.Children.Add(remaining);
        var seconds = Center("", 13, "Secondary");
        var tick = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        var copiedUntil = DateTime.MinValue;
        var copy = new Button { IsDefault = true };
        body.Children.Add(copy);
        var edit = ButtonFor(body, Tr("编辑验证器", "Edit authenticator"), () =>
        {
            if (Current() is { } current) EditItem(current, true);
        });
        JsonObject? Current() => workspace.Authenticators.FirstOrDefault(x => string.Equals(x["id"]?.ToString(), id, StringComparison.OrdinalIgnoreCase));
        void Mask()
        {
            code.Text = new string('•', int.TryParse(item["digits"]?.ToString(), out int n) && n is >= 6 and <= 8 ? n : 6);
            seconds.Text = "";
            remaining.Value = 0;
            copy.IsEnabled = false;
            copiedUntil = DateTime.MinValue;
            copy.Content = Tr("复制验证码");
        }
        bool Refresh()
        {
            if (locked || !IsActive || !body.IsVisible) { Mask(); return false; }
            var current = Current();
            if (current == null) { Mask(); accountLabel.Text = ""; code.Text = Tr("已删除", "Deleted"); return false; }
            item = current;
            nameLabel.Text = item["name"]!.ToString();
            accountLabel.Text = item["account"]?.ToString();
            try
            {
                var data = Core.Call(new { op = "authenticator_code", item });
                code.Text = data.GetProperty("code").GetString();
                remaining.Maximum = data.GetProperty("period").GetInt32();
                remaining.Value = data.GetProperty("remaining").GetInt32();
                seconds.Text = string.Format(Tr("剩余 {0} 秒", "{0} seconds remaining"), remaining.Value);
                copy.Content = DateTime.UtcNow < copiedUntil ? Tr("已复制", "Copied") : Tr("复制验证码");
                copy.IsEnabled = true;
                return true;
            }
            catch { Mask(); code.Text = Tr("验证码不可用"); return false; }
        }
        void Resume(object? sender, EventArgs e) => Refresh();
        void ConcealCode(object? sender, EventArgs e) => Mask();
        void Reload() => Refresh();
        body.IsVisibleChanged += (_, _) => Refresh();
        tick.Tick += Resume;
        Activated += Resume;
        Deactivated += ConcealCode;
        TokensChanged += Reload;
        copy.Click += (_, _) =>
        {
            if (!Refresh()) return;
            try
            {
                AuthenticatorPrivacy.Copy(code.Text);
                copiedUntil = DateTime.UtcNow.AddSeconds(2);
                copy.Content = Tr("已复制", "Copied");
            }
            catch (Exception ex) { Error(ex); }
        };
        var show = ButtonFor(body, "生成二维码", () =>
        {
            if (!UnlockWorkspace() || locked) return;
            if (!Refresh()) return;
            var uri = Core.Call(new { op = "authenticator_export", item }).GetProperty("uri").GetString()!;
            var qr = new BarcodeWriterPixelData { Format = BarcodeFormat.QR_CODE, Options = new ZXing.QrCode.QrCodeEncodingOptions { Width = 640, Height = 640, Margin = 4, ErrorCorrection = ZXing.QrCode.Internal.ErrorCorrectionLevel.M } }.Write(uri);
            var d = Sheet("验证器二维码", out var f);
            f.Children.Clear();
            f.Children.Add(Ui.Heading(d.Title, item["name"]!.ToString(), "auth"));
            var picture = new Image { Width = 320, Height = 320, SnapsToDevicePixels = true, Source = BitmapSource.Create(qr.Width, qr.Height, 96, 96, PixelFormats.Bgra32, null, qr.Pixels, qr.Width * 4) };
            RenderOptions.SetBitmapScalingMode(picture, BitmapScalingMode.NearestNeighbor);
            System.Windows.Automation.AutomationProperties.SetName(picture, d.Title);
            f.Children.Add(picture);
            var notice = new TextBlock { Text = Tr("请使用其他验证器扫描。二维码包含密钥，请勿分享给他人。"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 16, 0, 12), TextAlignment = TextAlignment.Center }.WithSize("CaptionSize");
            notice.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
            f.Children.Add(notice);
            var close = ButtonFor(f, "关闭", d.Close); close.IsDefault = true; close.HorizontalAlignment = HorizontalAlignment.Center; close.MinWidth = 88;
            var expiry = new DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
            void HideCode()
            {
                expiry.Stop();
                f.Children.Clear();
                if (d.IsVisible) d.Close();
            }
            expiry.Tick += (_, _) => HideCode();
            d.Deactivated += (_, _) => { if (expiry.IsEnabled) HideCode(); };
            d.IsVisibleChanged += (_, _) => { if (!d.IsVisible) f.Children.Clear(); };
            d.Closing += (_, _) => expiry.Stop();
            expiry.Start();
            d.ShowDialog();
        });
        body.Children.Remove(edit); body.Children.Add(edit);
        foreach (var action in new[] { copy, show, edit })
        {
            action.HorizontalAlignment = HorizontalAlignment.Center;
            action.MinWidth = 158; action.Margin = new Thickness(0, 14, 0, 0);
        }
        var tip = Center("", 12, "Secondary");
        void ApplyLabels()
        {
            tip.Text = Tr("验证码由设备时间生成。密钥随加密工作区同步。", "Codes use device time. The key syncs with your encrypted workspace.");
            edit.Content = Tr("编辑验证器", "Edit authenticator"); show.Content = Tr("生成二维码", "Generate QR code");
            System.Windows.Automation.AutomationProperties.SetName(remaining, Tr("更新间隔（秒）", "Interval (seconds)"));
            Refresh();
        }
        ApplyLabels();
        Refresh(); tick.Start(); PreferencesChanged += ApplyLabels;
        toolTabs[id] = AddToolTab(item["name"]!.ToString(), new ScrollViewer { Content = body, VerticalContentAlignment = VerticalAlignment.Center, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }, () => { tick.Stop(); Activated -= Resume; Deactivated -= ConcealCode; TokensChanged -= Reload; PreferencesChanged -= ApplyLabels; toolTabs.Remove(id); }, "auth");
    }
}
