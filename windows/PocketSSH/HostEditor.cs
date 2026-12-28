using System.Windows;
using System.Windows.Controls;
namespace PocketSSH;
internal sealed class HostEditor : Window
{
    public HostEditor(Window owner, Host? host, Action<Host> persist)
    {
        Background = owner.Background; Foreground = owner.Foreground;
        Owner = owner; Title = host is null ? "新增主机" : "编辑主机"; Width = 440; Height = 670;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var panel = new StackPanel { Margin = new Thickness(24) }; panel.Children.Add(new TextBlock { Text = Title, FontSize = 23, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0,0,0,8) }); panel.Children.Add(new TextBlock { Text = "SSH 连接资料", Foreground = (System.Windows.Media.Brush)FindResource("Secondary"), Margin = new Thickness(0,0,0,20) }); Content = new ScrollViewer { Content = panel };
        TextBox Field(string label, string value)
        {
            panel.Children.Add(new TextBlock { Text = label }); var box = new TextBox { Text = value }; panel.Children.Add(box); return box;
        }
        var name = Field("名称", host?.name ?? ""); var address = Field("地址", host?.address ?? "");
        var user = Field("用户名", host?.user ?? "root"); var port = Field("端口", (host?.port ?? 22).ToString());
        var group = Field("分组", host?.group ?? "未分组");
        panel.Children.Add(new TextBlock { Text = "密码（使用私钥时可留空）" });
        var password = new PasswordBox { Password = host?.credential?.password ?? "", Margin = new Thickness(0, 4, 0, 10) }; panel.Children.Add(password);
        string pem = host?.credential?.pem ?? "";
        var key = new Button { Content = pem.Length > 0 ? "替换私钥…" : "导入私钥…" };
        key.Click += (_, _) => { var picker = new Microsoft.Win32.OpenFileDialog(); if (picker.ShowDialog(this) == true) { try { var info = new System.IO.FileInfo(picker.FileName); if (info.Length > 1024 * 1024) throw new InvalidOperationException("私钥不能超过 1 MiB"); pem = System.IO.File.ReadAllText(picker.FileName); key.Content = "已导入私钥"; } catch (Exception ex) { MessageBox.Show(this, ex.Message); } } }; panel.Children.Add(key);
        var clear = new Button { Content = "清除私钥，使用密码" }; clear.Click += (_, _) => { pem = ""; key.Content = "导入私钥…"; }; panel.Children.Add(clear);
        panel.Children.Add(new TextBlock { Text = "私钥口令" }); var passphrase = new PasswordBox { Password = host?.credential?.passphrase ?? "" }; panel.Children.Add(passphrase);
        panel.Children.Add(new TextBlock { Text = "资料使用当前 Windows 账户加密保存。", Margin = new Thickness(0, 12, 0, 8) });
        var save = new Button { Content = "保存", IsDefault = true }; panel.Children.Add(save);
        save.Click += (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(name.Text) || string.IsNullOrWhiteSpace(address.Text) || string.IsNullOrWhiteSpace(user.Text) || !int.TryParse(port.Text, out int number) || number is < 1 or > 65535) { MessageBox.Show(this, "请输入名称、地址、用户名和有效端口"); return; }
            try
            {
                persist(new Host(name.Text.Trim(), address.Text.Trim(), user.Text.Trim(), number, group.Text.Trim(), new(password.Password, pem, passphrase.Password)));
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, ex.Message, "保存失败", MessageBoxButton.OK, MessageBoxImage.Error);
                return;
            }
            DialogResult = true;
        };
    }
}
