using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Data;
using System.Windows.Threading;

namespace PocketSSH;

public partial class MainWindow
{
    private void EditDatabase(JsonObject? item) => DatabaseDialog(item, false);
    private void OpenDatabase(JsonObject item)
    {
        foreach (TabItem tab in Tabs.Items)
        {
            if (DatabaseStateFor(tab) is not { } state || !string.Equals(state.Profile["id"]?.ToString(), item["id"]?.ToString(), StringComparison.OrdinalIgnoreCase)) continue;
            Tabs.SelectedItem = tab;
            return;
        }
        DatabaseDialog(item, true);
    }

    private void DatabaseDialog(JsonObject? item, bool connect, JsonObject? template = null, Action<string>? onSaved = null)
    {
        var dialog = Sheet(Tr(connect ? "连接数据库" : "数据库连接"), out var form);
        dialog.Width = 560;
        dialog.SetResourceReference(BackgroundProperty, "Panel");
        form.Margin = new Thickness(28);
        string Read(string key, string fallback = "") => (item ?? template)?[key]?.ToString() ?? fallback;
        bool mysql = Read("engine") == "mysql";
        form.Children.RemoveAt(0);
        form.Children.Add(Ui.Heading(mysql ? "MySQL" : "PostgreSQL", item == null ? Tr("新建连接", "New connection") : Tr("编辑连接", "Edit connection"), "database"));
        var status = DbText();
        status.TextWrapping = TextWrapping.Wrap;
        status.Margin = new Thickness(0, 6, 0, 6);
        void Row(Panel parent, string label, FrameworkElement control)
        {
            var row = new DockPanel { Margin = new Thickness(0, 4, 0, 4) };
            var title = DbText("Primary");
            title.Text = label;
            title.Width = workspace.English ? 124 : 84;
            title.TextAlignment = TextAlignment.Right;
            title.TextWrapping = TextWrapping.Wrap;
            title.Margin = new Thickness(0, 0, 12, 0);
            row.Children.Add(title);
            row.Children.Add(control);
            parent.Children.Add(row);
            if (label.Length > 0) System.Windows.Automation.AutomationProperties.SetName(control, label);
        }
        TextBox Input(string title, string key, string fallback = "")
        {
            var text = new TextBox { Text = Read(key, fallback), Margin = new Thickness(0), Padding = new Thickness(8, 5, 8, 5) };
            if (title.Length > 0) Row(form, title, text);
            return text;
        }
        var name = Input(Tr("连接名称", "Connection name"), "name");
        var group = Input(Tr("分组"), "group", CreationGroup);
        var endpoint = new DockPanel();
        var host = Input("", "host");
        var port = Input("", "port", mysql ? "3306" : "5432");
        port.Width = 68;
        var portTitle = DbText("Primary");
        portTitle.Text = Tr("端口");
        portTitle.Margin = new Thickness(10, 0, 8, 0);
        var portSide = new StackPanel { Orientation = Orientation.Horizontal };
        portSide.Children.Add(portTitle); portSide.Children.Add(port);
        DbDock(endpoint, portSide, Dock.Right);
        endpoint.Children.Add(host);
        KeyboardNavigation.SetTabIndex(host, 0);
        System.Windows.Automation.AutomationProperties.SetName(host, Tr("主机地址", "Host"));
        System.Windows.Automation.AutomationProperties.SetName(port, Tr("端口"));
        Row(form, Tr("主机地址", "Host"), endpoint);
        var portWarning = DbText("Warning"); portWarning.Text = Tr("端口必须为 1–65535", "Use a port between 1 and 65535.");
        portWarning.Margin = new Thickness(96, 0, 0, 0);
        form.Children.Add(portWarning);
        var user = Input(Tr("用户名"), "user");
        var database = Input(Tr("数据库名", "Database"), "database");
        var password = new PasswordBox { Password = Read("password"), Margin = new Thickness(0), Padding = new Thickness(8, 5, 8, 5) };
        Row(form, Tr("密码"), password);
        var remember = new CheckBox { Content = Tr("加密保存数据库密码", "Save encrypted database password"), IsChecked = Read("password").Length > 0, Foreground = Foreground };
        var saveOnConnect = new CheckBox { Content = Tr("连接时保存配置", "Save configuration when connecting"), IsChecked = true, Foreground = Foreground, Margin = new Thickness(0, 6, 0, 0) };
        var toggles = new StackPanel();
        toggles.Children.Add(remember); toggles.Children.Add(saveOnConnect);
        Row(form, "", toggles);
        var mode = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1 };
        var segment = new Border { CornerRadius = new CornerRadius(7), Padding = new Thickness(2), Child = mode };
        segment.SetResourceReference(Border.BackgroundProperty, "Sidebar");
        var readOnly = new RadioButton { Content = Tr("只读"), IsChecked = true, Foreground = Foreground, Padding = new Thickness(6, 3, 6, 3) };
        var writable = new RadioButton { Content = Tr("读写", "Read/write"), Foreground = Foreground, Padding = new Thickness(6, 3, 6, 3) };
        mode.Children.Add(readOnly); mode.Children.Add(writable);
        foreach (var option in new[] { readOnly, writable })
        {
            option.Template = (ControlTemplate)System.Windows.Markup.XamlReader.Parse("""
                <ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" TargetType="{x:Type RadioButton}">
                  <Border x:Name="Segment" Background="Transparent" Padding="6,5" CornerRadius="5">
                    <ContentPresenter HorizontalAlignment="Center"/>
                  </Border>
                  <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Segment" Property="Background" Value="{DynamicResource ControlBorder}"/></Trigger>
                    <Trigger Property="IsChecked" Value="True"><Setter TargetName="Segment" Property="Background" Value="{DynamicResource Tint}"/><Setter TargetName="Segment" Property="TextElement.Foreground" Value="{DynamicResource Accent}"/></Trigger>
                  </ControlTemplate.Triggers>
                </ControlTemplate>
                """);
        }
        Row(form, Tr("连接模式", "Mode"), segment);
        var security = new StackPanel { Margin = new Thickness(0, 6, 0, 0) };
        var summary = DbText();
        var disclosure = new Expander { Content = security, Header = summary, Padding = new Thickness(0), Foreground = Foreground, IsExpanded = Read("tls") == "disable" };
        var frame = new Border { Child = disclosure, BorderThickness = new Thickness(0, 1, 0, 1), Margin = new Thickness(0, 10, 0, 0), Padding = new Thickness(0, 10, 0, 10) };
        frame.SetResourceReference(Border.BorderBrushProperty, "Divider");
        form.Children.Add(frame);
        var hosts = workspace.Hosts.ToList();
        var tunnel = new ComboBox
        {
            ItemsSource = new[] { Tr("直接连接") }.Concat(hosts.Select(h => $"{h.name} · {h.user}@{h.address}:{h.port}")).ToArray(),
            SelectedIndex = Read("sshHostID") == "" ? 0 : hosts.FindIndex(h => string.Equals(h.id, Read("sshHostID"), StringComparison.OrdinalIgnoreCase)) is int i && i >= 0 ? i + 1 : -1
        };
        Row(security, Tr("SSH 隧道"), tunnel);
        var tls = new ComboBox { ItemsSource = new[] { Tr("验证证书和主机名"), Tr("关闭 TLS", "Disable TLS") }, SelectedIndex = Read("tls") == "disable" ? 1 : 0 };
        Row(security, "TLS", tls);
        var warning = DbText("Warning");
        warning.Text = Tr("关闭 TLS 后，数据库流量可能以明文传输。", "With TLS disabled, database traffic may be sent in plaintext.");
        warning.TextWrapping = TextWrapping.Wrap;
        security.Children.Add(warning);
        var caPanel = new StackPanel();
        security.Children.Add(caPanel);
        var ca = Input("", "ca");
        Row(caPanel, "CA PEM", ca);
        void UpdateTls()
        {
            bool verify = tls.SelectedIndex == 0;
            warning.Visibility = verify ? Visibility.Collapsed : Visibility.Visible;
            caPanel.Visibility = verify ? Visibility.Visible : Visibility.Collapsed;
            summary.Text = Tr("SSH 隧道与 TLS", "SSH tunnel and TLS") + "      " + (tunnel.SelectedIndex == 0 ? Tr("直接连接") : "SSH") + "  ·  " + (verify ? "TLS" : Tr("TLS 已关闭", "TLS off"));
            summary.SetResourceReference(ForegroundProperty, verify ? "Secondary" : "Warning");
        }
        tls.SelectionChanged += (_, _) => UpdateTls();
        tunnel.SelectionChanged += (_, _) => UpdateTls();
        UpdateTls();
        ca.AcceptsReturn = true; ca.MaxHeight = 100; ca.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        form.Children.Add(status);
        var actions = new DockPanel();
        form.Children.Add(actions);
        ulong ticket = 0;
        var monitor = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(300) };
        monitor.Tick += (_, _) =>
        {
            if (ticket == 0) return;
            try { if (Core.Call(new { op = "pg_stage", id = ticket }).GetProperty("database").GetBoolean()) status.Text = Tr("正在连接数据库"); }
            catch { monitor.Stop(); }
        };
        void Abort()
        {
            monitor.Stop();
            if (ticket == 0) return;
            var id = ticket; ticket = 0;
            Core.Call(new { op = "pg_abort", id });
        }
        dialog.Closed += (_, _) => Abort();
        JsonObject Profile()
        {
            if (!ushort.TryParse(port.Text, out var number) || number == 0) throw new InvalidOperationException(Tr("请输入有效端口"));
            if (new[] { name, user, host, database }.Any(x => string.IsNullOrWhiteSpace(x.Text))) throw new InvalidOperationException(Tr("请填写名称、主机、数据库和用户名"));
            if (tunnel.SelectedIndex < 0) { disclosure.IsExpanded = true; throw new InvalidOperationException(Tr("请重新选择 SSH 主机")); }
            var p = (item ?? template)?.DeepClone().AsObject() ?? new JsonObject();
            p["id"] ??= NewId();
            p["name"] = name.Text.Trim(); p["group"] = group.Text.Trim() is "" ? "未分组" : group.Text.Trim();
            p["engine"] = mysql ? "mysql" : "postgres";
            p["host"] = host.Text.Trim(); p["port"] = (int)number; p["user"] = user.Text.Trim(); p["database"] = database.Text.Trim();
            p["tls"] = tls.SelectedIndex == 0 ? "verify-full" : "disable";
            if (string.IsNullOrWhiteSpace(ca.Text)) p.Remove("ca"); else p["ca"] = ca.Text.Trim();
            if (remember.IsChecked == true) p["password"] = password.Password; else p.Remove("password");
            if (tunnel.SelectedIndex > 0) p["sshHostID"] = hosts[tunnel.SelectedIndex - 1].id; else p.Remove("sshHostID");
            return p;
        }
        void Save(JsonObject profile)
        {
            if (item != null && JsonNode.DeepEquals(profile, item)) return;
            int index = item == null ? -1 : workspace.Postgres.IndexOf(item);
            if (item != null && index < 0) throw new InvalidOperationException(Tr("项目已变化，请重试"));
            profile["modified"] = AppleTime();
            if (index < 0) workspace.Postgres.Add(profile); else workspace.Postgres[index] = profile;
            try { Vault.Save(workspace); }
            catch { if (index < 0) workspace.Postgres.Remove(profile); else workspace.Postgres[index] = item!; throw; }
            onSaved?.Invoke(profile["id"]!.ToString());
            RefreshHosts();
        }
        var cancel = ButtonFor(actions, Tr("取消"), () =>
        {
            if (ticket == 0) dialog.Close();
            else { Abort(); status.Text = Tr("连接已取消", "Connection cancelled"); }
        });
        async Task Start(bool test, bool quick = false)
        {
            if (ticket != 0) return;
            ulong handle = 0;
            bool pending = false;
            try
            {
                var elapsed = System.Diagnostics.Stopwatch.StartNew();
                status.SetResourceReference(ForegroundProperty, "Secondary");
                var profile = Profile();
                var request = profile.DeepClone().AsObject();
                if (tls.SelectedIndex != 0) request.Remove("ca");
                request.Remove("id"); request["op"] = "pg_open"; request["password"] = password.Password;
                bool write = !test && writable.IsChecked == true;
                request["writable"] = write;
                if (tunnel.SelectedIndex > 0)
                {
                    var h = hosts[tunnel.SelectedIndex - 1];
                    if (h.credential is not { } c || !workspace.Trust.TryGetValue(TrustKey(h), out var trusted))
                        throw new InvalidOperationException(Tr("请先在 SSH 会话中验证此主机的指纹，并保存 SSH 凭据"));
                    request["ssh"] = JsonSerializer.SerializeToNode(new { h.address, h.port, h.user, c.password, c.pem, c.passphrase, trusted });
                }
                ticket = Core.Call(new { op = "pg_prepare" }).GetProperty("id").GetUInt64();
                request["ticket"] = ticket;
                foreach (UIElement child in form.Children) if (child != actions) child.IsEnabled = false;
                foreach (UIElement child in actions.Children) child.IsEnabled = child == cancel;
                status.Text = Tr(tunnel.SelectedIndex > 0 ? "正在连接 SSH 隧道" : "正在连接数据库"); monitor.Start();
                pending = true;
                handle = (await Task.Run(() => Core.Call(request))).GetProperty("id").GetUInt64();
                pending = false;
                if (ticket == 0 || !dialog.IsVisible) return;
                Abort();
                if (test)
                {
                    status.SetResourceReference(ForegroundProperty, "Accent");
                    status.Text = Tr("数据库连接成功", "Connected") + " · " + elapsed.ElapsedMilliseconds + " ms";
                    return;
                }
                if (!quick && saveOnConnect.IsChecked == true) Save(profile);
                // Keep a session-only snapshot, never a second copy of the saved password.
                var sessionProfile = profile.DeepClone().AsObject();
                sessionProfile.Remove("password");
                if (saveOnConnect.IsChecked != true) sessionProfile.Remove("id");
                DatabaseTab(sessionProfile, handle, write);
                handle = 0; dialog.Close();
            }
            catch (Exception ex)
            {
                if (ticket == 0 && pending) return;
                status.SetResourceReference(ForegroundProperty, "Warning");
                if (tls.SelectedIndex == 0 && ex.Message == "服务器不支持 TLS")
                {
                    disclosure.IsExpanded = true;
                    status.Text = Tr("服务器不支持 TLS。请检查服务器设置，或手动关闭 TLS 后重试。", "TLS is unavailable. Check server settings or manually disable TLS to retry.");
                }
                else status.Text = Tr(ex.Message);
            }
            finally
            {
                Abort();
                if (handle != 0) Core.Call(new { op = "pg_close", id = handle });
                foreach (UIElement child in form.Children) child.IsEnabled = true;
                foreach (UIElement child in actions.Children) child.IsEnabled = true;
            }
        }
        var testButton = ButtonFor(actions, Tr("测试连接"), () => _ = Start(true));
        var save = ButtonFor(actions, Tr("保存"), () => { Save(Profile()); dialog.Close(); });
        var open = ButtonFor(actions, Tr("保存并连接", "Save and connect"), () => _ = Start(false));
        actions.Children.Clear();
        DbDock(actions, open, Dock.Right);
        DbDock(actions, save, Dock.Right);
        DbDock(actions, cancel, Dock.Right);
        testButton.HorizontalAlignment = HorizontalAlignment.Left;
        actions.Children.Add(testButton);
        open.IsDefault = true;
        open.SetResourceReference(BackgroundProperty, "Accent");
        open.SetResourceReference(ForegroundProperty, "WorkspaceBackground");
        void Validate()
        {
            if (ticket != 0) return;
            status.Text = "";
            bool valid = ushort.TryParse(port.Text, out var n) && n > 0;
            portWarning.Visibility = valid ? Visibility.Collapsed : Visibility.Visible;
            open.IsEnabled = save.IsEnabled = testButton.IsEnabled = valid;
        }
        foreach (var box in new[] { name, group, host, port, user, database, ca }) box.TextChanged += (_, _) => Validate();
        password.PasswordChanged += (_, _) => Validate();
        tls.SelectionChanged += (_, _) => Validate();
        tunnel.SelectionChanged += (_, _) => Validate();
        Validate();
        saveOnConnect.Checked += (_, _) => open.Content = Tr("保存并连接", "Save and connect");
        saveOnConnect.Unchecked += (_, _) => open.Content = Tr("连接");
        dialog.Loaded += async (_, _) =>
        {
            if (connect && item?["password"] != null && open.IsEnabled) await Start(false, quick: true);
            if (!dialog.IsVisible) return;
            if (connect) { password.Focus(); password.SelectAll(); } else name.Focus();
        };
        dialog.ShowDialog();
    }
}
