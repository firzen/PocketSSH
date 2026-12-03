using System.Diagnostics;
using System.Net.Http;
using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace PocketSSH;
public sealed class SettingsWindow : Window
{
    private const string Releases = "https://github.com/firzen/PocketSSH/releases/latest";
    private static readonly HttpClient Client = new() { Timeout = TimeSpan.FromSeconds(20) };
    private readonly TextBlock status = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0,16,0,12) };
    private readonly Button check = new() { Content = "检查更新", Margin = new Thickness(0,0,12,0) };
    private readonly Button download = new() { Content = "查看发布页面" };
    public SettingsWindow(Window owner)
    {
        Owner = owner; Title = "设置 · 关于"; Width = 700; Height = 470;
        MinWidth = 600; MinHeight = 420; WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Background = owner.Background; Foreground = owner.Foreground; Resources = owner.Resources;
        var grid = new Grid(); grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(170) }); grid.ColumnDefinitions.Add(new ColumnDefinition());
        var navigation = new StackPanel { Margin = new Thickness(16) };
        navigation.Children.Add(new TextBlock { Text = "设置", FontSize = 18, Margin = new Thickness(0,0,0,20) });
        navigation.Children.Add(new Button { Content = "ⓘ  关于", Background = new SolidColorBrush(Color.FromRgb(34,58,56)), HorizontalContentAlignment = HorizontalAlignment.Left });
        grid.Children.Add(navigation);
        var body = new StackPanel { Margin = new Thickness(24) }; Grid.SetColumn(body,1); grid.Children.Add(body);
        void Text(string value, double size = 14) => body.Children.Add(new TextBlock { Text = value, FontSize = size, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0,0,0,16) });
        Text("关于",22); Text("PocketSSH",28);
        var version = Assembly.GetExecutingAssembly().GetName().Version;
        Text($"版本 {version?.ToString(3) ?? "—"}");
        Text("PocketSSH 是一款跨平台 SSH 客户端。Windows 版提供主机管理和多标签终端。文件传输和云端同步尚未集成。");
        Text("版本更新",16); body.Children.Add(status);
        var actions = new StackPanel { Orientation = Orientation.Horizontal }; actions.Children.Add(check); actions.Children.Add(download); body.Children.Add(actions);
        Text("更新检查通过 GitHub 获取正式发布版本，下载后手动安装。",12);
        Content = grid;
        check.Click += async (_, _) => await CheckRelease();
        download.Click += (_, _) => { try { Process.Start(new ProcessStartInfo(Releases) { UseShellExecute = true }); } catch { status.Text = "无法打开浏览器。"; } };
        Loaded += async (_, _) => await CheckRelease();
        PreviewKeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Escape) Close(); };
    }
    internal static Version? ParseVersion(string value) => System.Text.RegularExpressions.Regex.IsMatch(value, @"^v?\d+\.\d+\.\d+(\.\d+)?$") && Version.TryParse(value.TrimStart('v'), out var version) ? version : null;
    private async Task CheckRelease()
    {
        if (!check.IsEnabled) return;
        check.IsEnabled = false; status.Text = "正在检查更新…"; download.Content = "查看发布页面";
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get,"https://api.github.com/repos/firzen/PocketSSH/releases/latest");
            request.Headers.UserAgent.ParseAdd("PocketSSH"); request.Headers.Accept.ParseAdd("application/vnd.github+json");
            using var response = await Client.SendAsync(request);
            if (response.StatusCode == System.Net.HttpStatusCode.NotFound) { status.Text = "暂未找到正式发布版本。"; return; }
            response.EnsureSuccessStatusCode();
            using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync()); var release = json.RootElement;
            var tag = release.GetProperty("tag_name").GetString() ?? "";
            var latest = ParseVersion(tag); var current = Assembly.GetExecutingAssembly().GetName().Version;
            if (release.GetProperty("draft").GetBoolean() || release.GetProperty("prerelease").GetBoolean() || latest is null || current is null) { status.Text = "无法比较版本，请前往发布页面查看。"; return; }
            // Assembly versions include a fourth component; release tags usually contain three.
            var normalized = new Version(latest.Major,latest.Minor,Math.Max(0,latest.Build),Math.Max(0,latest.Revision));
            if (normalized > current) { status.Text = "发现新版本 · " + tag; download.Content = "下载新版本"; }
            else status.Text = "当前已是最新版本。";
        }
        catch { status.Text = "检查更新失败，请稍后重试或前往发布页面。"; }
        finally { check.IsEnabled = true; }
    }
}
