using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using static PocketSSH.Localization;
namespace PocketSSH;

internal sealed class HostEditor : Window
{
    public Host? RequestedConnection { get; private set; }
    public HostEditor(Window owner, Host? host, Action<Host> persist, string initialGroup, Host? template = null)
    {
        Owner = owner; ShowInTaskbar = false; ResizeMode = ResizeMode.NoResize; Title = Translate("SSH 连接", "SSH connection");
        Width = 506; SizeToContent = SizeToContent.Height; MaxHeight = Math.Min(740, SystemParameters.WorkArea.Height * .94);
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        SetResourceReference(BackgroundProperty, "Panel");
        var panel = new StackPanel { Margin = new Thickness(28) };
        Content = new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        panel.Children.Add(Ui.Heading(Title, Translate("主机与认证", "Host and authentication"), "ssh"));
        StackPanel Field(string title, FrameworkElement control)
        {
            var field = new StackPanel { Margin = new Thickness(0, 4, 0, 4) };
            AutomationProperties.SetName(control, title);
            var label = new TextBlock { Text = title, Margin = new Thickness(0, 0, 0, 3) };
            label.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
            field.Children.Add(label); field.Children.Add(control);
            return field;
        }
        void Row(FrameworkElement left, FrameworkElement right, double width = 0)
        {
            var row = new Grid();
            row.ColumnDefinitions.Add(new ColumnDefinition());
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(14) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = width == 0 ? new GridLength(1, GridUnitType.Star) : new GridLength(width) });
            Grid.SetColumn(right, 2); row.Children.Add(left); row.Children.Add(right); panel.Children.Add(row);
        }
        var source = host ?? template;
        var name = new TextBox { Text = source?.name ?? "", ToolTip = Translate("例如：生产服务器", "For example, production server") };
        var address = new TextBox { Text = source?.address ?? "", ToolTip = Translate("IP 或域名", "IP or domain") };
        var user = new TextBox { Text = source?.user ?? "root" };
        var port = new TextBox { Text = (source?.port ?? 22).ToString() };
        var initial = source?.group ?? initialGroup;
        var group = new TextBox { Text = initial == "未分组" ? "" : initial, ToolTip = Translate("未分组", "Ungrouped") };
        panel.Children.Add(Field(Translate("连接名称", "Connection name"), name));
        Row(Field(Translate("主机地址", "Host address"), address), Field(Translate("端口", "Port"), port), 80);
        Row(Field(Translate("用户名", "Username"), user), Field(Translate("分组", "Group"), group));
        var divider = new Border { Height = 1, Margin = new Thickness(0, 4, 0, 14) };
        divider.SetResourceReference(Border.BackgroundProperty, "Divider"); panel.Children.Add(divider);
        var methods = new UniformGrid { Rows = 1 };
        AutomationProperties.SetName(methods, Translate("认证方式", "Authentication method"));
        var passwordMode = new Button { Content = Translate("密码", "Password"), Margin = new Thickness(0) };
        var keyMode = new Button { Content = Translate("私钥", "Private key"), Margin = new Thickness(0) };
        methods.Children.Add(passwordMode); methods.Children.Add(keyMode);
        var track = new Border { CornerRadius = new CornerRadius(8), Padding = new Thickness(3), Child = methods, Margin = new Thickness(0, 0, 0, 8) };
        track.SetResourceReference(Border.BackgroundProperty, "Sidebar");
        panel.Children.Add(track);
        var password = new TerminalCredential(this, Translate("SSH 密码", "SSH password"), host?.credential?.password ?? "");
        var passwordPanel = Field(Translate("认证密码", "Authentication password"), password);
        panel.Children.Add(passwordPanel);
        var keys = new StackPanel();
        var import = new Button { Content = Translate("导入私钥", "Import private key"), HorizontalAlignment = HorizontalAlignment.Right };
        var pem = new TerminalCredential(this, Translate("私钥内容", "Private key"), host?.credential?.pem ?? "", true);
        var passphrase = new TerminalCredential(this, Translate("私钥口令", "Passphrase"), host?.credential?.passphrase ?? "");
        pem.Replaced += () => passphrase.Value = "";
        keys.Children.Add(import);
        keys.Children.Add(Field(Translate("私钥内容", "Private key"), pem));
        keys.Children.Add(Field(Translate("私钥口令（可留空）", "Passphrase (optional)"), passphrase));
        panel.Children.Add(keys);
        var store = new CheckBox { Content = Translate("保存主机"), IsChecked = true, Margin = new Thickness(0, 8, 0, 8) };
        var remember = new CheckBox { Content = Translate("在本机加密保存凭据", "Save credentials encrypted on this device"), IsChecked = host == null || host.credential != null };
        panel.Children.Add(store); panel.Children.Add(remember);
        var error = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 8, 0, 4) };
        AutomationProperties.SetLiveSetting(error, AutomationLiveSetting.Assertive);
        error.SetResourceReference(TextBlock.ForegroundProperty, "Warning");
        panel.Children.Add(error);
        var actions = new DockPanel { LastChildFill = false };
        var save = new Button { Content = Translate("保存"), MinWidth = 72 };
        var connect = new Button { Content = Translate("连接"), IsDefault = true, MinWidth = 72 };
        actions.Children.Add(new Button { IsCancel = true, Content = Translate("取消"), MinWidth = 72 });
        DockPanel.SetDock(connect, Dock.Right); DockPanel.SetDock(save, Dock.Right);
        actions.Children.Add(connect); actions.Children.Add(save); panel.Children.Add(actions);
        bool useKey = !string.IsNullOrWhiteSpace(pem.Value);
        void Method(bool key)
        {
            useKey = key; error.Text = "";
            passwordPanel.Visibility = key ? Visibility.Collapsed : Visibility.Visible;
            keys.Visibility = key ? Visibility.Visible : Visibility.Collapsed;
            if (key) password.Value = "";
            else { pem.Value = ""; passphrase.Value = ""; }
            foreach (var b in new[] { passwordMode, keyMode })
            {
                bool active = (b == keyMode) == key;
                b.SetResourceReference(BackgroundProperty, active ? "Panel" : "Sidebar");
                b.SetResourceReference(ForegroundProperty, active ? "Primary" : "Secondary");
                b.SetResourceReference(BorderBrushProperty, active ? "ControlBorder" : "Sidebar");
                b.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
                AutomationProperties.SetItemStatus(b, active ? Translate("已选择", "Selected") : "");
            }
        }
        Method(useKey);
        passwordMode.Click += (_, _) => Method(false);
        keyMode.Click += (_, _) => Method(true);
        import.Click += (_, _) =>
        {
            var picker = new Microsoft.Win32.OpenFileDialog();
            if (picker.ShowDialog(this) != true) return;
            try
            {
                if (new FileInfo(picker.FileName).Length > 1024 * 1024) throw new InvalidDataException();
                var value = File.ReadAllText(picker.FileName, new UTF8Encoding(false, true));
                if (string.IsNullOrWhiteSpace(value)) throw new InvalidDataException();
                pem.Value = value; passphrase.Value = ""; error.Text = "";
            }
            catch { error.Text = Translate("请选择小于 1 MiB 的文本私钥", "Select a UTF-8 private key of at most 1 MiB."); }
        };
        store.Unchecked += (_, _) => save.IsEnabled = remember.IsEnabled = false;
        store.Checked += (_, _) => save.IsEnabled = remember.IsEnabled = true;
        Loaded += (_, _) => name.Focus();
        save.Click += Submit; connect.Click += Submit;
        void Invalid(Control input, string message) { error.Text = Translate(message); input.Focus(); }
        void Submit(object sender, RoutedEventArgs e)
        {
            if (string.IsNullOrWhiteSpace(address.Text)) { Invalid(address, "请输入主机地址"); return; }
            if (string.IsNullOrWhiteSpace(user.Text)) { Invalid(user, "请输入用户名"); return; }
            if (!ushort.TryParse(port.Text, out var number) || number == 0) { Invalid(port, "端口必须为 1–65535"); return; }
            if (useKey && string.IsNullOrWhiteSpace(pem.Value)) { Invalid(import, "请输入或导入私钥"); return; }
            if (useKey && Encoding.UTF8.GetByteCount(pem.Value) > 1024 * 1024) { Invalid(import, "私钥不能超过 1 MiB"); return; }
            try
            {
                var credential = Credential.ForMethod(password.Value, useKey ? pem.Value : "", passphrase.Value);
                var target = new Host(string.IsNullOrWhiteSpace(name.Text) ? address.Text.Trim() : name.Text.Trim(),
                    address.Text.Trim(), user.Text.Trim(), number, string.IsNullOrWhiteSpace(group.Text) ? "未分组" : group.Text.Trim(), credential);
                if (host != null && store.IsChecked == true) target = target with { id = host.id };
                if (store.IsChecked == true) persist(target with { credential = remember.IsChecked == true ? target.credential : null });
                if (sender == connect) RequestedConnection = target;
            }
            catch (Exception ex) { error.Text = Translate(ex.Message); return; }
            DialogResult = true;
        }
    }
}
