using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;

namespace PocketSSH;

public partial class MainWindow
{
    private bool UnlockWorkspace(bool change = false)
    {
        bool startup = !ready, create = startup && !Vault.Exists;
        bool verify = ready && !locked && !change;
        string title = change ? "更改解锁密码" : create ? "创建加密工作区" : verify ? Tr("验证解锁密码", "Verify unlock password") : "解锁 PocketSSH";
        var dialog = Sheet(title, out var panel);
        panel.Children.Clear();
        panel.Margin = new Thickness(32);
        dialog.Width = 490;
        var active = Application.Current.Windows.OfType<Window>().FirstOrDefault(w => w.IsActive && w != this);
        if (active != null) dialog.Owner = active;
        bool RequireUnlock() => locked && Application.Current.Windows.OfType<Window>().Any(w => w != this && w != dialog && w.IsVisible);
        panel.Children.Add(Ui.Heading(dialog.Title, verify
            ? Tr("请确认本次操作", "Confirm this action")
            : Tr("本机资料与云端同步共用加密密码", "Local data and cloud sync use the same password"), "lock"));
        void Help(string text)
        {
            var label = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 12) }.WithSize("CaptionSize");
            label.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
            panel.Children.Add(label);
        }
        if (create && Vault.Folder == Vault.DataFolder(null))
            Help(Tr(@"绿色版资料保存在程序旁的 Data 目录。若要继续使用原 WindowsV4 资料，请先退出，将 %LOCALAPPDATA%\PocketSSH\WindowsV4 下的工作区文件复制到 Data，或使用同步恢复。",
                @"This portable copy uses Data beside PocketSSH.exe. To reuse WindowsV4 data, exit first and copy the workspace files from %LOCALAPPDATA%\PocketSSH\WindowsV4 into Data, or restore via sync."));
        if (create) Help(Tr("已有同步资料时，请输入原同步密码。新密码至少需要 6 个字符。请妥善保管，丢失密码无法恢复本机资料。",
            "If you already sync, enter your existing sync password. New passwords need at least six characters. Lost passwords cannot be recovered."));
        else if (change) Help(Tr("本机与云端共用；更换密码需成功同步或确认重建云端。", "For synced workspaces, password changes require a successful sync or confirmation to rebuild cloud data."));
        else if (locked) Help(Tr("工作区已锁定。输入密码后继续使用当前会话。", "Your workspace is locked. Enter your password to resume your sessions."));
        var previous = change ? Field(panel, "当前密码", new PasswordBox()) : null;
        var password = Field(panel, change ? "新密码" : "统一加密密码", new PasswordBox());
        var confirm = create || change ? Field(panel, "确认密码", new PasswordBox()) : null;
        var remember = new CheckBox { Content = Tr("在本机保存密码，自动解锁"), Margin = new Thickness(0, 10, 0, 8) };
        if (startup)
        {
            panel.Children.Add(remember);
            Help(Tr("未启用时，每次启动都需要输入密码。启用后，由当前 Windows 账户加密保护解锁密码。",
                "When off, enter your password on each launch. When on, your Windows account protects the saved password."));
        }
        var error = AuthenticationError(panel);
        var actions = new DockPanel { LastChildFill = false, Margin = new Thickness(0, 8, 0, 0) };
        var cancel = new Button { Content = Tr(startup || locked ? "退出" : "取消"), IsCancel = true, MinWidth = 72 };
        if (!RequireUnlock()) actions.Children.Add(cancel);
        var submit = new Button { Content = Tr(change ? "保存" : create ? "创建" : verify ? "确认" : "解锁"), IsDefault = true, MinWidth = 82 };
        DockPanel.SetDock(submit, Dock.Right); actions.Children.Add(submit);
        var progress = new ProgressBar { Visibility = Visibility.Collapsed, Width = 60, Height = 4, Margin = new Thickness(10, 0, 10, 0) };
        AutomationProperties.SetName(progress, Tr("正在处理…", "Working…"));
        DockPanel.SetDock(progress, Dock.Right); actions.Children.Add(progress);
        panel.Children.Add(actions);
        bool busy = false;
        dialog.Closing += (_, e) => e.Cancel |= busy || (dialog.DialogResult != true && RequireUnlock());
        dialog.Closed += (_, _) => { previous?.Clear(); password.Clear(); confirm?.Clear(); };
        dialog.Loaded += (_, _) => (previous ?? password).Focus();
        submit.Click += async (_, _) =>
        {
            if (busy) return;
            void Reject(PasswordBox field, string reason) { error.Text = reason; field.Focus(); field.SelectAll(); }
            if (previous != null && previous.Password != Vault.Password) { Reject(previous, Tr("当前密码错误")); return; }
            string input = password.Password;
            if ((create || change) && input.EnumerateRunes().Count() < 6)
            {
                Reject(password, Tr("请输入至少 6 个字符的统一加密密码", "Enter a password of at least six characters.")); return;
            }
            if (confirm != null && confirm.Password != input) { Reject(confirm, Tr("两次密码不一致")); return; }
            if (ready && !change && input != Vault.Password) { Reject(password, Tr("密码错误")); return; }
            busy = true; panel.IsEnabled = false; error.Text = "";
            progress.Visibility = Visibility.Visible; progress.IsIndeterminate = true;
            try
            {
                if (change) await ChangePassword(input, dialog);
                else if (startup)
                {
                    bool auto = remember.IsChecked == true;
                    var initialDisplay = workspace.Display;
                    workspace = await Task.Run(() =>
                    {
                        if (create) Vault.Remembered = auto;
                        var opened = Vault.Unlock(input, create ? initialDisplay : null);
                        if (Vault.Remembered != auto)
                        {
                            Vault.Remembered = auto;
                            try { Vault.Save(opened); }
                            catch { Vault.Remembered = !auto; throw; }
                        }
                        return opened;
                    });
                }
                busy = false; dialog.DialogResult = true;
            }
            catch (Exception ex) { error.Text = Tr(ex.Message); }
            finally
            {
                busy = false; panel.IsEnabled = true; progress.IsIndeterminate = false;
                progress.Visibility = Visibility.Collapsed;
                if (dialog.IsVisible) { password.Focus(); password.SelectAll(); }
            }
        };
        return dialog.ShowDialog() == true;
    }

    private static TextBlock AuthenticationError(Panel panel)
    {
        var label = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 4) };
        label.SetResourceReference(TextBlock.ForegroundProperty, "Warning");
        AutomationProperties.SetLiveSetting(label, AutomationLiveSetting.Assertive);
        panel.Children.Add(label);
        return label;
    }

    private Credential? RequestSessionCredential(Host host)
    {
        var dialog = Sheet(Tr("SSH 认证", "SSH authentication"), out var panel);
        panel.Children.Clear();
        panel.Children.Add(Ui.Heading(dialog.Title, $"{host.user}@{host.address}:{host.port}", "ssh"));
        var methods = new UniformGrid { Rows = 1 };
        var passwordMode = new Button { Content = Tr("密码"), Margin = new Thickness(0) };
        var keyMode = new Button { Content = Tr("私钥"), Margin = new Thickness(0) };
        AutomationProperties.SetName(methods, Tr("认证方式", "Authentication method"));
        methods.Children.Add(passwordMode); methods.Children.Add(keyMode);
        var track = new Border { Child = methods, Padding = new Thickness(3), CornerRadius = new CornerRadius(8), Margin = new Thickness(0, 0, 0, 12) };
        track.SetResourceReference(Border.BackgroundProperty, "Sidebar");
        panel.Children.Add(track);
        var byPassword = new StackPanel();
        var byKey = new StackPanel();
        panel.Children.Add(byPassword); panel.Children.Add(byKey);
        TerminalCredential Input(StackPanel group, string title, bool multiline = false)
        {
            group.Children.Add(new TextBlock { Text = title, Margin = new Thickness(0, 6, 0, 6) });
            var field = new TerminalCredential(dialog, title, "", multiline);
            group.Children.Add(field); return field;
        }
        var password = Input(byPassword, Tr("SSH 密码", "SSH password"));
        var import = new Button { Content = Tr("导入私钥", "Import private key"), HorizontalAlignment = HorizontalAlignment.Right };
        byKey.Children.Add(import);
        var pem = Input(byKey, Tr("私钥内容", "Private key"), true);
        var passphrase = Input(byKey, Tr("私钥口令（可留空）", "Passphrase (optional)"));
        pem.Replaced += () => passphrase.Value = "";
        var hint = new TextBlock { Text = Tr("仅用于本次连接，不保存凭据。", "These credentials are used for this connection only."), Margin = new Thickness(0, 12, 0, 0), TextWrapping = TextWrapping.Wrap }.WithSize("CaptionSize");
        hint.SetResourceReference(TextBlock.ForegroundProperty, "Secondary"); panel.Children.Add(hint);
        var error = AuthenticationError(panel);
        var actions = new DockPanel { LastChildFill = false };
        actions.Children.Add(new Button { IsCancel = true, Content = Tr("取消"), MinWidth = 72 });
        var connect = new Button { Content = Tr("连接"), IsDefault = true, MinWidth = 82 };
        DockPanel.SetDock(connect, Dock.Right); actions.Children.Add(connect); panel.Children.Add(actions);
        bool key = false;
        void Method(bool useKey)
        {
            key = useKey; error.Text = "";
            byPassword.Visibility = key ? Visibility.Collapsed : Visibility.Visible;
            byKey.Visibility = key ? Visibility.Visible : Visibility.Collapsed;
            if (key) password.Value = "";
            else { pem.Value = ""; passphrase.Value = ""; }
            foreach (var b in new[] { passwordMode, keyMode })
            {
                bool active = (b == keyMode) == key;
                b.SetResourceReference(BackgroundProperty, active ? "Panel" : "Sidebar");
                b.SetResourceReference(ForegroundProperty, active ? "Primary" : "Secondary");
                b.SetResourceReference(BorderBrushProperty, active ? "ControlBorder" : "Sidebar");
                b.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
                AutomationProperties.SetItemStatus(b, active ? Tr("已选择", "Selected") : "");
            }
        }
        Method(false);
        passwordMode.Click += (_, _) => Method(false);
        keyMode.Click += (_, _) => Method(true);
        import.Click += (_, _) =>
        {
            var picker = new Microsoft.Win32.OpenFileDialog();
            if (picker.ShowDialog(dialog) != true) return;
            try
            {
                if (new FileInfo(picker.FileName).Length > 1048576) throw new InvalidDataException();
                var text = File.ReadAllText(picker.FileName, new UTF8Encoding(false, true));
                if (string.IsNullOrWhiteSpace(text)) throw new InvalidDataException();
                pem.Value = text; passphrase.Value = ""; error.Text = "";
            }
            catch { error.Text = Tr("请选择小于 1 MiB 的文本私钥", "Select a UTF-8 private key of at most 1 MiB."); }
        };
        Credential? result = null;
        connect.Click += (_, _) =>
        {
            if (key && (string.IsNullOrWhiteSpace(pem.Value) || Encoding.UTF8.GetByteCount(pem.Value) > 1048576))
            {
                error.Text = Tr("请选择小于 1 MiB 的文本私钥", "Select a UTF-8 private key of at most 1 MiB."); import.Focus(); return;
            }
            result = Credential.ForMethod(password.Value, key ? pem.Value : "", passphrase.Value);
            dialog.DialogResult = true;
        };
        dialog.Loaded += (_, _) => Descendants(password).OfType<PasswordBox>().FirstOrDefault()?.Focus();
        return dialog.ShowDialog() == true && !locked ? result : null;
    }
}
