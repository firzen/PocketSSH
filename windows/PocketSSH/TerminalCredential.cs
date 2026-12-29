using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Threading;
using System.Windows.Input;
using static PocketSSH.Localization;

namespace PocketSSH;

// A PEM value must never round-trip through a single-line password control.
internal sealed class TerminalCredential : DockPanel
{
    private readonly PasswordBox secret = new();
    private readonly TextBox plain = new() { Visibility = Visibility.Collapsed, IsUndoEnabled = false, ContextMenu = null };
    private readonly Button reveal = new(), copy = new(), paste = new();
    private readonly TextBlock mask = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly DispatcherTimer timeout = new() { Interval = TimeSpan.FromSeconds(30) };
    private readonly DispatcherTimer feedback = new() { Interval = TimeSpan.FromSeconds(2) };
    private readonly bool multiline;
    private readonly string title;
    private string pem = "";
    internal event Action? Replaced;
    private bool VisibleText => plain.Visibility == Visibility.Visible;
    internal string Value
    {
        get => VisibleText ? plain.Text : multiline ? pem : secret.Password;
        set
        {
            Conceal();
            if (multiline) pem = value; else secret.Password = value;
            Refresh();
        }
    }

    public TerminalCredential(Window owner, string title, string initial, bool multiline = false)
    {
        this.title = title; this.multiline = multiline;
        plain.AcceptsReturn = multiline;
        if (multiline)
        {
            plain.FontFamily = new("Consolas"); plain.Height = 100;
            plain.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
            plain.HorizontalScrollBarVisibility = ScrollBarVisibility.Auto;
        }
        foreach (var button in new[] { copy, reveal, paste })
        {
            button.VerticalAlignment = VerticalAlignment.Center;
            button.Padding = new Thickness(7, 4, 7, 4);
            button.Margin = new Thickness(6, 0, 0, 0);
            SetDock(button, Dock.Right);
            Children.Add(button);
        }
        paste.Content = Translate("粘贴", "Paste");
        AutomationProperties.SetName(paste, paste.Content + " " + title);
        var field = new Grid();
        if (multiline) field.Children.Add(mask); else field.Children.Add(secret);
        field.Children.Add(plain);
        Children.Add(field);
        AutomationProperties.SetName(secret, title);
        AutomationProperties.SetName(plain, title);
        timeout.Tick += (_, _) => Conceal();
        feedback.Tick += (_, _) => { feedback.Stop(); Refresh(); };
        plain.TextChanged += (_, _) => Refresh();
        foreach (var command in new[] { ApplicationCommands.Copy, ApplicationCommands.Cut })
            plain.CommandBindings.Add(new CommandBinding(command, (_, e) =>
            {
                e.Handled = true;
                if (plain.SelectionLength == 0) return;
                try
                {
                    AuthenticatorPrivacy.Copy(plain.SelectedText);
                    if (command == ApplicationCommands.Cut) plain.SelectedText = "";
                }
                catch { MessageBox.Show(owner, Translate("复制失败", "Copy failed")); }
            }));
        secret.PasswordChanged += (_, _) => Refresh();
        owner.Deactivated += (_, _) => Conceal();
        IsVisibleChanged += (_, _) => { if (!IsVisible) Conceal(); };
        owner.Closed += (_, _) => { timeout.Stop(); feedback.Stop(); Value = ""; };
        reveal.Click += (_, _) =>
        {
            if (VisibleText) { Conceal(); return; }
            if (!Verify(owner, false)) return;
            var text = Value;
            plain.Visibility = Visibility.Visible; plain.Text = text;
            timeout.Start(); Refresh(); plain.Focus();
        };
        copy.Click += (_, _) =>
        {
            if (!VisibleText && !Verify(owner, true)) return;
            try { AuthenticatorPrivacy.Copy(Value); feedback.Stop(); feedback.Start(); Refresh(); }
            catch { MessageBox.Show(owner, Translate("复制失败", "Copy failed")); }
        };
        paste.Click += (_, _) =>
        {
            try
            {
                string text = Clipboard.GetText();
                if (text.Length != 0) { Value = text; Replaced?.Invoke(); }
            }
            catch { MessageBox.Show(owner, Translate("无法访问剪贴板", "Clipboard unavailable")); }
        };
        Value = initial;
    }

    private void Refresh()
    {
        bool shown = VisibleText, empty = Value.Length == 0;
        mask.Text = empty ? Translate("私钥内容（粘贴）", "Paste private key") : "••••••••";
        mask.Visibility = secret.Visibility = shown ? Visibility.Collapsed : Visibility.Visible;
        paste.Visibility = multiline && !shown ? Visibility.Visible : Visibility.Collapsed;
        reveal.IsEnabled = shown || !empty;
        copy.IsEnabled = !empty;
        void Icon(Button button, string glyph, string label)
        {
            if (button.Content as string == glyph) return;
            button.FontFamily = new("Segoe Fluent Icons, Segoe MDL2 Assets");
            button.Content = glyph;
            button.ToolTip = label + " " + title;
            AutomationProperties.SetName(button, (string)button.ToolTip);
        }
        Icon(reveal, shown ? "\uED1A" : "\uE7B3", shown ? Translate("隐藏", "Hide") : Translate("显示", "Show"));
        Icon(copy, feedback.IsEnabled ? "\uE73E" : "\uE8C8", feedback.IsEnabled ? Translate("已复制", "Copied") : Translate("复制", "Copy"));
    }

    private void Conceal()
    {
        if (!VisibleText) return;
        timeout.Stop();
        if (multiline) pem = plain.Text; else secret.Password = plain.Text;
        plain.Visibility = Visibility.Collapsed;
        plain.Clear();
        Refresh();
    }

    private bool Verify(Window owner, bool copying)
    {
        var dialog = new Window
        {
            Owner = owner,
            Title = Translate("验证解锁密码", "Verify unlock password"),
            Width = 380,
            SizeToContent = SizeToContent.Height,
            WindowStartupLocation = WindowStartupLocation.CenterOwner
        };
        var panel = new StackPanel { Margin = new Thickness(24) };
        dialog.Content = panel;
        var hint = copying ? Translate("验证后将 {0} 复制到剪贴板。", "Verify to copy {0} to the clipboard.")
            : Translate("验证后显示 {0}，30 秒后自动隐藏。", "Verify to show {0} for 30 seconds.");
        panel.Children.Add(new TextBlock { Text = string.Format(hint, title), TextWrapping = TextWrapping.Wrap });
        var password = new PasswordBox();
        AutomationProperties.SetName(password, dialog.Title);
        panel.Children.Add(password);
        var error = new TextBlock();
        error.SetResourceReference(TextBlock.ForegroundProperty, "Warning");
        panel.Children.Add(error);
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        actions.Children.Add(new Button { IsCancel = true, Content = Translate("取消", "Cancel") });
        var accept = new Button { IsDefault = true, Content = copying ? Translate("验证并复制", "Verify and copy") : Translate("验证并显示", "Verify and reveal") };
        actions.Children.Add(accept); panel.Children.Add(actions);
        accept.Click += (_, _) =>
        {
            if (password.Password.Length > 0 && password.Password == Vault.Password) dialog.DialogResult = true;
            else { error.Text = Translate("密码错误", "Incorrect password"); password.Clear(); password.Focus(); }
        };
        dialog.Loaded += (_, _) => password.Focus();
        dialog.Closed += (_, _) => password.Clear();
        return dialog.ShowDialog() == true && owner.IsActive && IsVisible;
    }
}
